import AVFoundation
import CoreMedia

/// Qualité d'un export vidéo : le débit visé.
enum VideoExportQuality: String, CaseIterable, Identifiable {
    case light, balanced, best

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: return "Légère (pour partager)"
        case .balanced: return "Équilibrée"
        case .best: return "Maximale"
        }
    }

    /// Bits accordés à chaque pixel de chaque image, en H.264 (voir `VideoExporter.bitRate`).
    var bitsPerPixel: Double {
        switch self {
        case .light: return 0.04
        case .balanced: return 0.08
        case .best: return 0.16
        }
    }

    /// Débit du son, en bits par seconde : 128 kbit/s en stéréo ne s'entend pas à l'oreille ;
    /// 96 kbit/s reste propre pour une voix, et allège encore un fichier fait pour être partagé.
    var audioBitRate: Int { self == .light ? 96_000 : 128_000 }
}

/// Export en cours ; `cancel()` l'interrompt.
///
/// Les images composées et le son mixé sont lus dans la vidéo montée, puis donnés à l'encodeur au rythme
/// où il les demande : chaque piste a sa file, et rien n'est jamais ajouté à une piste qui n'est pas prête
/// (ce serait une exception, donc un plantage).
final class VideoExportTask: @unchecked Sendable {
    /// Une piste de l'export : ce que le lecteur produit pour elle passe à l'encodeur, sur une file à elle.
    private final class Channel: @unchecked Sendable {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
        let queue: DispatchQueue
        /// Vrai pour la piste vidéo : c'est elle qui donne l'avancement.
        let reportsProgress: Bool
        /// Échantillon déjà lu, que l'encodeur n'a pas encore pu prendre. Lu et modifié sur `queue` seulement.
        var pending: CMSampleBuffer?
        /// Vrai dès que la piste n'écrira plus rien. Lu et modifié sur `queue` seulement.
        var isDone = false

        init(output: AVAssetReaderOutput, input: AVAssetWriterInput, label: String, reportsProgress: Bool) {
            self.output = output
            self.input = input
            self.queue = DispatchQueue(label: label, qos: .userInitiated)
            self.reportsProgress = reportsProgress
        }
    }

    private let url: URL
    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let channels: [Channel]
    /// Durée de la vidéo montée.
    private let duration: CMTime
    /// Vide quand toutes les pistes ont fini.
    private let group = DispatchGroup()

    private let lock = NSLock()
    private var isCancelled = false
    /// Première panne rencontrée.
    private var failure: VideoError?
    /// Vrai quand les pistes ont fini et qu'on termine (ou abandonne) le fichier.
    private var isConcluding = false
    /// L'export se garde lui-même en vie jusqu'à la fin, même si personne ne retient ce qu'a renvoyé `export`.
    private var keepAlive: VideoExportTask?

    /// Appelés sur le fil principal, et lâchés dès la fin annoncée : `completion` n'est donc appelé qu'une
    /// fois, et `progress` plus jamais ensuite.
    private var onProgress: ((Double) -> Void)?
    private var onCompletion: ((Error?) -> Void)?
    /// Dernier avancement annoncé. Lu et modifié sur la file de la piste vidéo seulement.
    private var announced = 0.0

