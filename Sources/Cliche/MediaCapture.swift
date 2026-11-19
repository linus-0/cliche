import AVFoundation
import CoreMedia

// Micro et webcam : repérage des appareils, autorisations, et capture pendant un enregistrement d'écran.
// (Le son du Mac, lui, vient de ScreenCaptureKit : voir `ScreenRecorder`.)

/// Micros et caméras branchés au Mac.
enum MediaDevices {
    static func microphones() -> [AVCaptureDevice] {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio,
                                                     position: .unspecified).devices
        return unique(found)
    }

    static func cameras() -> [AVCaptureDevice] {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                                     mediaType: .video, position: .unspecified).devices
        return unique(found)
    }

    private static func unique(_ devices: [AVCaptureDevice]) -> [AVCaptureDevice] {
        var seen = Set<String>()
        return devices.filter { seen.insert($0.uniqueID).inserted }
    }

    /// Le micro choisi s'il est toujours branché, sinon celui du système.
    static func microphone(id: String?) -> AVCaptureDevice? {
        if let id, let device = AVCaptureDevice(uniqueID: id), device.hasMediaType(.audio) { return device }
        return AVCaptureDevice.default(for: .audio)
    }

    /// La caméra choisie si elle est toujours branchée, sinon celle du système.
    static func camera(id: String?) -> AVCaptureDevice? {
        if let id, let device = AVCaptureDevice(uniqueID: id), device.hasMediaType(.video) { return device }
        return AVCaptureDevice.default(for: .video)
    }
}

enum MediaError: LocalizedError {
    case microphoneUnavailable, cameraUnavailable

    var errorDescription: String? {
        switch self {
        case .microphoneUnavailable:
            return "Le micro ne peut pas être utilisé. Il est peut-être débranché, ou déjà pris par une autre app."
        case .cameraUnavailable:
            return "La caméra ne peut pas être utilisée. Elle est peut-être débranchée, ou déjà prise par une autre app."
        }
    }
}

