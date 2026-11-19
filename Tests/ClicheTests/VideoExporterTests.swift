import AVFoundation
import Foundation
import Testing
@testable import Cliche

// Export MP4 à débit choisi (`VideoExporter`) : débit visé, poids du fichier selon la qualité, son, annulation.
// Les vidéos de départ sont fabriquées sur place, exportées, puis relues.

/// Réglages rangés dans un domaine jetable : le cadre choisi dans un test ne déborde pas sur les autres.
private func exporterDefaults() -> (UserDefaults, String) {
    let name = "cliche-tests-exporter-\(UUID().uuidString)"
    return (UserDefaults(suiteName: name)!, name)
}

/// Cadre sans marge ni fioritures : la vidéo exportée a exactement la taille de la vidéo de départ.
private func bareFrame(_ doc: EditorDocument) {
    doc.padding = 0
    doc.cornerRadius = 0
    doc.shadow = 0
    doc.aspect = .auto
    doc.background = .solid(RGBA(hex: 0x000000))
}

/// Vrai si les deux couleurs (RGBA, 0…255) sont les mêmes à `tolerance` près sur chaque composante.
private func sameColor(_ a: [UInt8], _ b: [UInt8], tolerance: Int) -> Bool {
    zip(a.prefix(3), b.prefix(3)).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }
}

private func exporterRecordingInfo(duration: Double, audio: [RecordingAudioFile]) -> RecordingInfo {
    RecordingInfo(pixelWidth: 320, pixelHeight: 200, pointWidth: 320, pointHeight: 200, duration: duration, fps: 30,
                  kind: "display", createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                  audio: audio, cameraOffset: nil)
}

/// Ce qu'un export a annoncé. Lu et modifié sur le fil principal seulement : c'est là que l'export
/// appelle `progress` et `completion`, et là que tourne le délai de garde.
private final class ExportReport: @unchecked Sendable {
    var isAnswered = false
    var failure: Error?
    var progress: [Double] = []
    /// Nombre d'appels reçus ailleurs que sur le fil principal (il ne doit pas y en avoir).
    var offMainThread = 0
    var completions = 0
    var task: VideoExportTask?
}

/// Lance un export avec `VideoExporter` et attend sa fin.
/// - Parameter cancelAtOnce: annule l'export aussitôt lancé.
@MainActor
private func runExporter(_ doc: EditorDocument, to url: URL, quality: VideoExportQuality = .balanced,
                         cancelAtOnce: Bool = false) async -> ExportReport {
    let report = ExportReport()
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let task = VideoExporter.export(doc, to: url, codec: .h264, quality: quality, progress: { value in
            if pthread_main_np() == 0 { report.offMainThread += 1 }
            report.progress.append(value)
        }, completion: { error in
            if pthread_main_np() == 0 { report.offMainThread += 1 }
            report.completions += 1
            guard !report.isAnswered else { return }
            report.isAnswered = true
            report.failure = error
            continuation.resume()
        })
        report.task = task
        if cancelAtOnce { task?.cancel() }
        // Garde-fou : un export bloqué ferait tourner les tests jusqu'à la limite de temps de la machine.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
            guard !report.isAnswered else { return }
            report.isAnswered = true
            report.failure = VideoError.exportFailed("l'export de test n'a pas abouti en deux minutes")
            task?.cancel()
            continuation.resume()
        }
    }
    return report
}

