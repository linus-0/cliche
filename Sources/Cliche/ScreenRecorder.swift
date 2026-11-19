import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit

enum RecordingError: LocalizedError {
    case displayNotFound, windowNotFound, permissionDenied, alreadyRecording, notRecording
    /// Rien n'a été capturé.
    case noFrames
    case writerFailed(String)

    var errorDescription: String? {
        switch self {
        case .displayNotFound:
            return "L'écran à enregistrer est introuvable. Il a peut-être été débranché."
        case .windowNotFound:
            return "La fenêtre à enregistrer est introuvable. Elle a peut-être été fermée."
        case .permissionDenied:
            return """
            Cliché n'a pas l'autorisation d'enregistrer l'écran. Active Cliché dans Réglages Système › \
            Confidentialité et sécurité › Enregistrement de l'écran et de l'audio système, puis quitte et relance Cliché.
            """
        case .alreadyRecording:
            return "Un enregistrement est déjà en cours."
        case .notRecording:
            return "Aucun enregistrement n'est en cours."
        case .noFrames:
            return "Aucune image n'a été capturée : l'enregistrement est vide."
        case .writerFailed(let detail):
            return "L'écriture de la vidéo a échoué : \(detail)"
        }
    }
}

struct RecordingResult {
    /// Dossier de l'enregistrement.
    let folder: URL
    /// `folder/RecordingFiles.video`.
    let videoURL: URL
    let info: RecordingInfo
    let track: CursorTrack
}