/// Capture du micro et / ou de la webcam.
///
/// La capture peut tourner sans rien écrire (aperçu de la caméra avant de lancer l'enregistrement) ; pendant
/// un enregistrement, `attach` lui confie les fichiers où écrire le son du micro et les images de la caméra.
final class MediaCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate,
                          AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// Pour l'aperçu (`AVCaptureVideoPreviewLayer`).
    let session = AVCaptureSession()
    let microphone: AVCaptureDevice?
    let camera: AVCaptureDevice?

    private let audioOutput = AVCaptureAudioDataOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    /// Mise en route et arrêt (appels bloquants) hors du fil principal.
    private let controlQueue = DispatchQueue(label: "fr.cliche.app.media", qos: .userInitiated)
    private let audioQueue = DispatchQueue(label: "fr.cliche.app.media.micro", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "fr.cliche.app.media.camera", qos: .userInitiated)

    private let lock = NSLock()
    private var microphoneWriter: SideTrackWriter?
    private var cameraWriter: SideTrackWriter?
    private var level: Float = 0

    /// - Parameters:
    ///   - microphone: micro à capter (nil : pas de micro).
    ///   - camera: caméra à filmer (nil : pas de caméra).
    init(microphone: AVCaptureDevice?, camera: AVCaptureDevice?) throws {
        self.microphone = microphone
        self.camera = camera
        super.init()

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if let camera {
            guard let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else {
                throw MediaError.cameraUnavailable
            }
            session.addInput(input)
            // 1280 × 720 suffit largement pour une pastille, et ménage le processeur.
            if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
            videoOutput.alwaysDiscardsLateVideoFrames = true
            guard session.canAddOutput(videoOutput) else { throw MediaError.cameraUnavailable }
            session.addOutput(videoOutput)
            // Format natif des caméras et des encodeurs vidéo, quand il est proposé.
            let preferred = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            if videoOutput.availableVideoPixelFormatTypes.contains(preferred) {
                videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: preferred]
            }
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        }

        if let microphone {
            guard let input = try? AVCaptureDeviceInput(device: microphone), session.canAddInput(input) else {
                throw MediaError.microphoneUnavailable
            }
            session.addInput(input)
            guard session.canAddOutput(audioOutput) else { throw MediaError.microphoneUnavailable }
            session.addOutput(audioOutput)
            // Carte son à plus de deux entrées : on demande un son stéréo ordinaire, seul format que
            // l'écriture sait encoder. Les micros courants (un ou deux canaux) gardent leur format d'origine.
            let channels = microphone.activeFormat.formatDescription.audioStreamBasicDescription?.mChannelsPerFrame ?? 1
            if channels > 2 {
                audioOutput.audioSettings = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 2,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false
                ]
            }
            audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
        }
    }

    var hasMicrophone: Bool { microphone != nil }
    var hasCamera: Bool { camera != nil }

    /// Niveau du micro à l'instant, de 0 (silence) à 1 (très fort).
    var microphoneLevel: Float { lock.withLock { level } }

    // MARK: - Marche / arrêt

    /// Met la capture en route (la caméra met quelques dixièmes de seconde à démarrer).
    func start() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            controlQueue.async {
                if !self.session.isRunning { self.session.startRunning() }
                continuation.resume()
            }
        }
    }

    func stop() {
        controlQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    /// À partir de maintenant, le son du micro et les images de la caméra sont écrits dans ces fichiers.
    func attach(microphone: SideTrackWriter?, camera: SideTrackWriter?) {
        lock.withLock {
            microphoneWriter = microphone
            cameraWriter = camera
        }
    }

    /// Plus rien n'est écrit (la capture continue, pour l'aperçu).
    func detach() {
        attach(microphone: nil, camera: nil)
    }

    // MARK: - Échantillons

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard sampleBuffer.isValid else { return }
        if output === audioOutput {
            let power = connection.audioChannels.map(\.averagePowerLevel).max() ?? -160
            let writer: SideTrackWriter? = lock.withLock {
                level = Self.level(fromDecibels: power)
                return microphoneWriter
            }
            writer?.appendAudio(sampleBuffer, hostTime: hostTime(of: sampleBuffer))
        } else if output === videoOutput, let image = sampleBuffer.imageBuffer {
            let writer = lock.withLock { cameraWriter }
            writer?.appendVideo(image, hostTime: hostTime(of: sampleBuffer))
        }
    }

    /// De −50 dB (ou moins) à 0 dB → de 0 à 1.
    static func level(fromDecibels decibels: Float) -> Float {
        guard decibels.isFinite else { return 0 }
        return min(max((decibels + 50) / 50, 0), 1)
    }

    /// Instant de l'échantillon sur l'horloge hôte (celle des images de l'écran et de la souris).
    private func hostTime(of sample: CMSampleBuffer) -> CMTime {
        let time = sample.presentationTimeStamp
        let host = CMClockGetHostTimeClock()
        guard let clock = session.synchronizationClock, !CFEqual(clock, host) else { return time }
        return CMSyncConvertTime(time, from: clock, to: host)
    }
}

/// Autorisations « Micro » et « Caméra » de macOS.
enum MediaPermission {
    static func isGranted(_ type: AVMediaType) -> Bool {
        AVCaptureDevice.authorizationStatus(for: type) == .authorized
    }

    /// Vrai si macOS n'a pas encore posé la question.
    static func isUndetermined(_ type: AVMediaType) -> Bool {
        AVCaptureDevice.authorizationStatus(for: type) == .notDetermined
    }

    /// Demande l'autorisation si elle n'a jamais été demandée ; renvoie vrai si elle est accordée.
    static func request(_ type: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: type)
        default: return false
        }
    }

    /// Page des Réglages Système où accorder l'autorisation.
    static func settingsURL(_ type: AVMediaType) -> URL? {
        let pane = type == .audio ? "Privacy_Microphone" : "Privacy_Camera"
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")
    }
}