/// Image de bruit (BGRA) : quatre bandes horizontales, de la plus calme (en haut) à la plus agitée.
/// Le bruit est tiré d'une suite pseudo-aléatoire : le même à chaque exécution pour une même `seed`.
///
/// Pourquoi des bandes plutôt qu'un bruit à pleine force : l'encodeur doit avoir besoin de tout le débit
/// qu'on lui donne, mais pouvoir aussi s'en tenir au plus bas. Un bruit trop fort coûterait plus que le
/// débit « Légère », même au réglage le plus grossier : les trois fichiers pèseraient alors pareil.
private func noiseFrame(width: Int, height: Int, seed: UInt64) throws -> CVPixelBuffer {
    var created: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                        [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &created)
    guard let buffer = created else { throw VideoError.noFrame }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw VideoError.noFrame }
    let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
    memset(base, 128, rowBytes * height)

    // Deux pixels (huit octets) à la fois. Par octet : un gris moyen, plus ou moins un écart tiré au hasard.
    let masks: [UInt64] = [0x0707_0707_0707_0707, 0x0F0F_0F0F_0F0F_0F0F, 0x1F1F_1F1F_1F1F_1F1F, 0x3F3F_3F3F_3F3F_3F3F]
    let offsets: [UInt64] = [0x7C7C_7C7C_7C7C_7C7C, 0x7878_7878_7878_7878, 0x7070_7070_7070_7070, 0x6060_6060_6060_6060]
    let opaque: UInt64 = 0xFF00_0000_FF00_0000
    let wordsPerRow = width / 2
    var state = seed == 0 ? 1 : seed
    for y in 0..<height {
        let band = min(y * masks.count / height, masks.count - 1)
        let mask = masks[band]
        let offset = offsets[band]
        let row = (base + y * rowBytes).bindMemory(to: UInt64.self, capacity: wordsPerRow)
        for index in 0..<wordsPerRow {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            row[index] = ((state & mask) &+ offset) | opaque
        }
    }
    return buffer
}

/// Écrit une vidéo H.264 dont chaque image est un bruit différent : rien ne se devine d'une image à
/// l'autre, l'encodeur de l'export a donc besoin de tout le débit qu'on lui accorde.
private func writeNoiseMovie(at url: URL, width: Int, height: Int, frames: Int, fps: Int) async throws {
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    var settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height
    ]
    // Bien plus que les débits testés : le bruit doit survivre à ce premier encodage.
    settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: 16_000_000]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height
    ])
    guard writer.canAdd(input) else { throw VideoError.exportFailed("la vidéo de bruit ne peut pas être écrite") }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? VideoError.noFrame }
    writer.startSession(atSourceTime: .zero)

    for index in 0..<frames {
        // Ajouter une image à une piste qui n'est pas prête lève une exception : on attend, puis on renonce.
        var waited = 0
        while !input.isReadyForMoreMediaData {
            guard waited < 10_000 else { throw VideoError.exportFailed("l'écriture de la vidéo de bruit n'avance plus") }
            try await Task.sleep(nanoseconds: 2_000_000)
            waited += 1
        }
        let buffer = try noiseFrame(width: width, height: height, seed: UInt64(index + 1) &* 0x9E37_79B9_7F4A_7C15)
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps))) else {
            throw writer.error ?? VideoError.noFrame
        }
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(fps)))
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? VideoError.noFrame }
}

@Test func debitViseSelonLaQualiteLaTailleEtLeCodec() {
    func rate(_ width: Int, _ height: Int, _ quality: VideoExportQuality, fps: Double = 30, codec: VideoCodec = .h264) -> Int {
        VideoExporter.bitRate(width: width, height: height, framesPerSecond: fps, codec: codec, quality: quality)
    }
    // Plus de qualité, plus de débit.
    #expect(rate(1920, 1080, .light) < rate(1920, 1080, .balanced))
    #expect(rate(1920, 1080, .balanced) < rate(1920, 1080, .best))
    // Environ 5 Mbit/s en 1080p à 30 images par seconde, pour la qualité « Équilibrée ».
    #expect(abs(rate(1920, 1080, .balanced) - 5_000_000) < 100_000, "débit : \(rate(1920, 1080, .balanced))")
    // Plus de pixels ou plus d'images par seconde, plus de débit.
    #expect(rate(1280, 720, .balanced) < rate(1920, 1080, .balanced))
    #expect(rate(1920, 1080, .balanced) < rate(2560, 1440, .balanced))
    #expect(rate(2560, 1440, .balanced) < rate(3840, 2160, .balanced))
    #expect(rate(1920, 1080, .balanced) < rate(1920, 1080, .balanced, fps: 60))
    // HEVC se contente de moins, à chaque qualité.
    for quality in VideoExportQuality.allCases {
        let h264 = rate(1920, 1080, quality)
        let hevc = rate(1920, 1080, quality, codec: .hevc)
        #expect(hevc < h264, "\(quality.rawValue) : \(hevc) contre \(h264)")
        #expect(abs(Double(hevc) - Double(h264) * 0.6) < Double(h264) * 0.05)
    }
    // Bornes : ni trop peu pour une petite vidéo, ni démesuré en 4K à 60 images par seconde.
    #expect(rate(320, 200, .light) == VideoExporter.minimumBitRate)
    #expect(rate(3840, 2160, .best, fps: 60) == VideoExporter.maximumBitRate)
    #expect(VideoExporter.minimumBitRate == 1_000_000 && VideoExporter.maximumBitRate == 60_000_000)
    for quality in VideoExportQuality.allCases {
        for codec in [VideoCodec.h264, VideoCodec.hevc] {
            for (width, height, fps) in [(2, 2, 1.0), (640, 360, 30.0), (3840, 2160, 120.0), (0, 0, 0.0), (1920, 1080, Double.nan)] {
                let value = rate(width, height, quality, fps: fps, codec: codec)
                #expect(value >= VideoExporter.minimumBitRate && value <= VideoExporter.maximumBitRate,
                        "\(width) × \(height) à \(fps) images par seconde : \(value)")
            }
        }
    }

    #expect(VideoExportQuality.allCases == [.light, .balanced, .best])
    #expect(Set(VideoExportQuality.allCases.map(\.title)).count == 3)
    #expect(VideoExportQuality(rawValue: "balanced") == .balanced && VideoExportQuality.best.id == "best")
}

