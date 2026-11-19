import AVFoundation
import CoreMedia

/// Écrit ce qui s'enregistre à côté de l'écran — le son du Mac, le micro ou la webcam — dans son propre fichier.
///
/// Pourquoi un fichier par piste, plutôt que tout dans la vidéo de l'écran : chacune a son format et son
/// rythme, connus seulement quand le premier échantillon arrive ; et une piste qui pose problème (micro
/// débranché, caméra capricieuse) ne doit pas faire perdre l'enregistrement de l'écran. Ici, une piste
/// qui échoue manque simplement à l'arrivée (`finish` renvoie nil).
///
/// Le fichier est écrit par fragments, comme la vidéo de l'écran : après un plantage, il reste lisible.
/// Les instants reçus sont ceux de l'horloge hôte ; les pauses en sont retirées grâce à l'horloge partagée
/// de l'enregistrement, la même pour toutes les pistes, qui restent ainsi synchronisées.
///
/// Utilisable depuis n'importe quel fil.
final class SideTrackWriter: @unchecked Sendable {
    struct Summary: Equatable {
        var url: URL
        /// Instant du premier échantillon écrit, sur l'horloge hôte.
        var firstHostTime: Double
        /// Le même, en temps enregistré (pauses retirées).
        var firstRecordingTime: Double
        /// Nombre de morceaux de son ou d'images écrits.
        var samples: Int
    }

    let url: URL
    private let clock: RecordingClock
    /// Appelé une fois, au premier échantillon écrit, avec son instant sur l'horloge hôte (fil quelconque).
    private let onFirstSample: (@Sendable (Double) -> Void)?

    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var sessionStart = CMTime.invalid
    private var firstHostTime: Double?
    private var firstRecordingTime: Double?
    /// Fin du dernier morceau de son écrit, ou instant de la dernière image (temps du fichier).
    private var lastEnd = CMTime.invalid
    private var samples = 0
    private var failed = false
    private var isFinished = false

    /// Débit du son : 64 kbit/s par canal (voix nette en mono, musique correcte en stéréo).
    static let audioBitRatePerChannel = 64_000

    init(url: URL, clock: RecordingClock, onFirstSample: (@Sendable (Double) -> Void)? = nil) {
        self.url = url
        self.clock = clock
        self.onFirstSample = onFirstSample
    }

    /// Nombre d'échantillons écrits jusqu'ici.
    var writtenSamples: Int { lock.withLock { samples } }

    /// Instant du fichier pour un instant de l'horloge hôte ; nil pendant une pause ou après l'arrêt.
    private func fileTime(for hostTime: CMTime) -> CMTime? {
        guard hostTime.isNumeric, let shift = clock.shift(at: hostTime.seconds) else { return nil }
        // Dans l'unité de temps de l'échantillon : son rythme (48 000 mesures par seconde…) reste exact.
        return shift > 0 ? hostTime - CMTime(seconds: shift, preferredTimescale: max(hostTime.timescale, 600)) : hostTime
    }

    // MARK: - Son

    /// Ajoute un morceau de son non compressé. `hostTime` : instant de son début sur l'horloge hôte.
    func appendAudio(_ sample: CMSampleBuffer, hostTime: CMTime) {
        guard sample.isValid, sample.numSamples > 0 else { return }
        var started: Double?
        lock.lock()
        defer {
            lock.unlock()
            if let started { onFirstSample?(started) }
        }
        guard !isFinished, !failed, let time = fileTime(for: hostTime) else { return }
        if writer == nil {
            guard openAudio(for: sample, at: time) else {
                fail()
                return
            }
            firstHostTime = hostTime.seconds
            firstRecordingTime = time.seconds
            started = hostTime.seconds
        }
        guard let input else { return }
        // Après une pause, un morceau qui commencerait avant la fin du précédent est jeté : le son ne se recouvre jamais.
        if lastEnd.isValid, time < lastEnd - CMTime(value: 2, timescale: 1000) { return }
        // Encodeur occupé : on ne peut pas attendre (le son continue d'arriver), ce morceau est perdu.
        guard input.isReadyForMoreMediaData else { return }
        guard let retimed = Self.retimed(sample, to: time), input.append(retimed) else {
            fail()
            return
        }
        lastEnd = time + sample.duration
        samples += 1
    }

    /// Le même morceau de son, daté à l'instant `time`.
    private static func retimed(_ sample: CMSampleBuffer, to time: CMTime) -> CMSampleBuffer? {
        if sample.presentationTimeStamp == time { return sample }
        guard var timing = try? sample.sampleTimingInfo(at: 0) else { return nil }
        timing.presentationTimeStamp = time
        timing.decodeTimeStamp = .invalid
        return try? CMSampleBuffer(copying: sample, withNewTiming: [timing])
    }

    /// Réglages d'encodage (AAC) pour un son de ce format ; nil si on ne sait pas l'encoder.
    static func audioSettings(for description: AudioStreamBasicDescription) -> [String: Any]? {
        let channels = Int(description.mChannelsPerFrame)
        guard description.mFormatID == kAudioFormatLinearPCM, (1...2).contains(channels), description.mSampleRate > 0 else {
            return nil
        }
        // L'encodeur prend 44,1 ou 48 kHz tels quels ; le reste (casque Bluetooth à 16 ou 24 kHz…) est converti en 48 kHz.
        let rate = description.mSampleRate == 44_100 ? 44_100 : 48_000
        return [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: channels * audioBitRatePerChannel
        ]
    }