    /// Prépare la lecture de la vidéo montée et l'écriture du fichier, sans rien démarrer.
    fileprivate init(_ rendered: RenderComposition, to url: URL, codec: VideoCodec, quality: VideoExportQuality,
                     progress: @escaping (Double) -> Void, completion: @escaping (Error?) -> Void) throws {
        let composition = rendered.composition
        let videoComposition = rendered.videoComposition
        let duration = composition.duration
        let size = videoComposition.renderSize
        guard url.isFileURL else { throw VideoError.exportFailed("l'emplacement choisi n'est pas un fichier") }
        guard duration.isNumeric, duration > .zero else { throw VideoError.exportFailed("la vidéo montée est vide") }
        guard size.width >= 2, size.height >= 2, size.width.isFinite, size.height.isFinite else {
            throw VideoError.exportFailed("la taille de la vidéo n'est pas valable")
        }
        let videoTracks = composition.tracks(withMediaType: .video)
        guard !videoTracks.isEmpty else { throw VideoError.exportFailed("la vidéo montée n'a pas d'image") }

        // Lecture : les images sortent composées du moteur de rendu, telles qu'il les produit (BGRA).
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: composition)
        } catch {
            throw VideoExporter.failed("la vidéo montée ne peut pas être lue", error)
        }
        let videoOutput = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        videoOutput.videoComposition = videoComposition
        // Les images ne sont que transmises à l'encodeur : inutile de les recopier.
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else {
            throw VideoError.exportFailed("les images de la vidéo ne peuvent pas être lues")
        }
        reader.add(videoOutput)

        // Une bande son qui ne recouvre aucun passage gardé laisse une piste vide dans le montage :
        // il n'y a rien à y lire, on la laisse de côté.
        let allAudioTracks = composition.tracks(withMediaType: .audio)
        let audioTracks = allAudioTracks.filter { track in track.segments.contains { !$0.isEmpty } }
        var audioOutput: AVAssetReaderAudioMixOutput?
        if !audioTracks.isEmpty {
            // Toutes les bandes son sont mixées en une seule, au format que l'encodeur attend (48 kHz, stéréo).
            let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ])
            output.audioMix = audioTracks.count == allAudioTracks.count
                ? rendered.audioMix
                : VideoExportTask.mix(rendered.audioMix, limitedTo: audioTracks)
            // Passage accéléré ou ralenti : les voix gardent leur hauteur.
            output.audioTimePitchAlgorithm = .spectral
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                throw VideoError.exportFailed("le son de la vidéo ne peut pas être lu")
            }
            reader.add(output)
            audioOutput = output
        }

        // Écriture : un fichier MP4, dont le début suffit à lancer la lecture (pratique une fois en ligne).
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        } catch {
            throw VideoExporter.failed("le fichier ne peut pas être créé", error)
        }
        writer.shouldOptimizeForNetworkUse = true

        let frame = videoComposition.frameDuration
        let framesPerSecond = frame.isNumeric && frame.seconds > 0 ? 1 / frame.seconds : 30
        let videoSettings = VideoExporter.videoSettings(width: Int(size.width.rounded()), height: Int(size.height.rounded()),
                                                        framesPerSecond: framesPerSecond, codec: codec, quality: quality)
        guard writer.canApply(outputSettings: videoSettings, forMediaType: .video) else {
            throw VideoError.exportFailed("format vidéo non pris en charge sur ce Mac")
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        // Rien ne presse : l'encodeur prend le temps qu'il lui faut, et dit quand il est prêt pour la suite.
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else {
            throw VideoError.exportFailed("la piste vidéo ne peut pas être ajoutée au fichier")
        }
        writer.add(videoInput)
        var channels = [Channel(output: videoOutput, input: videoInput, label: "fr.cliche.app.export.image",
                                reportsProgress: true)]

        if let audioOutput {
            let audioSettings = VideoExporter.audioSettings(quality: quality)
            guard writer.canApply(outputSettings: audioSettings, forMediaType: .audio) else {
                throw VideoError.exportFailed("format du son non pris en charge sur ce Mac")
            }
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            audioInput.expectsMediaDataInRealTime = false
            guard writer.canAdd(audioInput) else {
                throw VideoError.exportFailed("la piste son ne peut pas être ajoutée au fichier")
            }
            writer.add(audioInput)
            channels.append(Channel(output: audioOutput, input: audioInput, label: "fr.cliche.app.export.son",
                                    reportsProgress: false))
        }

        self.url = url
        self.reader = reader
        self.writer = writer
        self.channels = channels
        self.duration = duration
        self.onProgress = progress
        self.onCompletion = completion
    }

    /// Le même mixage, limité aux pistes lues : le lecteur refuse un réglage qui vise une piste qu'on ne lui a pas confiée.
    private static func mix(_ mix: AVAudioMix?, limitedTo tracks: [AVAssetTrack]) -> AVAudioMix? {
        guard let mix else { return nil }
        let kept = Set(tracks.map(\.trackID))
        let limited = AVMutableAudioMix()
        limited.inputParameters = mix.inputParameters.filter { kept.contains($0.trackID) }
        return limited
    }

    /// Lance la lecture et l'écriture. En cas d'échec, rien n'est laissé derrière et `completion` n'est pas appelé.
    fileprivate func start() throws {
        guard reader.startReading() else {
            throw VideoExporter.failed("la lecture de la vidéo n'a pas démarré", reader.error)
        }
        // L'écriture refuse de démarrer si le fichier existe déjà.
        try? FileManager.default.removeItem(at: url)
        guard writer.startWriting() else {
            let error = writer.error
            reader.cancelReading()
            try? FileManager.default.removeItem(at: url)
            throw VideoExporter.failed("le fichier ne peut pas être écrit", error)
        }
        writer.startSession(atSourceTime: .zero)
        lock.withLock { keepAlive = self }

        for channel in channels {
            group.enter()
            // L'encodeur appelle ce bloc, sur la file de la piste, chaque fois qu'il peut recevoir la suite.
            channel.input.requestMediaDataWhenReady(on: channel.queue) { [weak self, weak channel] in
                guard let self, let channel else { return }
                self.transfer(channel)
            }
        }
        group.notify(queue: .global(qos: .userInitiated)) {
            self.conclude()
        }
        watchWriter()
    }

    /// Interrompt l'export : `completion` reçoit `VideoError.cancelled` et le fichier commencé est supprimé.
    /// Sans effet une fois la fin annoncée. Peut être appelé depuis n'importe quel fil.
    func cancel() {
        lock.withLock { isCancelled = true }
        stopChannels()
    }

    // MARK: - Pistes

    private var shouldStop: Bool {
        lock.withLock { isCancelled || failure != nil }
    }

    /// Donne à l'encodeur ce qu'il peut prendre. Appelé sur la file de la piste.
    private func transfer(_ channel: Channel) {
        guard !channel.isDone else { return }
        while channel.input.isReadyForMoreMediaData {
            guard !shouldStop else {
                finish(channel)
                return
            }
            guard let sample = channel.pending ?? channel.output.copyNextSampleBuffer() else {
                // Plus rien à lire : c'est la fin de la vidéo, à moins que la lecture ait échoué.
                if reader.status == .failed {
                    fail("la lecture de la vidéo a échoué", reader.error)
                }
                finish(channel)
                return
            }
            channel.pending = nil
            // Lire une image (donc la composer) prend du temps : on vérifie de nouveau que l'encodeur est prêt
            // juste avant de la lui donner. S'il ne l'est plus, elle attend son prochain appel.
            guard channel.input.isReadyForMoreMediaData else {
                channel.pending = sample
                break
            }
            guard channel.input.append(sample) else {
                fail("l'encodage a échoué", writer.error)
                finish(channel)
                return
            }
            if channel.reportsProgress { announceProgress(upTo: sample.presentationTimeStamp) }
        }
        // L'encodeur n'est pas prêt : il rappellera. Sauf si l'écriture s'est arrêtée, auquel cas il ne
        // rappellera jamais.
        if writer.status != .writing {
            fail("l'écriture du fichier a échoué", writer.error)
            finish(channel)
        }
    }

    /// La piste n'écrira plus rien. Appelé sur sa file ; sans effet la deuxième fois.
    private func finish(_ channel: Channel) {
        guard !channel.isDone else { return }
        channel.isDone = true
        channel.pending = nil
        // Sans cela, l'autre piste pourrait attendre indéfiniment les échantillons de celle-ci.
        if writer.status == .writing { channel.input.markAsFinished() }
        group.leave()
    }

    /// Demande à chaque piste de s'arrêter, sur sa file : on n'attend pas que l'encodeur la rappelle.
    private func stopChannels() {
        for channel in channels {
            channel.queue.async {
                self.finish(channel)
            }
        }
    }

    /// Retient la première panne et arrête les pistes.
    private func fail(_ reason: String, _ underlying: Error?) {
        lock.lock()
        if failure == nil { failure = VideoExporter.failed(reason, underlying) }
        lock.unlock()
        stopChannels()
    }

    /// Si l'écriture échoue entre deux appels de l'encodeur (disque plein, encodeur en panne…), plus personne
    /// n'est rappelé : sans ce coup d'œil régulier, l'export resterait bloqué jusqu'à ce qu'on l'annule.
    private func watchWriter() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            let isOver = self.lock.withLock { self.isConcluding }
            guard !isOver else { return }
            if self.writer.status == .failed {
                self.fail("l'écriture du fichier a échoué", self.writer.error)
            } else {
                self.watchWriter()
            }
        }
    }

    /// Avancement, d'après l'instant de la dernière image écrite. Appelé sur la file de la piste vidéo.
    private func announceProgress(upTo time: CMTime) {
        let fraction = min(max(time.seconds / duration.seconds, 0), 1)
        // Au plus une annonce par centième : inutile d'occuper le fil principal à chaque image.
        guard fraction.isFinite, fraction >= announced + 0.01 else { return }
        announced = fraction
        DispatchQueue.main.async {
            self.onProgress?(fraction)
        }
    }

    // MARK: - Fin

    /// Toutes les pistes ont fini (plus personne ne lit ni n'écrit) : on termine le fichier, ou on l'abandonne.
    private func conclude() {
        lock.lock()
        isConcluding = true
        let cancelled = isCancelled
        let firstFailure = failure
        lock.unlock()

        if cancelled {
            abandon(VideoError.cancelled)
        } else if let firstFailure {
            abandon(firstFailure)
        } else if reader.status == .failed {
            abandon(VideoExporter.failed("la lecture de la vidéo a échoué", reader.error))
        } else if writer.status != .writing {
            abandon(VideoExporter.failed("l'écriture du fichier a échoué", writer.error))
        } else {
            // Le fichier dure exactement ce que dure la vidéo montée, son compris.
            writer.endSession(atSourceTime: duration)
            writer.finishWriting {
                if self.writer.status == .completed {
                    self.announceEnd(nil)
                } else {
                    self.abandon(VideoExporter.failed("le fichier n'a pas pu être terminé", self.writer.error))
                }
            }
        }
    }

    /// Arrête la lecture et l'écriture, puis annonce l'échec.
    private func abandon(_ error: Error) {
        if reader.status == .reading { reader.cancelReading() }
        if writer.status == .writing { writer.cancelWriting() }
        announceEnd(error)
    }

    /// Annonce la fin sur le fil principal, une seule fois. Après un échec ou une annulation, il ne reste pas de fichier.
    private func announceEnd(_ error: Error?) {
        DispatchQueue.main.async {
            // Annulé pendant qu'on terminait le fichier : c'est l'annulation qui compte.
            let cancelled = self.lock.withLock { self.isCancelled }
            let outcome: Error? = cancelled ? VideoError.cancelled : error
            if outcome != nil { try? FileManager.default.removeItem(at: self.url) }
            let progress = self.onProgress
            let completion = self.onCompletion
            self.onProgress = nil
            self.onCompletion = nil
            self.lock.withLock { self.keepAlive = nil }
            if outcome == nil { progress?(1) }
            completion?(outcome)
        }
    }
}