/// Enregistre un écran, une zone d'écran ou une fenêtre dans un fichier vidéo, et note en parallèle
/// les mouvements, les clics et les formes de la souris (voir `CursorTracker`).
///
/// Le curseur n'est pas dans la vidéo : il est redessiné au montage à partir de la piste de la souris.
/// Le temps source (t = 0) est l'instant de la première image écrite dans le fichier.
///
/// `start()` et `stop()` peuvent être appelés depuis n'importe quel fil. Après une interruption
/// (`onInterruption`), `stop()` reste possible une fois : il termine le fichier avec ce qui a été capturé.
final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private enum Phase {
        case idle, starting, recording, interrupted, stopping
    }

    private let target: RecordingTarget
    /// Dossier de l'enregistrement.
    let folder: URL
    private let fps: Int
    private let options: RecordingOptions
    /// Capture du micro et de la webcam, déjà en route (nil : ni l'un ni l'autre).
    private let media: MediaCapture?

    /// Appelé sur le fil principal si le flux s'arrête tout seul (erreur système, écran débranché…).
    var onInterruption: ((Error) -> Void)?

    /// Protège `phase`, `session` et les champs de la session marqués « sous verrou ».
    private let lock = NSLock()
    private var phase = Phase.idle
    private var session: CaptureSession?
    private var lastFirstFrameDelay: Double?

    /// File où arrivent les images ; l'écriture du fichier s'y fait entièrement.
    private let sampleQueue = DispatchQueue(label: "fr.cliche.app.enregistrement", qos: .userInitiated)
    /// File où arrive le son du Mac.
    private let audioQueue = DispatchQueue(label: "fr.cliche.app.enregistrement.son", qos: .userInitiated)

    /// - Parameters:
    ///   - options: ce qu'on enregistre en plus de l'écran (son du Mac, micro, webcam).
    ///   - media: capture du micro et de la webcam, préparée et mise en route par l'appelant.
    init(target: RecordingTarget, folder: URL, fps: Int = 30, options: RecordingOptions = RecordingOptions(),
         media: MediaCapture? = nil) {
        self.target = target
        self.folder = folder
        self.fps = min(max(fps, 1), 120)
        self.options = options
        self.media = media
        super.init()
    }

    deinit {
        // Enregistreur abandonné en cours de route : on ne laisse ni flux, ni suivi de souris, ni fichier à moitié écrit.
        guard let session else { return }
        let stream = session.stream
        let tracker = session.tracker
        let writer = session.writer
        stream.stopCapture(completionHandler: nil)
        Task { @MainActor in tracker.stop() }
        sampleQueue.async { writer.cancel() }
        media?.detach()
        session.sideWriters.forEach { $0.cancel() }
    }

    var isRecording: Bool {
        lock.withLock { phase == .recording }
    }

    // MARK: - Pause

    var isPaused: Bool {
        lock.withLock { session?.pauses.isPaused ?? false }
    }

    /// Durée enregistrée jusqu'ici, pauses déduites (0 tant que la première image n'est pas arrivée).
    var elapsed: Double {
        lock.withLock {
            guard let session, let first = session.firstFrameHost else { return 0 }
            let pauses = session.pauses
            return max(0, pauses.recordingTime(CursorTracker.hostTime()) - pauses.recordingTime(first))
        }
    }

    /// Met l'enregistrement en pause : ce qui se passe ensuite n'est ni filmé ni entendu, jusqu'à `resume()`.
    /// La vidéo ne garde aucune trace de la pause. Renvoie faux s'il n'y a rien à mettre en pause.
    @discardableResult
    func pause() -> Bool {
        let now = CursorTracker.hostTime()
        guard let session = lock.withLock({ phase == .recording ? self.session : nil }),
              session.pauses.pause(at: now) else { return false }
        let tracker = session.tracker
        Task { @MainActor in tracker.notePause(hostTime: now) }
        return true
    }

    @discardableResult
    func resume() -> Bool {
        let now = CursorTracker.hostTime()
        guard let session = lock.withLock({ phase == .recording ? self.session : nil }),
              session.pauses.resume(at: now) else { return false }
        let tracker = session.tracker
        Task { @MainActor in tracker.noteResume(hostTime: now) }
        // L'écran a pu changer pendant la pause sans rien envoyer depuis : on écrit son état à la reprise.
        let time = session.fileTime(forHost: now)
        sampleQueue.async { session.writer.resume(at: time) }
        return true
    }

    /// La zone enregistrée a bougé à l'écran (fenêtre déplacée) : la souris est mesurée dans la nouvelle.
    @MainActor
    func updateRegion(_ region: CGRect) {
        lock.withLock { session?.tracker }?.updateRegion(region)
    }

    /// Retard de la première image sur l'horloge hôte lors du dernier enregistrement, en secondes
    /// (quelques dizaines de millisecondes si les deux horloges sont bien les mêmes). Sert à l'auto-test.
    var firstFrameDelay: Double? {
        lock.withLock { lastFirstFrameDelay }
    }

    // MARK: - Démarrage

    /// Démarre la capture (crée le dossier au besoin). Lance une erreur si la cible est introuvable ou l'accès refusé.
    func start() async throws {
        let stale: CaptureSession? = try lock.withLock {
            guard phase == .idle || phase == .interrupted else { throw RecordingError.alreadyRecording }
            let stale = session
            session = nil
            phase = .starting
            return stale
        }
        // Un enregistrement interrompu et jamais terminé : on l'abandonne.
        if let stale { await discard(stale) }

        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let session = try await makeSession()
            // Témoin « en cours » : s'il reste là après un plantage, l'enregistrement pourra être récupéré.
            RecordingStore.savePending(PendingRecording(pointWidth: Double(session.pointSize.width),
                                                        pointHeight: Double(session.pointSize.height),
                                                        fps: fps, kind: target.kind, createdAt: session.createdAt),
                                       in: folder)
            // La session est en place avant le démarrage du flux : la première image peut arriver tout de suite.
            lock.withLock { self.session = session }
            await session.tracker.start()
            do {
                try await session.stream.startCapture()
                try lock.withLock {
                    if let error = session.earlyError { throw error }
                    phase = .recording
                }
                media?.attach(microphone: session.microphone, camera: session.camera)
            } catch {
                lock.withLock { self.session = nil }
                await discard(session)
                throw error
            }
        } catch {
            lock.withLock { phase = .idle }
            RecordingStore.removeWorkFiles(in: folder)
            throw Self.userFacing(error)
        }
    }

    private func makeSession() async throws -> CaptureSession {
        // Pour une fenêtre, on cherche aussi parmi celles qui ne sont pas à l'écran (autre bureau, réduite).
        let onScreenOnly: Bool
        if case .window = target { onScreenOnly = false } else { onScreenOnly = true }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: onScreenOnly)

        let filter: SCContentFilter
        /// Taille de ce que montre le filtre (l'écran ou la fenêtre), en points.
        let bounds: CGSize
        /// Zone à garder dans le repère du filtre ; nil = tout.
        let local: CGRect?
        let displayID: CGDirectDisplayID?
        switch target {
        case .display(let id):
            filter = try displayFilter(id, in: content)
            bounds = CGDisplayBounds(id).size
            local = nil
            displayID = id
        case .area(let id, let rect):
            filter = try displayFilter(id, in: content)
            let displayBounds = CGDisplayBounds(id)
            bounds = displayBounds.size
            local = rect.offsetBy(dx: -displayBounds.minX, dy: -displayBounds.minY)
            displayID = id
        case .window(let id, let frame, let crop):
            guard let window = content.windows.first(where: { $0.windowID == id }) else {
                throw RecordingError.windowNotFound
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            bounds = frame.size
            local = crop.offsetBy(dx: -frame.minX, dy: -frame.minY)
            displayID = Self.display(at: CGPoint(x: crop.midX, y: crop.midY))
        }

        let scale = Self.scale(of: filter, displayID: displayID)
        guard let geometry = CaptureGeometry(region: local, bounds: bounds, scale: scale) else {
            throw RecordingSetupError.regionTooSmall
        }

        let configuration = SCStreamConfiguration()
        configuration.width = geometry.pixelWidth
        configuration.height = geometry.pixelHeight
        if let sourceRect = geometry.sourceRect { configuration.sourceRect = sourceRect }
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        // Le curseur est redessiné au montage.
        configuration.showsCursor = false
        configuration.queueDepth = 6
        configuration.scalesToFit = false
        configuration.captureResolution = .best
        configuration.capturesAudio = options.systemAudio
        if options.systemAudio {
            configuration.sampleRate = 48_000
            configuration.channelCount = 2
            // Les sons de Cliché lui-même ne sont pas enregistrés.
            configuration.excludesCurrentProcessAudio = true
        }
        // Fenêtre seule : sans son ombre, l'image fait exactement la taille de la fenêtre.
        configuration.ignoreShadowsSingleWindow = true

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        if options.systemAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        }

        let tracker = await CursorTracker(region: target.regionRect,
                                          journalURL: folder.appendingPathComponent(RecordingFiles.journal))
        let writer = RecordingFrameWriter(url: folder.appendingPathComponent(RecordingFiles.video), fps: fps)
        // Sans fraction de seconde : la date relue dans info.json (ISO 8601) est exactement celle-ci.
        let createdAt = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let session = CaptureSession(stream: stream, tracker: tracker, writer: writer,
                                     clock: stream.synchronizationClock ?? CMClockGetHostTimeClock(),
                                     pointSize: geometry.pointSize, createdAt: createdAt)

        // Le son et la webcam vont chacun dans leur fichier ; le début de chacun est noté dans le journal,
        // pour pouvoir les recaler si l'enregistrement est interrompu.
        func sideWriter(_ file: String) -> SideTrackWriter {
            SideTrackWriter(url: folder.appendingPathComponent(file), clock: session.pauses) { time in
                Task { @MainActor in tracker.noteMediaStart(file: file, hostTime: time) }
            }
        }
        if options.systemAudio { session.systemAudio = sideWriter(RecordingFiles.systemAudio) }
        if options.microphone, media?.hasMicrophone == true { session.microphone = sideWriter(RecordingFiles.microphone) }
        if options.camera, media?.hasCamera == true { session.camera = sideWriter(RecordingFiles.camera) }
        return session
    }

    /// Tout l'écran, sans les fenêtres de Cliché (barre d'enregistrement, cadre de sélection…).
    private func displayFilter(_ id: CGDirectDisplayID, in content: SCShareableContent) throws -> SCContentFilter {
        guard let display = content.displays.first(where: { $0.displayID == id }) else {
            throw RecordingError.displayNotFound
        }
        let processID = ProcessInfo.processInfo.processIdentifier
        let bundleID = Bundle.main.bundleIdentifier
        let ours = content.applications.filter {
            $0.processID == processID || (bundleID != nil && $0.bundleIdentifier == bundleID)
        }
        return SCContentFilter(display: display, excludingApplications: ours, exceptingWindows: [])
    }

    /// Pixels par point de ce que montre le filtre.
    private static func scale(of filter: SCContentFilter, displayID: CGDirectDisplayID?) -> CGFloat {
        let reported = CGFloat(filter.pointPixelScale)
        if reported > 0 { return reported }
        if let displayID, let mode = CGDisplayCopyDisplayMode(displayID), mode.width > 0 {
            return CGFloat(mode.pixelWidth) / CGFloat(mode.width)
        }
        return 1
    }

    private static func display(at point: CGPoint) -> CGDirectDisplayID? {
        var id = CGDirectDisplayID()
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &id, &count) == .success, count > 0 else { return nil }
        return id
    }

    /// Traduit les erreurs de ScreenCaptureKit qui viennent d'un accès refusé.
    private static func userFacing(_ error: Error) -> Error {
        if error is RecordingError || error is RecordingSetupError { return error }
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain {
            if nsError.code == SCStreamError.Code.userDeclined.rawValue || !CGPreflightScreenCaptureAccess() {
                return RecordingError.permissionDenied
            }
        }
        return error
    }

    // MARK: - Arrêt

    /// Arrête, termine le fichier, écrit cursor.json et info.json dans le dossier, renvoie le résultat.
    func stop() async throws -> RecordingResult {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let (session, halt): (CaptureSession, Task<CursorTracker.RawTrack, Never>) = try lock.withLock {
            guard let current = self.session, phase == .recording || phase == .interrupted else {
                throw RecordingError.notRecording
            }
            // Après une interruption, la session est déjà figée (à l'instant de l'interruption).
            let task = current.halt ?? beginHalt(current, atHostTime: now, stopStream: true)
            phase = .stopping
            return (current, task)
        }
        defer {
            lock.withLock {
                self.session = nil
                phase = .idle
            }
        }
        let raw = await halt.value
        let writer = session.writer
        media?.detach()
        do {
            let (end, endHost, firstFrameHost) = lock.withLock { (session.end, session.endHost, session.firstFrameHost) }
            let summary = try await finish(writer, at: end)
            lock.withLock { lastFirstFrameDelay = session.firstFrameDelay }

            // La durée qui compte est celle du fichier tel qu'il sera relu.
            let asset = AVURLAsset(url: writer.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            var duration = summary.duration
            if let measured = try? await asset.load(.duration).seconds, measured.isFinite, measured > 0 {
                duration = measured
            }

            // Le son et la webcam : chaque fichier commence à son propre instant, on note son retard
            // sur la vidéo de l'écran (en temps enregistré, donc pauses retirées).
            let videoStart = session.hostSeconds(fromStream: summary.firstTime)
            let stopped = endHost ?? CursorTracker.hostTime()
            var audio: [RecordingAudioFile] = []
            for (kind, side) in [(AudioTrackKind.system, session.systemAudio), (AudioTrackKind.microphone, session.microphone)] {
                guard let done = await side?.finish(atHostTime: stopped) else { continue }
                audio.append(RecordingAudioFile(kind: kind, file: done.url.lastPathComponent,
                                                offset: done.firstRecordingTime - videoStart))
            }
            let camera = await session.camera?.finish(atHostTime: stopped)

            let info = RecordingInfo(pixelWidth: summary.pixelWidth, pixelHeight: summary.pixelHeight,
                                     pointWidth: Double(session.pointSize.width),
                                     pointHeight: Double(session.pointSize.height),
                                     duration: duration, fps: fps, kind: target.kind, createdAt: session.createdAt,
                                     audio: audio.isEmpty ? nil : audio,
                                     cameraOffset: camera.map { $0.firstRecordingTime - videoStart })
            let pauses = session.pauses.snapshot
            // Instant réel de la première image : son instant dans le fichier, plus les pauses qui l'ont précédée.
            let start = firstFrameHost ?? videoStart
            let track = CursorTracker.track(from: raw, start: start, duration: duration, pauses: pauses)

            try RecordingStore.write(info, track, in: folder)
            RecordingStore.removeWorkFiles(in: folder)
            return RecordingResult(folder: folder, videoURL: writer.url, info: info, track: track)
        } catch {
            // Tout ce qui est déjà sur le disque est gardé si c'est récupérable : une erreur à la toute fin
            // (disque plein, encodeur) ne doit pas faire perdre une demi-heure d'enregistrement.
            let stopped = lock.withLock { session.endHost } ?? CursorTracker.hostTime()
            for side in session.sideWriters { _ = await side.finish(atHostTime: stopped) }
            if case RecordingError.noFrames = error {} else if await RecordingRecovery.recover(folder),
                                                               let contents = try? RecordingStore.load(folder: folder) {
                return RecordingResult(folder: folder, videoURL: contents.videoURL, info: contents.info, track: contents.track)
            }
            try? FileManager.default.removeItem(at: writer.url)
            session.sideWriters.forEach { $0.cancel() }
            RecordingStore.removeWorkFiles(in: folder)
            throw error
        }
    }

    /// Abandonne l'enregistrement en cours : tout s'arrête et ce qui a été écrit est supprimé.
    func cancel() async {
        let session: CaptureSession? = lock.withLock {
            guard phase == .recording || phase == .interrupted, let current = self.session else { return nil }
            self.session = nil
            phase = .stopping
            return current
        }
        guard let session else { return }
        await discard(session)
        RecordingStore.removeWorkFiles(in: folder)
        RecordingStore.removeIfEmpty(folder)
        lock.withLock { phase = .idle }
    }

    /// Fige la session à l'instant `time` : les images plus tardives sont ignorées, le suivi de la souris
    /// s'arrête, le flux aussi. À appeler sous verrou, une seule fois par session.
    private func beginHalt(_ session: CaptureSession, atHostTime time: CMTime,
                           stopStream: Bool) -> Task<CursorTracker.RawTrack, Never> {
        // Pendant une pause, l'enregistrement s'arrête là où la pause a commencé. À partir d'ici,
        // l'horloge de l'enregistrement refuse tout ce qui est plus tardif (images, son, caméra).
        let endHost = session.pauses.stop(at: time.seconds)
        let end = session.fileTime(forHost: endHost)
        session.endHost = endHost
        let queue = sampleQueue
        let task = Task { () -> CursorTracker.RawTrack in
            queue.async { session.writer.cutoff = end }
            let raw = await session.tracker.stop()
            if stopStream { try? await session.stream.stopCapture() }
            return raw
        }
        session.end = end
        session.halt = task
        return task
    }

    /// Termine le fichier vidéo, sur la file des images (après les images déjà en attente).
    private func finish(_ writer: RecordingFrameWriter, at end: CMTime) async throws -> RecordingFrameWriter.Summary {
        try await withCheckedThrowingContinuation { continuation in
            sampleQueue.async {
                writer.finish(at: end) { continuation.resume(with: $0) }
            }
        }
    }

    /// Abandonne une session : arrête tout et supprime le fichier commencé.
    private func discard(_ session: CaptureSession) async {
        media?.detach()
        if let halt = lock.withLock({ session.halt }) {
            _ = await halt.value
        } else {
            await session.tracker.stop()
            try? await session.stream.stopCapture()
        }
        session.sideWriters.forEach { $0.cancel() }
        let writer = session.writer
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sampleQueue.async {
                writer.cancel()
                continuation.resume()
            }
        }
    }

    // MARK: - Images et interruptions

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid, let session = lock.withLock({ self.session }), session.stream === stream else { return }
        if type == .audio {
            // Le son du Mac, sur sa propre file.
            session.systemAudio?.appendAudio(sampleBuffer, hostTime: session.hostTime(fromStream: sampleBuffer.presentationTimeStamp))
            return
        }
        guard type == .screen else { return }
        let writer = session.writer
        // Une image restée en attente (encodeur occupé) part dès que possible, même si l'écran ne bouge plus.
        writer.retryPending()
        // ScreenCaptureKit envoie aussi des tampons sans image (écran inchangé, flux suspendu…).
        if Self.isComplete(sampleBuffer), let buffer = sampleBuffer.imageBuffer {
            let time = sampleBuffer.presentationTimeStamp
            let host = session.hostSeconds(fromStream: time)
            if let shift = session.pauses.shift(at: host) {
                if session.firstFrameDelay == nil {
                    session.firstFrameDelay = CursorTracker.hostTime() - host
                    lock.withLock { session.firstFrameHost = host }
                    let tracker = session.tracker
                    Task { @MainActor in tracker.noteFirstFrame(hostTime: host) }
                }
                // Dans le fichier, le temps passé en pause n'existe pas.
                writer.append(buffer, at: shift > 0 ? time - CMTime(seconds: shift, preferredTimescale: 1_000_000_000) : time)
            } else if session.pauses.isPaused {
                // En pause : rien n'est écrit. L'image est gardée de côté pour la reprise.
                writer.hold(buffer)
            } else if !session.pauses.snapshot.isStopped {
                // Image prise pendant une pause déjà finie, arrivée après la reprise : c'est l'état de
                // l'écran à la reprise, on l'écrit à cet instant-là (et on ne la garde pas pour plus tard).
                writer.hold(buffer)
                writer.resume(at: session.fileTime(forHost: host))
            }
        } else {
            // Écran immobile : ScreenCaptureKit n'envoie plus d'image. On réécrit la dernière de temps en
            // temps, pour que le fichier avance (et reste récupérable) même pendant une longue explication.
            let time = sampleBuffer.presentationTimeStamp
            if time.isNumeric, let shift = session.pauses.shift(at: session.hostSeconds(fromStream: time)) {
                writer.keepAlive(at: shift > 0 ? time - CMTime(seconds: shift, preferredTimescale: 1_000_000_000) : time)
            }
        }
        if let failure = writer.failure {
            interrupt(session, error: failure, stopStream: true)
        }
    }

    private static func isComplete(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int else { return false }
        return SCFrameStatus(rawValue: rawStatus) == .complete
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let session: CaptureSession? = lock.withLock {
            guard let session = self.session, session.stream === stream else { return nil }
            // Erreur pendant le démarrage : c'est `start()` qui la signalera.
            if phase == .starting { session.earlyError = error }
            return session
        }
        if let session { interrupt(session, error: error, stopStream: false) }
    }

    /// Le flux s'est arrêté tout seul, ou l'écriture a échoué : on fige la session et on prévient.
    private func interrupt(_ session: CaptureSession, error: Error, stopStream: Bool) {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let claimed: Bool = lock.withLock {
            guard phase == .recording, self.session === session else { return false }
            phase = .interrupted
            _ = beginHalt(session, atHostTime: now, stopStream: stopStream)
            return true
        }
        guard claimed else { return }
        let reported = Self.userFacing(error)
        DispatchQueue.main.async { self.onInterruption?(reported) }
    }
}