@Test func reglagesDEncodageDeLExport() {
    let h264 = VideoExporter.videoSettings(width: 1920, height: 1080, framesPerSecond: 30, codec: .h264, quality: .best)
    #expect(h264[AVVideoCodecKey] as? AVVideoCodecType == AVVideoCodecType.h264)
    #expect(h264[AVVideoWidthKey] as? Int == 1920)
    #expect(h264[AVVideoHeightKey] as? Int == 1080)
    let compression = h264[AVVideoCompressionPropertiesKey] as? [String: Any]
    #expect(compression?[AVVideoAverageBitRateKey] as? Int
            == VideoExporter.bitRate(width: 1920, height: 1080, framesPerSecond: 30, codec: .h264, quality: .best))
    #expect(compression?[AVVideoProfileLevelKey] as? String == AVVideoProfileLevelH264HighAutoLevel)
    // Une image clé toutes les deux secondes au plus.
    #expect(compression?[AVVideoMaxKeyFrameIntervalDurationKey] as? Double == 2)
    let colors = h264[AVVideoColorPropertiesKey] as? [String: String]
    #expect(colors?[AVVideoColorPrimariesKey] == AVVideoColorPrimaries_ITU_R_709_2)
    #expect(colors?[AVVideoYCbCrMatrixKey] == AVVideoYCbCrMatrix_ITU_R_709_2)

    let hevc = VideoExporter.videoSettings(width: 1920, height: 1080, framesPerSecond: 30, codec: .hevc, quality: .best)
    #expect(hevc[AVVideoCodecKey] as? AVVideoCodecType == AVVideoCodecType.hevc)
    let hevcCompression = hevc[AVVideoCompressionPropertiesKey] as? [String: Any]
    #expect(hevcCompression?[AVVideoProfileLevelKey] == nil)
    #expect(hevcCompression?[AVVideoAverageBitRateKey] as? Int
            == VideoExporter.bitRate(width: 1920, height: 1080, framesPerSecond: 30, codec: .hevc, quality: .best))

    // Son : AAC 48 kHz stéréo, un peu plus léger pour la qualité « Légère ».
    let audio = VideoExporter.audioSettings(quality: .balanced)
    #expect(audio[AVFormatIDKey] as? AudioFormatID == kAudioFormatMPEG4AAC)
    #expect(audio[AVSampleRateKey] as? Int == 48_000)
    #expect(audio[AVNumberOfChannelsKey] as? Int == 2)
    #expect(audio[AVEncoderBitRateKey] as? Int == 128_000)
    #expect(VideoExporter.audioSettings(quality: .best)[AVEncoderBitRateKey] as? Int == 128_000)
    #expect(VideoExporter.audioSettings(quality: .light)[AVEncoderBitRateKey] as? Int == 96_000)
}