    private func openAudio(for sample: CMSampleBuffer, at time: CMTime) -> Bool {
        guard let description = sample.formatDescription?.audioStreamBasicDescription,
              let settings = Self.audioSettings(for: description) else { return false }
        return open(mediaType: .audio, settings: settings, at: time)
    }

    // MARK: - Images (webcam)

    /// Ajoute une image. `hostTime` : instant de sa prise sur l'horloge hôte.
    func appendVideo(_ buffer: CVPixelBuffer, hostTime: CMTime) {
        var started: Double?
        lock.lock()
        defer {
            lock.unlock()
            if let started { onFirstSample?(started) }
        }
        guard !isFinished, !failed, let time = fileTime(for: hostTime) else { return }
        // Le temps ne recule jamais dans le fichier.
        if lastEnd.isValid, time <= lastEnd { return }
        if writer == nil {
            guard openVideo(for: buffer, at: time) else {
                fail()
                return
            }
            firstHostTime = hostTime.seconds
            firstRecordingTime = time.seconds
            started = hostTime.seconds
        }
        guard let input, let adaptor else { return }
        // Encodeur occupé : cette image est sautée.
        guard input.isReadyForMoreMediaData else { return }
        guard adaptor.append(buffer, withPresentationTime: time) else {
            fail()
            return
        }
        lastEnd = time
        samples += 1
    }

    /// Réglages d'encodage (H.264) pour une image de webcam de cette taille ; nil si elle ne convient pas.
    static func videoSettings(width: Int, height: Int) -> [String: Any]? {
        guard width >= 32, height >= 32, width <= 4096, height <= 4096, width % 2 == 0, height % 2 == 0 else { return nil }
        // Environ 3,7 Mbit/s en 1280 × 720 : large pour un visage dans une pastille.
        let bitRate = min(max(width * height * 4, 1_500_000), 12_000_000)
        return [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoMaxKeyFrameIntervalDurationKey: 1.0,
                AVVideoAllowFrameReorderingKey: false
            ] as [String: Any]
        ]
    }

    private func openVideo(for buffer: CVPixelBuffer, at time: CMTime) -> Bool {
        guard let settings = Self.videoSettings(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)) else {
            return false
        }
        return open(mediaType: .video, settings: settings, at: time)
    }

    // MARK: - Fichier

    private func open(mediaType: AVMediaType, settings: [String: Any], at time: CMTime) -> Bool {
        try? FileManager.default.removeItem(at: url)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov),
              writer.canApply(outputSettings: settings, forMediaType: mediaType) else { return false }
        writer.movieFragmentInterval = CMTime(seconds: RecordingFrameWriter.fragmentInterval, preferredTimescale: 600)
        let input = AVAssetWriterInput(mediaType: mediaType, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        if mediaType == .video {
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        }
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: time)
        self.writer = writer
        self.input = input
        sessionStart = time
        return true
    }

    /// À appeler sous verrou.
    private func fail() {
        failed = true
        if let writer, writer.status == .writing { writer.cancelWriting() }
        writer = nil
        input = nil
        adaptor = nil
        try? FileManager.default.removeItem(at: url)
    }

    /// Termine le fichier à l'instant `hostTime` de l'horloge hôte. Renvoie nil si rien n'a été écrit
    /// ou si l'écriture a échoué : le fichier est alors supprimé.
    func finish(atHostTime hostTime: Double) async -> Summary? {
        var alreadyFinished = false
        let state: (AVAssetWriter, AVAssetWriterInput, Summary, CMTime)? = lock.withLock {
            guard !isFinished else {
                alreadyFinished = true
                return nil
            }
            isFinished = true
            guard let writer, let input, !failed, samples > 0,
                  let firstHostTime, let firstRecordingTime else { return nil }
            let summary = Summary(url: url, firstHostTime: firstHostTime, firstRecordingTime: firstRecordingTime,
                                  samples: samples)
            return (writer, input, summary, sessionStart)
        }
        guard let (writer, input, summary, start) = state else {
            // Rien d'écrit : on ne laisse pas de fichier vide. (Déjà terminé : on ne touche à rien.)
            if !alreadyFinished { cancel() }
            return nil
        }
        // Tout ce qui dépasse l'instant de l'arrêt est retiré, comme pour la vidéo de l'écran.
        let end = CMTime(seconds: clock.recordingTime(hostTime), preferredTimescale: 1_000_000_000)
        if end.isNumeric, end > start + CMTime(value: 1, timescale: 100) {
            writer.endSession(atSourceTime: end)
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return summary
    }

    /// Abandonne l'écriture et supprime le fichier commencé.
    func cancel() {
        lock.withLock {
            isFinished = true
            if let writer, writer.status == .writing { writer.cancelWriting() }
            writer = nil
            input = nil
            adaptor = nil
        }
        try? FileManager.default.removeItem(at: url)
    }
}