// MARK: - Session de capture

/// Ce qui vit le temps d'un enregistrement.
private final class CaptureSession: @unchecked Sendable {
    let stream: SCStream
    let tracker: CursorTracker
    let writer: RecordingFrameWriter
    /// Horloge des images du flux (en pratique, l'horloge hôte).
    let clock: CMClock
    /// Taille de la zone réellement capturée, en points.
    let pointSize: CGSize
    let createdAt: Date

    /// Tant que la session vit, le Mac ne met pas l'écran en veille (on peut parler longtemps sans toucher
    /// à rien, et la capture s'arrêterait avec l'écran).
    private let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled],
                                                                 reason: "Enregistrement de l'écran")

    deinit {
        ProcessInfo.processInfo.endActivity(activity)
    }

    /// Pauses de l'enregistrement : la même horloge pour l'écran, le son, la caméra et la souris.
    let pauses = RecordingClock()
    // Fichiers écrits à côté de la vidéo de l'écran ; fixés avant le démarrage du flux.
    var systemAudio: SideTrackWriter?
    var microphone: SideTrackWriter?
    var camera: SideTrackWriter?

    var sideWriters: [SideTrackWriter] { [systemAudio, microphone, camera].compactMap { $0 } }

    // Sous le verrou de l'enregistreur.
    var halt: Task<CursorTracker.RawTrack, Never>?
    /// Instant de l'arrêt dans le fichier de l'écran (horloge du flux, pauses retirées).
    var end = CMTime.invalid
    /// Instant de l'arrêt sur l'horloge hôte.
    var endHost: Double?
    /// Instant de la première image écrite, sur l'horloge hôte.
    var firstFrameHost: Double?
    var earlyError: Error?

    // Sur la file des images uniquement.
    var firstFrameDelay: Double?

    init(stream: SCStream, tracker: CursorTracker, writer: RecordingFrameWriter, clock: CMClock,
         pointSize: CGSize, createdAt: Date) {
        self.stream = stream
        self.tracker = tracker
        self.writer = writer
        self.clock = clock
        self.pointSize = pointSize
        self.createdAt = createdAt
    }

    func streamTime(fromHost time: CMTime) -> CMTime {
        let host = CMClockGetHostTimeClock()
        return CFEqual(clock, host) ? time : CMSyncConvertTime(time, from: host, to: clock)
    }

    func hostTime(fromStream time: CMTime) -> CMTime {
        let host = CMClockGetHostTimeClock()
        return CFEqual(clock, host) ? time : CMSyncConvertTime(time, from: clock, to: host)
    }

    func hostSeconds(fromStream time: CMTime) -> Double {
        hostTime(fromStream: time).seconds
    }

    /// Instant du fichier de l'écran pour un instant de l'horloge hôte : l'horloge du flux, pauses retirées.
    /// Un instant pris dans une pause donne le début de cette pause.
    func fileTime(forHost seconds: Double) -> CMTime {
        let timeline = pauses.snapshot
        let instant = timeline.clamped(seconds)
        let stream = streamTime(fromHost: CMTime(seconds: instant, preferredTimescale: 1_000_000_000))
        let paused = timeline.pausedDuration(before: instant)
        return paused > 0 ? stream - CMTime(seconds: paused, preferredTimescale: 1_000_000_000) : stream
    }
}