@MainActor
@Test func exportPlusLourdQuandLaQualiteMonte() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (defaults, suite) = exporterDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    // Deux secondes de bruit en 1280 × 720 : assez de pixels pour que les trois qualités visent des
    // débits bien distincts (environ 1,1, 2,2 et 4,4 Mbit/s).
    let source = folder.appendingPathComponent("bruit.mov")
    try await writeNoiseMovie(at: source, width: 1280, height: 720, frames: 60, fps: 30)
    let (video, first) = try await VideoSource.load(url: source)
    #expect(abs(video.duration - 2) < 0.1, "durée de départ : \(video.duration)")
    let doc = EditorDocument(video: video, firstFrame: first, defaults: defaults)
    bareFrame(doc)
    #expect(doc.recording?.edit.clips.count == 1)
    let rates = VideoExportQuality.allCases.map {
        VideoExporter.bitRate(width: 1280, height: 720, framesPerSecond: 30, codec: .h264, quality: $0)
    }
    #expect(rates[0] > VideoExporter.minimumBitRate && rates[0] < rates[1] && rates[1] < rates[2], "débits : \(rates)")

    var sizes: [Int] = []
    for quality in VideoExportQuality.allCases {
        let movie = folder.appendingPathComponent("\(quality.rawValue).mp4")
        let report = await runExporter(doc, to: movie, quality: quality)
        #expect(report.failure == nil, "export « \(quality.rawValue) » en échec : \(report.failure?.localizedDescription ?? "")")
        #expect(report.task != nil && report.completions == 1 && report.offMainThread == 0)
        // L'avancement va de 0 à 1 sans jamais reculer, et finit à 1.
        #expect(report.progress.count > 2 && report.progress.last == 1, "avancement : \(report.progress)")
        #expect(report.progress.allSatisfy { $0 >= 0 && $0 <= 1 } && report.progress == report.progress.sorted())

        let (exported, _) = try await VideoSource.load(url: movie)
        #expect(abs(exported.duration - 2) < 0.15, "durée « \(quality.rawValue) » : \(exported.duration)")
        #expect(exported.naturalSize == CGSize(width: 1280, height: 720), "taille : \(exported.naturalSize)")
        #expect(exported.audioTracks.isEmpty)
        sizes.append(try #require(try movie.resourceValues(forKeys: [.fileSizeKey]).fileSize))
    }
    #expect(sizes.count == 3)
    if sizes.count == 3 {
        #expect(sizes[0] < sizes[1] && sizes[1] < sizes[2], "poids des fichiers (légère, équilibrée, maximale) : \(sizes)")
    }
}