/// Export MP4 à débit choisi : la vidéo montée est relue image par image et encodée au débit que donne
/// la qualité demandée. (`VideoRenderer.export`, lui, laisse macOS viser la meilleure qualité possible,
/// d'où des fichiers très lourds.)
enum VideoExporter {
    /// En dessous, même une petite vidéo se dégrade à vue d'œil.
    static let minimumBitRate = 1_000_000
    /// Au-dessus, le fichier grossit sans que l'image y gagne (et certains lecteurs peinent à suivre).
    static let maximumBitRate = 60_000_000
    /// À qualité égale, HEVC se contente d'environ 40 % de débit en moins que H.264.
    static let hevcFactor = 0.6

    /// Débit vidéo visé, en bits par seconde.
    ///
    /// Le débit suit la quantité d'image à décrire : nombre de pixels × images par seconde × un nombre de
    /// bits par pixel qui dépend de la qualité. En H.264, 0,08 bit par pixel donne environ 5 Mbit/s en
    /// 1080p à 30 images par seconde, ce qu'utilisent les plateformes de vidéo en ligne : c'est le réglage
    /// « Équilibrée ». « Légère » en demande la moitié (un enregistrement d'écran, où presque rien ne bouge
    /// d'une image à l'autre, le supporte bien), « Maximale » le double (le texte fin reste net même
    /// pendant les zooms et les défilements). HEVC compresse mieux : il reçoit environ 40 % de moins.
    ///
    /// Le résultat est borné : pas moins de 1 Mbit/s, pas plus de 60 Mbit/s.
    static func bitRate(width: Int, height: Int, framesPerSecond: Double, codec: VideoCodec,
                        quality: VideoExportQuality) -> Int {
        let pixels = Double(max(width, 0)) * Double(max(height, 0))
        let bitsPerPixel = quality.bitsPerPixel * (codec == .hevc ? hevcFactor : 1)
        let wanted = pixels * frameRate(framesPerSecond) * bitsPerPixel
        return Int(min(max(wanted, Double(minimumBitRate)), Double(maximumBitRate)).rounded())
    }