private enum RecordingSetupError: LocalizedError {
    case regionTooSmall

    var errorDescription: String? {
        switch self {
        case .regionTooSmall: return "La zone à enregistrer est trop petite ou en dehors de l'écran."
        }
    }
}

// MARK: - Géométrie

/// Zone capturée, calée sur la grille de pixels avec des dimensions paires (exigées par l'encodeur) :
/// une zone qui tombe entre deux pixels serait rééchantillonnée, donc floue.
struct CaptureGeometry: Equatable {
    static let minimumPixels = 32

    /// Zone à capturer dans le repère de l'écran ou de la fenêtre, en points ; nil = tout.
    var sourceRect: CGRect?
    var pixelWidth: Int
    var pixelHeight: Int
    /// Taille de la zone capturée, en points.
    var pointSize: CGSize

    /// `region` : zone voulue dans le repère de l'écran ou de la fenêtre (nil = tout) ; `bounds` : taille
    /// de l'écran ou de la fenêtre ; les deux en points. Renvoie nil si la zone est vide ou minuscule.
    init?(region: CGRect?, bounds: CGSize, scale: CGFloat) {
        guard scale > 0, bounds.width > 0, bounds.height > 0 else { return nil }
        let wanted = (region ?? CGRect(origin: .zero, size: bounds)).standardized
        guard let x = Self.align(origin: wanted.minX, length: wanted.width, bound: bounds.width, scale: scale),
              let y = Self.align(origin: wanted.minY, length: wanted.height, bound: bounds.height, scale: scale)
        else { return nil }
        pixelWidth = x.length
        pixelHeight = y.length
        pointSize = CGSize(width: CGFloat(x.length) / scale, height: CGFloat(y.length) / scale)
        let aligned = CGRect(x: CGFloat(x.origin) / scale, y: CGFloat(y.origin) / scale,
                             width: pointSize.width, height: pointSize.height)
        let coversEverything = x.origin == 0 && y.origin == 0
            && x.length == Int((bounds.width * scale).rounded()) && y.length == Int((bounds.height * scale).rounded())
        sourceRect = coversEverything ? nil : aligned
    }