@MainActor
@Test func exportAvecOuSansPisteSon() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (defaults, suite) = exporterDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    // Une vidéo avec du son (mono, 44,1 kHz) : moitié gauche orangée, moitié droite bleue.
    let picture = makeImage(width: 320, height: 200, fill: CGColor(srgbRed: 0.8, green: 0.3, blue: 0.15, alpha: 1),
                            patches: [(CGRect(x: 160, y: 0, width: 160, height: 200),
                                       CGColor(srgbRed: 0.15, green: 0.35, blue: 0.8, alpha: 1))])
    let source = folder.appendingPathComponent("sonore.mov")
    try await makeMovie(at: source, frames: 45, picture: picture, tones: [440])
    let (video, first) = try await VideoSource.load(url: source)
    let doc = EditorDocument(video: video, firstFrame: first, defaults: defaults)
    bareFrame(doc)
    #expect(doc.soundtracks.count == 1)

    let movie = folder.appendingPathComponent("sonore.mp4")
    let report = await runExporter(doc, to: movie)
    #expect(report.failure == nil, "export en échec : \(report.failure?.localizedDescription ?? "")")
    let (exported, shown) = try await VideoSource.load(url: movie)
    #expect(exported.naturalSize == CGSize(width: 320, height: 200), "taille : \(exported.naturalSize)")
    #expect(abs(exported.duration - 1.5) < 0.15, "durée : \(exported.duration)")
    // Une seule piste son, au format demandé à l'encodeur, et qui dure autant que la vidéo.
    #expect(exported.audioTracks.count == 1)
    if let track = exported.audioTracks.first {
        let description = try #require(try await track.load(.formatDescriptions).first?.audioStreamBasicDescription)
        #expect(description.mFormatID == kAudioFormatMPEG4AAC)
        #expect(description.mSampleRate == 48_000 && description.mChannelsPerFrame == 2,
                "son : \(description.mSampleRate) Hz, \(description.mChannelsPerFrame) canal(aux)")
    }
    let soundDuration = exported.audioTimeRanges.first?.duration.seconds ?? 0
    #expect(abs(soundDuration - 1.5) < 0.15, "durée du son : \(soundDuration)")
    // L'image est celle de départ, avec ses couleurs.
    for point in [(80, 100), (240, 100)] {
        #expect(sameColor(pixel(shown, point.0, point.1), pixel(first, point.0, point.1), tolerance: 16),
                "\(point) : \(pixel(shown, point.0, point.1)) au lieu de \(pixel(first, point.0, point.1))")
    }

    // Une vidéo sans son : le fichier exporté n'a pas de piste son du tout.
    let silentSource = folder.appendingPathComponent("muette.mov")
    try await makeMovie(at: silentSource, frames: 30)
    let (silentVideo, silentFirst) = try await VideoSource.load(url: silentSource)
    let silentDoc = EditorDocument(video: silentVideo, firstFrame: silentFirst, defaults: defaults)
    bareFrame(silentDoc)
    #expect(silentDoc.soundtracks.isEmpty)
    let silentMovie = folder.appendingPathComponent("muette.mp4")
    let silentReport = await runExporter(silentDoc, to: silentMovie)
    #expect(silentReport.failure == nil, "export en échec : \(silentReport.failure?.localizedDescription ?? "")")
    let (silentExported, _) = try await VideoSource.load(url: silentMovie)
    #expect(silentExported.audioTracks.isEmpty)
    #expect(abs(silentExported.duration - 1) < 0.15, "durée : \(silentExported.duration)")
}

@MainActor
@Test func exportDUnEnregistrementAvecSesBandesSon() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (defaults, suite) = exporterDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    // Un enregistrement de deux secondes, avec le son du Mac (stéréo) et le micro (mono), chacun dans son fichier.
    let source = folder.appendingPathComponent(RecordingFiles.video)
    try await makeMovie(at: source, frames: 60)
    let (video, first) = try await VideoSource.load(url: source)
    let systemURL = folder.appendingPathComponent(RecordingFiles.systemAudio)
    let microphoneURL = folder.appendingPathComponent(RecordingFiles.microphone)
    _ = try await makeSoundtrack(at: systemURL, frequency: 440, duration: 2, channels: 2)
    _ = try await makeSoundtrack(at: microphoneURL, frequency: 660, duration: 1.5)
    let system = try #require(await Soundtrack.load(url: systemURL, kind: AudioTrackKind.system, offset: 0))
    // Le micro a démarré une demi-seconde après la vidéo.
    let microphone = try #require(await Soundtrack.load(url: microphoneURL, kind: AudioTrackKind.microphone, offset: 0.5))
    let info = exporterRecordingInfo(duration: video.duration, audio: [
        RecordingAudioFile(kind: AudioTrackKind.system, file: RecordingFiles.systemAudio, offset: 0),
        RecordingAudioFile(kind: AudioTrackKind.microphone, file: RecordingFiles.microphone, offset: 0.5)
    ])

    // Les deux bandes son sont mixées en une seule piste.
    let doc = EditorDocument(video: video, firstFrame: first, info: info, track: .empty, folder: nil,
                             edit: RecordingEdit(), soundtracks: [system, microphone], defaults: defaults)
    bareFrame(doc)
    #expect(try VideoRenderer.makeComposition(doc, maxSize: VideoRenderer.exportMaxSize).structure.audioTracks == 2)
    let mixed = folder.appendingPathComponent("mixe.mp4")
    let mixedReport = await runExporter(doc, to: mixed)
    #expect(mixedReport.failure == nil, "export en échec : \(mixedReport.failure?.localizedDescription ?? "")")
    let (mixedVideo, _) = try await VideoSource.load(url: mixed)
    #expect(mixedVideo.audioTracks.count == 1)
    #expect(abs(mixedVideo.duration - 2) < 0.15, "durée : \(mixedVideo.duration)")

    // Un micro démarré bien après la fin de la vidéo ne recouvre rien de ce qu'on garde : sa piste reste
    // vide dans le montage. L'export s'en passe, sans échouer.
    let late = try #require(await Soundtrack.load(url: microphoneURL, kind: AudioTrackKind.microphone, offset: 5))
    let partial = EditorDocument(video: video, firstFrame: first, info: info, track: .empty, folder: nil,
                                 edit: RecordingEdit(), soundtracks: [system, late], defaults: defaults)
    bareFrame(partial)
    let rendered = try VideoRenderer.makeComposition(partial, maxSize: VideoRenderer.exportMaxSize)
    #expect(rendered.structure.audioTracks == 2)
    let filled = rendered.composition.tracks(withMediaType: .audio).filter { track in
        track.segments.contains { !$0.isEmpty }
    }
    #expect(filled.count == 1)
    let partialMovie = folder.appendingPathComponent("partiel.mp4")
    let partialReport = await runExporter(partial, to: partialMovie)
    #expect(partialReport.failure == nil, "export en échec : \(partialReport.failure?.localizedDescription ?? "")")
    let (partialVideo, _) = try await VideoSource.load(url: partialMovie)
    #expect(partialVideo.audioTracks.count == 1)

    // Plus aucune bande son à lire : pas de piste son.
    let soundless = EditorDocument(video: video, firstFrame: first, info: info, track: .empty, folder: nil,
                                   edit: RecordingEdit(), soundtracks: [late], defaults: defaults)
    bareFrame(soundless)
    let soundlessMovie = folder.appendingPathComponent("sans-son.mp4")
    let soundlessReport = await runExporter(soundless, to: soundlessMovie)
    #expect(soundlessReport.failure == nil, "export en échec : \(soundlessReport.failure?.localizedDescription ?? "")")
    let (soundlessVideo, _) = try await VideoSource.load(url: soundlessMovie)
    #expect(soundlessVideo.audioTracks.isEmpty)
}