    /// Cadence ramenée entre 1 et 120 images par seconde (30 si elle n'est pas connue).
    private static func frameRate(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 1), 120) : 30
    }

    /// Réglages d'encodage de l'image : H.264 (profil High) ou HEVC, au débit visé, couleurs Rec. 709.
    static func videoSettings(width: Int, height: Int, framesPerSecond: Double, codec: VideoCodec,
                              quality: VideoExportQuality) -> [String: Any] {
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate(width: width, height: height, framesPerSecond: framesPerSecond,
                                              codec: codec, quality: quality),
            AVVideoExpectedSourceFrameRateKey: Int(frameRate(framesPerSecond).rounded()),
            // Une image clé toutes les deux secondes au plus : on se déplace vite dans la vidéo, sans
            // dépenser trop de débit en images complètes.
            AVVideoMaxKeyFrameIntervalDurationKey: 2.0
        ]
        if codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            compression[AVVideoH264EntropyModeKey] = AVVideoH264EntropyModeCABAC
        }
        return [
            AVVideoCodecKey: codec == .h264 ? AVVideoCodecType.h264 : AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            // Les images composées sont rendues en Rec. 709 (voir `RenderCompositor`) : on l'annonce.
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: compression
        ]
    }

    /// Réglages d'encodage du son : AAC, 48 kHz, stéréo.
    static func audioSettings(quality: VideoExportQuality) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: quality.audioBitRate
        ]
    }

    /// « raison (ce qu'en dit macOS) » : la raison en français, suivie du détail donné par le système s'il y en a un.
    fileprivate static func failed(_ reason: String, _ underlying: Error?) -> VideoError {
        guard let underlying else { return .exportFailed(reason) }
        let error = underlying as NSError
        var detail = "\(error.localizedDescription) [\(error.domain) \(error.code)"
        if let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            detail += ", \(cause.domain) \(cause.code)"
        }
        return .exportFailed("\(reason) (\(detail)])")
    }

    /// Exporte en MP4, au débit que donne `quality`. À appeler sur le fil principal, comme tout ce qui
    /// touche au document ; `progress` (de 0 à 1) et `completion` y sont appelés aussi.
    /// - Returns: l'export en cours ; `cancel()` l'interrompt (`completion` reçoit alors `VideoError.cancelled`).
    ///   nil si l'export n'a pas pu démarrer : `completion` a déjà reçu l'erreur.
    @discardableResult
    static func export(_ doc: EditorDocument,
                       to url: URL,
                       codec: VideoCodec,
                       size: VideoExportSize = .maximum,
                       quality: VideoExportQuality = .balanced,
                       progress: @escaping (Double) -> Void,
                       completion: @escaping (Error?) -> Void) -> VideoExportTask? {
        do {
            let rendered = try VideoRenderer.makeComposition(doc, maxSize: size.maxSize)
            let task = try VideoExportTask(rendered, to: url, codec: codec, quality: quality,
                                           progress: progress, completion: completion)
            try task.start()
            return task
        } catch {
            completion(error)
            return nil
        }
    }
}