    /// Sur un axe, en pixels : origine et longueur entières, longueur paire, le tout dans les limites.
    private static func align(origin: CGFloat, length: CGFloat, bound: CGFloat, scale: CGFloat)
        -> (origin: Int, length: Int)? {
        guard origin.isFinite, length.isFinite, bound.isFinite else { return nil }
        let limit = Int((bound * scale).rounded())
        let start = min(max(Int((origin * scale).rounded()), 0), limit)
        let stop = min(max(Int(((origin + length) * scale).rounded()), start), limit)
        var first = start
        var count = stop - start
        if count % 2 == 1 {
            // Un pixel de plus à droite s'il y a la place, sinon à gauche, sinon un de moins.
            if first + count < limit {
                count += 1
            } else if first > 0 {
                first -= 1
                count += 1
            } else {
                count -= 1
            }
        }
        guard count >= minimumPixels else { return nil }
        return (first, count)
    }
}

// MARK: - Écriture du fichier vidéo

/// Écrit les images dans un fichier .mov. Le fichier est créé à la première image, à sa taille réelle,
/// et la session vidéo commence à l'instant de cette image.
///
/// Toutes les méthodes s'appellent depuis une même file (celle des images de ScreenCaptureKit).
final class RecordingFrameWriter: @unchecked Sendable {
    struct Summary {
        /// Instant de la première image écrite (début du temps source), sur l'horloge du flux.
        var firstTime: CMTime
        /// Durée attendue du fichier, en secondes.
        var duration: Double
        var pixelWidth: Int
        var pixelHeight: Int
        var frames: Int
    }

    let url: URL
    let fps: Int
    /// Les images datées après cet instant sont ignorées (elles arrivent pendant l'arrêt).
    var cutoff: CMTime?
    private(set) var failure: RecordingError?

    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var firstTime: CMTime?
    /// Instant de la dernière image écrite.
    private var lastTime = CMTime.invalid
    /// Dernière image reçue, si l'encodeur n'a pas encore pu la prendre.
    private var pending: (buffer: CVPixelBuffer, time: CMTime)?
    /// Dernière image reçue, réécrite à l'arrêt pour que le fichier dure jusque-là.
    private var latest: CVPixelBuffer?
    /// Dernière image reçue pendant une pause (voir `hold`).
    private var held: CVPixelBuffer?
    private var pixelWidth = 0
    private var pixelHeight = 0
    private var frames = 0
    private var isFinished = false

    /// Durée d'un fragment du fichier, en secondes : c'est au plus ce qu'un plantage fait perdre.
    static let fragmentInterval = 2.0

    init(url: URL, fps: Int) {
        self.url = url
        self.fps = max(fps, 1)
    }

    /// Débit visé : élevé, pour que le texte d'interface reste net (environ 23 Mbit/s pour un écran
    /// de portable Retina à 30 images par seconde).
    static func bitRate(width: Int, height: Int, fps: Int) -> Int {
        let wanted = Double(width * height) * Double(fps) * 0.18
        return Int(min(max(wanted, 6_000_000), 80_000_000))
    }

    /// H.264 jusqu'à 4096 × 2304 (la limite de son niveau 5.2, que tous les encodeurs matériels tiennent) ;
    /// au-delà (écrans 5K, 6K), HEVC.
    static func codec(width: Int, height: Int) -> AVVideoCodecType {
        let macroblocks = ((width + 15) / 16) * ((height + 15) / 16)
        return width <= 4096 && height <= 4096 && macroblocks <= 36_864 ? .h264 : .hevc
    }