@MainActor
@Test func exportAnnuleNeLaisseRien() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (defaults, suite) = exporterDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let source = folder.appendingPathComponent("source.mov")
    try await makeMovie(at: source, frames: 60, tones: [440])
    let (video, first) = try await VideoSource.load(url: source)
    let doc = EditorDocument(video: video, firstFrame: first, defaults: defaults)
    bareFrame(doc)

    // Annulé aussitôt lancé : l'export se termine sur « annulé », une seule fois, et ne laisse pas de fichier.
    let movie = folder.appendingPathComponent("annule.mp4")
    let report = await runExporter(doc, to: movie, cancelAtOnce: true)
    #expect(report.task != nil)
    var wasCancelled = false
    if let failure = report.failure, case VideoError.cancelled = failure { wasCancelled = true }
    #expect(wasCancelled, "fin reçue : \(report.failure?.localizedDescription ?? "aucune erreur")")
    #expect(report.completions == 1 && report.offMainThread == 0)
    #expect(report.progress.last != 1)
    #expect(!FileManager.default.fileExists(atPath: movie.path))

    // Annuler une deuxième fois, après la fin, ne fait rien ; et rien n'est annoncé de plus.
    report.task?.cancel()
    try await Task.sleep(nanoseconds: 200_000_000)
    #expect(report.completions == 1)
    #expect(!FileManager.default.fileExists(atPath: movie.path))

    // Le même document s'exporte ensuite normalement, au même endroit.
    let again = await runExporter(doc, to: movie)
    #expect(again.failure == nil, "export en échec : \(again.failure?.localizedDescription ?? "")")
    let (exported, _) = try await VideoSource.load(url: movie)
    #expect(abs(exported.duration - 2) < 0.15, "durée : \(exported.duration)")
    #expect(exported.audioTracks.count == 1)

    // Un document sans vidéo : l'échec est annoncé tout de suite, et il n'y a rien à annuler.
    let still = EditorDocument(image: makeImage(width: 64, height: 48), pixelScale: 1, defaults: defaults)
    let nothing = folder.appendingPathComponent("rien.mp4")
    let refused = await runExporter(still, to: nothing)
    #expect(refused.task == nil && refused.failure != nil && refused.completions == 1)
    #expect(!FileManager.default.fileExists(atPath: nothing.path))
}