    func append(_ buffer: CVPixelBuffer, at time: CMTime) {
        guard !isFinished, failure == nil, time.isNumeric else { return }
        if let cutoff, time > cutoff { return }
        if writer == nil {
            do {
                try open(for: buffer, at: time)
            } catch {
                fail(error)
                return
            }
        }
        // Le temps ne recule jamais dans le fichier.
        if lastTime.isValid, time <= lastTime { return }
        if let pending, time <= pending.time { return }
        pending = (buffer, time)
        latest = buffer
        // Une image vraiment écrite est plus récente que celle gardée pendant une pause.
        held = nil
        writePending()
    }

    /// Intervalle au-delà duquel une image immobile est réécrite, en secondes.
    static let keepAliveInterval = 1.0

    /// Écran immobile depuis plus d'une seconde : réécrit la dernière image à l'instant `time` du fichier.
    func keepAlive(at time: CMTime) {
        guard !isFinished, failure == nil, pending == nil, let latest, lastTime.isValid, time.isNumeric,
              (time - lastTime).seconds >= Self.keepAliveInterval else { return }
        append(latest, at: time)
    }

    /// Retente l'écriture d'une image restée en attente.
    func retryPending() {
        guard !isFinished else { return }
        writePending()
    }

    /// Image reçue pendant une pause : elle n'est pas écrite, seulement gardée pour la reprise.
    /// (Elle ne remplace pas `latest` : si l'enregistrement s'arrête pendant la pause, la vidéo se
    /// termine sur la dernière image d'avant la pause, pas sur ce qui s'est passé pendant.)
    func hold(_ buffer: CVPixelBuffer) {
        guard !isFinished, failure == nil, writer != nil else { return }
        held = buffer
    }

    /// Reprise après une pause, à l'instant `time` du fichier. L'écran a pu changer pendant la pause
    /// puis ne plus bouger : ScreenCaptureKit n'enverrait alors rien, et la vidéo montrerait l'écran
    /// d'avant la pause. On écrit donc tout de suite son état le plus récent.
    func resume(at time: CMTime) {
        guard !isFinished, failure == nil, let held else { return }
        self.held = nil
        let tick = CMTime(value: 1, timescale: 600)
        append(held, at: lastTime.isValid ? CMTimeMaximum(time, lastTime + tick) : time)
    }

    private func writePending() {
        guard failure == nil, let pending, let input, let adaptor, input.isReadyForMoreMediaData else { return }
        self.pending = nil
        if adaptor.append(pending.buffer, withPresentationTime: pending.time) {
            lastTime = pending.time
            frames += 1
        } else {
            fail(writer?.error)
        }
    }

    private func open(for buffer: CVPixelBuffer, at time: CMTime) throws {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let codec = Self.codec(width: width, height: height)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: Self.bitRate(width: width, height: height, fps: fps),
            AVVideoExpectedSourceFrameRateKey: fps,
            // Une image clé par seconde : le montage se déplace vite dans la vidéo.
            AVVideoMaxKeyFrameIntervalDurationKey: 1.0,
            // Pas d'images B : les instants écrits sont exactement ceux des images reçues.
            AVVideoAllowFrameReorderingKey: false
        ]
        if codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            compression[AVVideoH264EntropyModeKey] = AVVideoH264EntropyModeCABAC
        }
        let settings: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: compression
        ]

        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // Fichier écrit par fragments : si l'app plante ou si le courant est coupé, la vidéo reste
        // lisible jusqu'au dernier fragment, au lieu d'être entièrement perdue.
        writer.movieFragmentInterval = CMTime(seconds: Self.fragmentInterval, preferredTimescale: 600)
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw RecordingError.writerFailed("réglages vidéo refusés pour une image de \(width) × \(height) pixels.")
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(input) else {
            throw RecordingError.writerFailed("piste vidéo refusée pour une image de \(width) × \(height) pixels.")
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? RecordingError.writerFailed("impossible de créer \(url.lastPathComponent).")
        }
        writer.startSession(atSourceTime: time)

        self.writer = writer
        self.input = input
        self.adaptor = adaptor
        firstTime = time
        pixelWidth = width
        pixelHeight = height
    }

    private func fail(_ error: Error?) {
        guard failure == nil else { return }
        if let known = error as? RecordingError {
            failure = known
        } else {
            failure = .writerFailed(error?.localizedDescription ?? "erreur inconnue.")
        }
        pending = nil
        latest = nil
        held = nil
    }

    /// L'encodeur travaille en temps réel et peut être occupé un instant : on lui laisse une demi-seconde.
    private func waitUntilReady(_ input: AVAssetWriterInput) {
        var tries = 0
        while !input.isReadyForMoreMediaData, tries < 100 {
            usleep(5_000)
            tries += 1
        }
    }

    /// Termine le fichier pour qu'il dure jusqu'à `end`. `completion` est appelé une fois, sur un fil quelconque.
    func finish(at end: CMTime, completion: @escaping @Sendable (Result<Summary, Error>) -> Void) {
        guard !isFinished else {
            completion(.failure(RecordingError.notRecording))
            return
        }
        isFinished = true
        guard let writer, let input, let adaptor, let firstTime else {
            completion(.failure(failure ?? RecordingError.noFrames))
            return
        }
        if pending != nil {
            waitUntilReady(input)
            writePending()
        }
        if let failure {
            // Le fichier est gardé : écrit par fragments, il reste lisible jusqu'au dernier, et
            // l'enregistrement peut être récupéré.
            completion(.failure(failure))
            return
        }
        guard frames > 0 else {
            abandon(writer)
            completion(.failure(RecordingError.noFrames))
            return
        }

        // ScreenCaptureKit n'envoie rien tant que l'écran ne bouge pas : sans cela, le fichier s'arrêterait
        // à la dernière image reçue. On la réécrit donc une image avant la fin (sauf si la dernière image
        // écrite est déjà là, à peu de chose près), et la session se termine à l'instant de l'arrêt.
        let interval = CMTime(value: 1, timescale: CMTimeScale(fps))
        let endTime = end.isNumeric ? CMTimeMaximum(end, lastTime + interval) : lastTime + interval
        let repeatTime = endTime - interval
        if let latest, repeatTime > lastTime + CMTimeMultiplyByRatio(interval, multiplier: 1, divisor: 2) {
            waitUntilReady(input)
            if input.isReadyForMoreMediaData, adaptor.append(latest, withPresentationTime: repeatTime) {
                lastTime = repeatTime
                frames += 1
            }
        }
        writer.endSession(atSourceTime: endTime)
        input.markAsFinished()

        let summary = Summary(firstTime: firstTime, duration: (endTime - firstTime).seconds,
                              pixelWidth: pixelWidth, pixelHeight: pixelHeight, frames: frames)
        pending = nil
        latest = nil
        held = nil
        writer.finishWriting { [self] in
            if let writer = self.writer, writer.status == .completed {
                completion(.success(summary))
            } else {
                let detail = self.writer?.error?.localizedDescription ?? "le fichier n'a pas pu être terminé."
                completion(.failure(RecordingError.writerFailed(detail)))
            }
        }
    }

    /// Abandonne l'écriture et supprime le fichier commencé.
    func cancel() {
        isFinished = true
        pending = nil
        latest = nil
        held = nil
        if let writer { abandon(writer) }
    }

    private func abandon(_ writer: AVAssetWriter) {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: - Auto-test

/// Auto-test : enregistre l'écran principal pendant environ 2 secondes dans un dossier temporaire, relit
/// le fichier et renvoie des lignes de rapport. Le dossier est supprimé ensuite.
enum RecordingSelfTest {
    static func run() async -> [String] {
        var report = Report()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cliche-autotest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let displayID = CGMainDisplayID()
        let bounds = CGDisplayBounds(displayID)
        report.add("Auto-test de l'enregistrement d'écran")
        report.add("Autorisation « Enregistrement de l'écran » : "
                   + (CGPreflightScreenCaptureAccess() ? "accordée" : "pas accordée (le démarrage va sans doute échouer)"))
        report.add("Écran principal : \(Int(bounds.width)) × \(Int(bounds.height)) points")

        let recorder = ScreenRecorder(target: .display(displayID), folder: folder, fps: 30)
        let interruption = InterruptionBox()
        recorder.onInterruption = { interruption.set($0) }

        // Démarrage.
        do {
            try await recorder.start()
            report.add("Démarrage : OK")
        } catch {
            report.problem("Démarrage impossible : \(error.localizedDescription)")
            return report.finished()
        }
        let started = CursorTracker.hostTime()
        report.check(recorder.isRecording, "isRecording après le démarrage : oui", "isRecording est faux après le démarrage")
        do {
            try await recorder.start()
            report.problem("Un deuxième start() pendant l'enregistrement aurait dû être refusé")
        } catch RecordingError.alreadyRecording {
            report.add("Deuxième start() pendant l'enregistrement : refusé, comme prévu")
        } catch {
            report.problem("Deuxième start() : erreur inattendue (\(error.localizedDescription))")
        }

        try? await Task.sleep(nanoseconds: 2_000_000_000)

        // Arrêt.
        let elapsed = CursorTracker.hostTime() - started
        let result: RecordingResult
        do {
            result = try await recorder.stop()
            report.add("Arrêt : OK, après \(seconds(elapsed)) d'enregistrement")
        } catch {
            report.problem("Arrêt impossible : \(error.localizedDescription)")
            if let error = interruption.value {
                report.problem("Interruption signalée : \(error.localizedDescription)")
            }
            return report.finished()
        }
        report.check(!recorder.isRecording, "isRecording après l'arrêt : non", "isRecording est encore vrai après l'arrêt")
        do {
            _ = try await recorder.stop()
            report.problem("Un deuxième stop() aurait dû être refusé")
        } catch RecordingError.notRecording {
            report.add("Deuxième stop() : refusé, comme prévu")
        } catch {
            report.problem("Deuxième stop() : erreur inattendue (\(error.localizedDescription))")
        }

        // Vidéo.
        let info = result.info
        report.check(abs(info.duration - elapsed) < 0.5,
                     "Durée du fichier : \(seconds(info.duration)) pour \(seconds(elapsed)) d'enregistrement",
                     "Durée du fichier : \(seconds(info.duration)), alors que l'enregistrement a duré \(seconds(elapsed))")
        let sizeLine = "Taille : \(info.pixelWidth) × \(info.pixelHeight) pixels pour "
            + "\(number(info.pointWidth)) × \(number(info.pointHeight)) points (échelle \(number(info.scale)))"
        let sizeIsRight = info.pixelWidth % 2 == 0 && info.pixelHeight % 2 == 0
            && abs(info.pointWidth - Double(bounds.width)) < 1.5 && abs(info.pointHeight - Double(bounds.height)) < 1.5
        report.check(sizeIsRight, sizeLine, sizeLine + " : ne correspond pas à l'écran, ou dimensions impaires")
        let fileSize = (try? result.videoURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        report.check(fileSize > 0, "Fichier vidéo : \(RecordingFiles.video), \(fileSize / 1024) Ko",
                     "Fichier vidéo absent ou vide")
        await readBack(result, into: &report)

        // Souris.
        let track = result.track
        if let first = track.samples.first, let last = track.samples.last {
            let xs = track.samples.map(\.x)
            let ys = track.samples.map(\.y)
            let line = "Positions de la souris : \(track.samples.count), de \(seconds(first.t)) à \(seconds(last.t)), "
                + "x de \(number(xs.min() ?? 0)) à \(number(xs.max() ?? 0)), "
                + "y de \(number(ys.min() ?? 0)) à \(number(ys.max() ?? 0)) (0 à 1 = dans l'écran)"
            let ordered = zip(track.samples, track.samples.dropFirst()).allSatisfy { $0.t <= $1.t }
            let inRange = first.t == 0 && last.t <= info.duration + 0.001 && last.t > info.duration - 0.5
            report.check(ordered && inRange, line, line + " : instants désordonnés ou hors de la durée de la vidéo")
        } else {
            report.problem("Positions de la souris : aucune")
        }
        let clicksInRange = track.clicks.allSatisfy { $0.t >= 0 && $0.t <= info.duration }
        report.check(clicksInRange, "Clics : \(track.clicks.count)" + (track.clicks.isEmpty ? " (clique pendant le test pour en voir)" : ""),
                     "Clics : \(track.clicks.count), dont certains hors de la durée de la vidéo")
        if track.shapes.isEmpty {
            report.problem("Formes de curseur : aucune (forme illisible, le curseur ne pourra pas être redessiné tel quel)")
        } else {
            let details = track.shapes.map { shape -> String in
                let readable = NSBitmapImageRep(data: shape.png) != nil
                return "\(number(shape.width)) × \(number(shape.height)) points, point actif (\(number(shape.hotspotX)) ; "
                    + "\(number(shape.hotspotY))), PNG de \(shape.png.count) octets" + (readable ? "" : " ILLISIBLE")
            }
            let readable = track.shapes.allSatisfy { NSBitmapImageRep(data: $0.png) != nil }
            let consistent = track.shapeChanges.first?.t == 0
                && track.shapeChanges.allSatisfy { track.shapes.indices.contains($0.shape) && track.shapes[$0.shape].id == $0.shape }
            let line = "Formes de curseur : \(track.shapes.count) (\(details.joined(separator: " | "))), "
                + "\(track.shapeChanges.count) changement(s)"
            report.check(readable && consistent, line, line + " : image illisible ou changements incohérents")
        }

        // Fichiers JSON.
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let data = try Data(contentsOf: folder.appendingPathComponent(RecordingFiles.cursor))
            let reread = try decoder.decode(CursorTrack.self, from: data)
            report.check(reread == track, "\(RecordingFiles.cursor) : \(data.count / 1024) Ko, relu à l'identique",
                         "\(RecordingFiles.cursor) : le contenu relu diffère de la piste renvoyée")
        } catch {
            report.problem("\(RecordingFiles.cursor) illisible : \(error.localizedDescription)")
        }
        do {
            let data = try Data(contentsOf: folder.appendingPathComponent(RecordingFiles.info))
            let reread = try decoder.decode(RecordingInfo.self, from: data)
            report.check(reread == info, "\(RecordingFiles.info) : relu à l'identique",
                         "\(RecordingFiles.info) : le contenu relu diffère des informations renvoyées")
        } catch {
            report.problem("\(RecordingFiles.info) illisible : \(error.localizedDescription)")
        }

        // Horloges et interruption.
        if let delay = recorder.firstFrameDelay {
            let line = "Retard de la première image sur l'horloge de la souris : \(Int((delay * 1000).rounded())) ms"
            report.check(abs(delay) < 1, line, line + " : les deux horloges ne semblent pas être les mêmes")
        } else {
            report.problem("Retard de la première image sur l'horloge de la souris : inconnu")
        }
        if let error = interruption.value {
            report.problem("Interruption signalée pendant le test : \(error.localizedDescription)")
        } else {
            report.add("Interruption signalée : aucune")
        }
        return report.finished()
    }

    /// Relit la vidéo image par image et vérifie qu'elle correspond à ce qui a été annoncé.
    private static func readBack(_ result: RecordingResult, into report: inout Report) async {
        let info = result.info
        let asset = AVURLAsset(url: result.videoURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                report.problem("Relecture : le fichier n'a pas de piste vidéo")
                return
            }
            let size = try await track.load(.naturalSize)
            let duration = try await asset.load(.duration).seconds
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                report.problem("Relecture : AVAssetReader refuse la piste vidéo")
                return
            }
            reader.add(output)
            guard reader.startReading() else {
                report.problem("Relecture impossible : \(reader.error?.localizedDescription ?? "erreur inconnue")")
                return
            }
            var frames = 0
            var firstTime = Double.nan
            var lastTime = Double.nan
            var colors: Int?
            while let sample = output.copyNextSampleBuffer() {
                guard let image = sample.imageBuffer else { continue }
                let time = sample.presentationTimeStamp.seconds
                if frames == 0 {
                    firstTime = time
                    colors = distinctColors(in: image)
                }
                lastTime = time
                frames += 1
            }
            guard reader.status == .completed else {
                report.problem("Relecture interrompue après \(frames) image(s) : "
                               + (reader.error?.localizedDescription ?? "erreur inconnue"))
                return
            }

            let line = "Relecture avec AVAssetReader : \(frames) image(s) de \(Int(size.width)) × \(Int(size.height)) pixels, "
                + "de \(seconds(firstTime)) à \(seconds(lastTime)), durée \(seconds(duration))"
            let matches = frames > 0 && Int(size.width) == info.pixelWidth && Int(size.height) == info.pixelHeight
                && abs(duration - info.duration) < 0.01 && abs(firstTime) < 0.01 && lastTime < duration
            report.check(matches, line, line + " : ne correspond pas aux informations de l'enregistrement")
            if frames > 0, frames < 5 {
                report.add("(Peu d'images : normal si rien n'a bougé à l'écran pendant le test.)")
            }
            if let colors {
                report.check(colors > 1, "Première image : \(colors) couleurs différentes sur 400 points sondés",
                             "Première image unie (une seule couleur) : l'écran n'a sans doute pas été capturé")
            } else {
                report.problem("Première image illisible")
            }
        } catch {
            report.problem("Relecture impossible : \(error.localizedDescription)")
        }
    }

    /// Nombre de couleurs différentes sur une grille de 20 × 20 points : 1 = image unie.
    private static func distinctColors(in image: CVPixelBuffer) -> Int? {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { return nil }
        let width = CVPixelBufferGetWidth(image)
        let height = CVPixelBufferGetHeight(image)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(image)
        guard width > 0, height > 0, bytesPerRow >= width * 4 else { return nil }
        var colors = Set<UInt32>()
        for row in 0..<20 {
            for column in 0..<20 {
                let x = (2 * column + 1) * width / 40
                let y = (2 * row + 1) * height / 40
                colors.insert(base.load(fromByteOffset: y * bytesPerRow + x * 4, as: UInt32.self))
            }
        }
        return colors.count
    }

    private static func seconds(_ value: Double) -> String {
        number(value) + " s"
    }

    /// Nombre à la française : deux décimales au plus, virgule.
    private static func number(_ value: Double) -> String {
        guard value.isFinite else { return "?" }
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text.replacingOccurrences(of: ".", with: ",")
    }

    private struct Report {
        private var lines: [String] = []
        private var problems = 0

        mutating func add(_ line: String) {
            lines.append(line)
        }

        mutating func problem(_ line: String) {
            problems += 1
            lines.append("PROBLÈME — " + line)
        }

        mutating func check(_ condition: Bool, _ line: String, _ failure: String) {
            if condition { add(line) } else { problem(failure) }
        }

        func finished() -> [String] {
            let verdict = problems == 0
                ? "Résultat : tout est bon."
                : "Résultat : \(problems) problème(s), voir les lignes marquées « PROBLÈME »."
            return lines + ["Dossier temporaire supprimé.", verdict]
        }
    }

    /// Retient l'interruption signalée par l'enregistreur (sur le fil principal) pour le rapport.
    private final class InterruptionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var error: Error?

        var value: Error? { lock.withLock { error } }

        func set(_ error: Error) {
            lock.withLock { self.error = error }
        }
    }
}
