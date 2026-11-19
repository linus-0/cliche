import AVFoundation
import Foundation
import ImageIO
import Testing
@testable import Cliche

// Montage et export vidéo : mise en page, couleurs, orientation, webcam en pastille, pistes son.
// Les vidéos de départ sont fabriquées sur place (voir `makeMovie`), exportées, puis relues.

/// Réglages rangés dans un domaine jetable : le cadre choisi dans un test ne déborde pas sur les autres.
private func scratchDefaults() -> (UserDefaults, String) {
    let name = "cliche-tests-\(UUID().uuidString)"
    return (UserDefaults(suiteName: name)!, name)
}

/// Cadre sans fioritures, pour savoir exactement où tombe chaque pixel.
private func plainStyle(_ doc: EditorDocument, padding: Double, background: Background) {
    doc.padding = padding
    doc.cornerRadius = 0
    doc.shadow = 0
    doc.aspect = .auto
    doc.background = background
}

@MainActor
private func exportMovie(_ doc: EditorDocument, to url: URL) async -> Error? {
    await withCheckedContinuation { continuation in
        VideoRenderer.export(doc, to: url, codec: .h264, progress: { _ in },
                             completion: { continuation.resume(returning: $0) })
    }
}

@MainActor
private func exportGIF(_ doc: EditorDocument, to url: URL) async -> Error? {
    await withCheckedContinuation { continuation in
        GIFExporter.export(doc, to: url, progress: { _ in }, completion: { continuation.resume(returning: $0) })
    }
}

/// Image de la vidéo `url` à l'instant `seconds`, telle qu'un lecteur la montrerait.
private func frame(of url: URL, at seconds: Double) async throws -> CGImage {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
}

/// Vrai si les deux couleurs (RGBA, 0…255) sont les mêmes à `tolerance` près sur chaque composante.
private func close(_ a: [UInt8], _ b: [UInt8], tolerance: Int = 10) -> Bool {
    zip(a.prefix(3), b.prefix(3)).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }
}

/// Plus grande amplitude du son de la vidéo (0 = silence, 1 = maximum), et sa durée.
private func soundLevel(of url: URL) async throws -> (peak: Float, duration: Double, tracks: Int) {
    let asset = AVURLAsset(url: url)
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    guard let track = tracks.first else { return (0, 0, 0) }
    let duration = try await track.load(.timeRange).duration.seconds
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false
    ])
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? VideoError.noFrame }
    var peak: Float = 0
    while let sample = output.copyNextSampleBuffer() {
        guard let block = sample.dataBuffer else { continue }
        let length = CMBlockBufferGetDataLength(block)
        var values = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
        guard !values.isEmpty else { continue }
        let status = values.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
        }
        guard status == noErr else { continue }
        peak = max(peak, values.map { abs($0) }.max() ?? 0)
    }
    return (peak, duration, tracks.count)
}

private func recordingInfo(duration: Double, audio: [RecordingAudioFile]? = nil, cameraOffset: Double? = nil) -> RecordingInfo {
    RecordingInfo(pixelWidth: 320, pixelHeight: 200, pointWidth: 320, pointHeight: 200, duration: duration, fps: 30,
                  kind: "display", createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                  audio: audio, cameraOffset: cameraOffset)
}

/// Écrit une bande son comme le fait un enregistrement : une note pure, du début à `duration` secondes.
/// `start` : instant du premier morceau sur l'horloge de l'enregistrement.
func makeSoundtrack(at url: URL, frequency: Double, start: Double = 100, duration: Double, channels: Int = 1,
                    sampleRate: Double = 48_000, clock: RecordingClock = RecordingClock()) async throws -> SideTrackWriter.Summary {
    let writer = SideTrackWriter(url: url, clock: clock)
    let chunk = 1024
    var position = Int((start * sampleRate).rounded())
    let end = Int(((start + duration) * sampleRate).rounded())
    while position < end {
        let tone = try makeTone(frequency: frequency, start: position, count: min(chunk, end - position),
                                sampleRate: sampleRate, channels: channels)
        writer.appendAudio(tone, hostTime: tone.presentationTimeStamp)
        position += chunk
        // L'encodeur travaille en temps réel : on lui laisse le temps de suivre.
        try await Task.sleep(nanoseconds: 500_000)
    }
    return try #require(await writer.finish(atHostTime: start + duration))
}

@MainActor
@Test func exportVideoGardeLaMiseEnPageEtLesCouleurs() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (defaults, suite) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    // Moitié gauche orangée, moitié droite bleue.
    let picture = makeImage(width: 320, height: 200, fill: CGColor(srgbRed: 0.8, green: 0.3, blue: 0.15, alpha: 1),
                            patches: [(CGRect(x: 160, y: 0, width: 160, height: 200),
                                       CGColor(srgbRed: 0.15, green: 0.35, blue: 0.8, alpha: 1))])
    let source = folder.appendingPathComponent("source.mov")
    try await makeMovie(at: source, picture: picture)
    let (video, first) = try await VideoSource.load(url: source)
    #expect(first.width == 320 && first.height == 200)

    let doc = EditorDocument(image: first, pixelScale: 1, video: video, defaults: defaults)
    doc.trimEnd = video.duration
    plainStyle(doc, padding: 40, background: .solid(RGBA(hex: 0x1E_A0_5A)))

    let rendered = try VideoRenderer.makeComposition(doc, maxSize: VideoRenderer.exportMaxSize)
    #expect(rendered.videoComposition.renderSize == CGSize(width: 400, height: 280))
    #expect(rendered.structure.audioTracks == 0 && rendered.audioMix == nil)
    #expect(!rendered.structure.hasCamera)
    #expect(abs(rendered.composition.duration.seconds - 1) < 0.05)

    let movie = folder.appendingPathComponent("export.mp4")
    let failure = await exportMovie(doc, to: movie)
    #expect(failure == nil, "export en échec : \(failure?.localizedDescription ?? "")")
    let exported = try await frame(of: movie, at: 0.5)
    #expect(exported.width == 400 && exported.height == 280)
    // Le fond a la couleur choisie.
    #expect(close(pixel(exported, 12, 12), [0x1E, 0xA0, 0x5A, 255]), "fond : \(pixel(exported, 12, 12))")
    #expect(close(pixel(exported, 388, 268), [0x1E, 0xA0, 0x5A, 255]), "fond : \(pixel(exported, 388, 268))")
    // La vidéo est à sa place, avec les couleurs qu'elle avait.
    #expect(close(pixel(exported, 40 + 80, 40 + 100), pixel(first, 80, 100)),
            "gauche : \(pixel(exported, 120, 140)) au lieu de \(pixel(first, 80, 100))")
    #expect(close(pixel(exported, 40 + 240, 40 + 100), pixel(first, 240, 100)),
            "droite : \(pixel(exported, 280, 140)) au lieu de \(pixel(first, 240, 100))")
    // Et ces couleurs sont bien celles de l'image de départ (toute la chaîne, enregistrement compris).
    #expect(close(pixel(exported, 120, 140), [204, 77, 38, 255], tolerance: 14), "orangé : \(pixel(exported, 120, 140))")
    #expect(close(pixel(exported, 280, 140), [38, 89, 204, 255], tolerance: 14), "bleu : \(pixel(exported, 280, 140))")

    // Début et fin raccourcis : la vidéo exportée dure ce qu'on a gardé.
    doc.trimStart = 0.2
    doc.trimEnd = 0.7
    let short = folder.appendingPathComponent("court.mp4")
    #expect(await exportMovie(doc, to: short) == nil)
    let shortDuration = try await AVURLAsset(url: short).load(.duration).seconds
    #expect(abs(shortDuration - 0.5) < 0.08, "durée : \(shortDuration)")

    // Le GIF passe par le même moteur de rendu.
    let gif = folder.appendingPathComponent("export.gif")
    let gifFailure = await exportGIF(doc, to: gif)
    #expect(gifFailure == nil, "GIF en échec : \(gifFailure?.localizedDescription ?? "")")
    let gifSource = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
    #expect(CGImageSourceGetCount(gifSource) == 7) // 0,5 s à 15 images par seconde
    let gifFrame = try #require(CGImageSourceCreateImageAtIndex(gifSource, 3, nil))
    #expect(gifFrame.width == 400 && gifFrame.height == 280)
    #expect(close(pixel(gifFrame, 12, 12), [0x1E, 0xA0, 0x5A, 255], tolerance: 16), "fond du GIF : \(pixel(gifFrame, 12, 12))")
    #expect(close(pixel(gifFrame, 120, 140), pixel(first, 80, 100), tolerance: 16), "GIF : \(pixel(gifFrame, 120, 140))")
}

@MainActor
@Test func exportVideoRedresseUneVideoTournee() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (defaults, suite) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    // Vidéo filmée « couchée » et marquée comme devant être tournée d'un quart de tour (téléphone tenu debout).
    let picture = makeImage(width: 320, height: 200, fill: CGColor(srgbRed: 0.6, green: 0.6, blue: 0.6, alpha: 1),
                            patches: [(CGRect(x: 0, y: 0, width: 100, height: 80), CGColor(srgbRed: 0.85, green: 0.1, blue: 0.1, alpha: 1)),
                                      (CGRect(x: 220, y: 120, width: 100, height: 80), CGColor(srgbRed: 0.1, green: 0.2, blue: 0.85, alpha: 1))])
    let source = folder.appendingPathComponent("debout.mov")
    try await makeMovie(at: source, picture: picture, transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 200, ty: 0))
    let (video, first) = try await VideoSource.load(url: source)
    #expect(video.orientedSize == CGSize(width: 200, height: 320))
    #expect(first.width == 200 && first.height == 320)

    let doc = EditorDocument(image: first, pixelScale: 1, video: video, defaults: defaults)
    doc.trimEnd = video.duration
    plainStyle(doc, padding: 0, background: .solid(RGBA(hex: 0x000000)))

    let movie = folder.appendingPathComponent("export.mp4")
    let failure = await exportMovie(doc, to: movie)
    #expect(failure == nil, "export en échec : \(failure?.localizedDescription ?? "")")
    let exported = try await frame(of: movie, at: 0.5)
    #expect(exported.width == 200 && exported.height == 320)
    // L'image exportée est celle qu'un lecteur montre pour la vidéo d'origine : mêmes couleurs aux mêmes endroits.
    for point in [(20, 20), (180, 20), (20, 300), (180, 300), (100, 160), (170, 50), (30, 270)] {
        #expect(close(pixel(exported, point.0, point.1), pixel(first, point.0, point.1), tolerance: 14),
                "\(point) : \(pixel(exported, point.0, point.1)) au lieu de \(pixel(first, point.0, point.1))")
    }
    // Le pavé rouge, en haut à gauche de l'image couchée, se retrouve en haut à droite une fois redressée.
    #expect(pixel(exported, 170, 40)[0] > 150 && pixel(exported, 170, 40)[2] < 90, "\(pixel(exported, 170, 40))")
    #expect(pixel(exported, 30, 280)[2] > 150 && pixel(exported, 30, 280)[0] < 90, "\(pixel(exported, 30, 280))")
}

@MainActor
@Test func exportVideoPoseLaWebcamEnPastille() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (defaults, suite) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let gray = CGColor(srgbRed: 0.75, green: 0.75, blue: 0.75, alpha: 1)
    let green = CGColor(srgbRed: 0.1, green: 0.7, blue: 0.25, alpha: 1)
    let screenURL = folder.appendingPathComponent(RecordingFiles.video)
    let cameraURL = folder.appendingPathComponent(RecordingFiles.camera)
    try await makeMovie(at: screenURL, picture: makeImage(width: 320, height: 200, fill: gray))
    try await makeMovie(at: cameraURL, width: 160, height: 120, picture: makeImage(width: 160, height: 120, fill: green))
    let (video, first) = try await VideoSource.load(url: screenURL)
    let (camera, cameraFirst) = try await VideoSource.load(url: cameraURL)

    // La caméra a démarré une demi-seconde après l'écran.
    var edit = RecordingEdit()
    edit.camera = CameraSettings(visible: true, size: 0.3, corner: .bottomRight, shape: .rounded, mirrored: false)
    let doc = EditorDocument(video: video, firstFrame: first, info: recordingInfo(duration: video.duration, cameraOffset: 0.5),
                             track: .empty, folder: nil, edit: edit, camera: camera, defaults: defaults)
    plainStyle(doc, padding: 0, background: .solid(RGBA(hex: 0x000000)))
    let state = try #require(doc.recording)

    // Pastille de 60 pixels de côté (30 % du petit côté), à 7 pixels du coin en bas à droite.
    let box = CameraSettings.box(edit.camera, in: CGRect(x: 0, y: 0, width: 320, height: 200))
    #expect(abs(box.minX - 253) < 0.001 && abs(box.minY - 133) < 0.001)
    #expect(abs(box.width - 60) < 0.001 && abs(box.height - 60) < 0.001)
    #expect(try VideoRenderer.makeComposition(doc, maxSize: VideoRenderer.exportMaxSize).structure.hasCamera)

    let movie = folder.appendingPathComponent("export.mp4")
    let failure = await exportMovie(doc, to: movie)
    #expect(failure == nil, "export en échec : \(failure?.localizedDescription ?? "")")
    let screenColor = pixel(first, 100, 100)
    let cameraColor = pixel(cameraFirst, 80, 60)
    // Avant le démarrage de la caméra : pas de pastille.
    let early = try await frame(of: movie, at: 0.2)
    #expect(early.width == 320 && early.height == 200)
    #expect(close(pixel(early, 283, 163), screenColor), "avant la caméra : \(pixel(early, 283, 163))")
    // Ensuite elle est là, à sa place, et le reste de l'image est intact.
    let late = try await frame(of: movie, at: 0.8)
    #expect(close(pixel(late, 283, 163), cameraColor), "pastille : \(pixel(late, 283, 163)) au lieu de \(cameraColor)")
    #expect(close(pixel(late, 263, 143), cameraColor), "pastille : \(pixel(late, 263, 143))")
    #expect(close(pixel(late, 100, 100), screenColor), "écran : \(pixel(late, 100, 100))")
    #expect(close(pixel(late, 200, 163), screenColor), "à côté de la pastille : \(pixel(late, 200, 163))")

    // En haut à gauche et ronde : le centre est rempli, le coin du carré ne l'est plus.
    state.edit.camera.corner = .topLeft
    state.edit.camera.shape = .circle
    let moved = folder.appendingPathComponent("deplacee.mp4")
    #expect(await exportMovie(doc, to: moved) == nil)
    let movedFrame = try await frame(of: moved, at: 0.8)
    #expect(close(pixel(movedFrame, 37, 37), cameraColor), "pastille déplacée : \(pixel(movedFrame, 37, 37))")
    #expect(close(pixel(movedFrame, 283, 163), screenColor), "ancien emplacement : \(pixel(movedFrame, 283, 163))")
    #expect(!close(pixel(movedFrame, 9, 9), cameraColor), "coin de la pastille ronde : \(pixel(movedFrame, 9, 9))")

    // Pastille masquée : la piste de la caméra n'est même plus dans le montage.
    state.edit.camera.visible = false
    #expect(try !VideoRenderer.makeComposition(doc, maxSize: VideoRenderer.exportMaxSize).structure.hasCamera)
    let hidden = folder.appendingPathComponent("sans.mp4")
    #expect(await exportMovie(doc, to: hidden) == nil)
    let hiddenFrame = try await frame(of: hidden, at: 0.8)
    #expect(close(pixel(hiddenFrame, 37, 37), screenColor), "pastille masquée : \(pixel(hiddenFrame, 37, 37))")
}

@MainActor
@Test func exportVideoMixeLesBandesSon() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (defaults, suite) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    // Un enregistrement de deux secondes, avec le son du Mac et le micro, chacun dans son fichier.
    let source = folder.appendingPathComponent(RecordingFiles.video)
    try await makeMovie(at: source, frames: 60)
    let (video, first) = try await VideoSource.load(url: source)
    #expect(video.audioTracks.isEmpty)
    let systemURL = folder.appendingPathComponent(RecordingFiles.systemAudio)
    let microphoneURL = folder.appendingPathComponent(RecordingFiles.microphone)
    _ = try await makeSoundtrack(at: systemURL, frequency: 440, duration: 2, channels: 2)
    // Le micro a démarré une demi-seconde après la vidéo.
    _ = try await makeSoundtrack(at: microphoneURL, frequency: 660, duration: 1.5)
    let system = try #require(await Soundtrack.load(url: systemURL, kind: AudioTrackKind.system, offset: 0))
    let microphone = try #require(await Soundtrack.load(url: microphoneURL, kind: AudioTrackKind.microphone, offset: 0.5))
    #expect(abs(system.timeRange.duration.seconds - 2) < 0.1, "son du Mac : \(system.timeRange.duration.seconds) s")
    #expect(abs(microphone.timeRange.duration.seconds - 1.5) < 0.1, "micro : \(microphone.timeRange.duration.seconds) s")

    let info = recordingInfo(duration: video.duration, audio: [
        RecordingAudioFile(kind: AudioTrackKind.system, file: RecordingFiles.systemAudio, offset: 0),
        RecordingAudioFile(kind: AudioTrackKind.microphone, file: RecordingFiles.microphone, offset: 0.5)
    ])
    let doc = EditorDocument(video: video, firstFrame: first, info: info, track: .empty, folder: nil,
                             edit: RecordingEdit(), soundtracks: [system, microphone], defaults: defaults)
    plainStyle(doc, padding: 0, background: .solid(RGBA(hex: 0x000000)))
    let state = try #require(doc.recording)
    #expect(doc.hasSoundtrack(AudioTrackKind.system) && doc.hasSoundtrack(AudioTrackKind.microphone))

    var rendered = try VideoRenderer.makeComposition(doc, maxSize: VideoRenderer.exportMaxSize)
    #expect(rendered.structure.audioTracks == 2)
    #expect(rendered.audioMix?.inputParameters.count == 2)
    // Le micro est posé une demi-seconde après le début, comme à l'enregistrement.
    let microphoneTrack = try #require(rendered.composition.tracks(withMediaType: .audio).last)
    let microphoneStart = microphoneTrack.segments.first { !$0.isEmpty }?.timeMapping.target.start.seconds
    #expect(abs((microphoneStart ?? -1) - 0.5) < 0.06, "début du micro : \(String(describing: microphoneStart))")

    // Micro coupé : seule la bande du Mac reste, à plein volume.
    state.edit.audio.microphoneVolume = 0
    rendered = try VideoRenderer.makeComposition(doc, maxSize: VideoRenderer.exportMaxSize)
    #expect(rendered.structure.audioTracks == 1)
    let full = folder.appendingPathComponent("plein.mp4")
    #expect(await exportMovie(doc, to: full) == nil)
    let fullLevel = try await soundLevel(of: full)
    #expect(fullLevel.tracks == 1)
    #expect(abs(fullLevel.duration - 2) < 0.15, "durée du son : \(fullLevel.duration)")
    #expect(fullLevel.peak > 0.3 && fullLevel.peak < 0.5, "niveau : \(fullLevel.peak)")

    // Volume au quart : le son exporté est quatre fois moins fort.
    state.edit.audio.systemVolume = 0.25
    let quiet = folder.appendingPathComponent("doux.mp4")
    #expect(await exportMovie(doc, to: quiet) == nil)
    let quietLevel = try await soundLevel(of: quiet)
    #expect(quietLevel.peak > 0.06 && quietLevel.peak < 0.14, "niveau : \(quietLevel.peak)")

    // Passage accéléré deux fois : le son suit, la vidéo dure moitié moins.
    state.edit.audio.systemVolume = 1
    let clip = try #require(state.edit.clips.first)
    state.setClipSpeed(clip.id, speed: 2)
    let fast = folder.appendingPathComponent("rapide.mp4")
    #expect(await exportMovie(doc, to: fast) == nil)
    let fastLevel = try await soundLevel(of: fast)
    #expect(abs(fastLevel.duration - 1) < 0.15, "durée du son accéléré : \(fastLevel.duration)")
    #expect(fastLevel.peak > 0.2, "niveau du son accéléré : \(fastLevel.peak)")
    let fastDuration = try await AVURLAsset(url: fast).load(.duration).seconds
    #expect(abs(fastDuration - 1) < 0.15, "durée accélérée : \(fastDuration)")

    // Son coupé : plus aucune piste son.
    doc.muted = true
    rendered = try VideoRenderer.makeComposition(doc, maxSize: VideoRenderer.exportMaxSize)
    #expect(rendered.structure.audioTracks == 0 && rendered.audioMix == nil)
    let silent = folder.appendingPathComponent("muet.mp4")
    #expect(await exportMovie(doc, to: silent) == nil)
    #expect(try await soundLevel(of: silent).tracks == 0)
}

@MainActor
@Test func exportVideoGardeLeSonDUneVideoImportee() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (defaults, suite) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let source = folder.appendingPathComponent("importee.mov")
    try await makeMovie(at: source, frames: 45, tones: [440])
    let (video, first) = try await VideoSource.load(url: source)
    let doc = EditorDocument(image: first, pixelScale: 1, video: video, defaults: defaults)
    doc.trimEnd = video.duration
    plainStyle(doc, padding: 0, background: .solid(RGBA(hex: 0x000000)))
    #expect(doc.soundtracks.count == 1 && doc.soundtracks.first?.kind == AudioTrackKind.video)

    let movie = folder.appendingPathComponent("export.mp4")
    #expect(await exportMovie(doc, to: movie) == nil)
    let level = try await soundLevel(of: movie)
    #expect(level.tracks == 1)
    #expect(abs(level.duration - 1.5) < 0.15, "durée du son : \(level.duration)")
    #expect(level.peak > 0.3 && level.peak < 0.5, "niveau : \(level.peak)")

    doc.muted = true
    let silent = folder.appendingPathComponent("muet.mp4")
    #expect(await exportMovie(doc, to: silent) == nil)
    #expect(try await soundLevel(of: silent).tracks == 0)
}

@Test func reglagesDeMontageAnciensRelus() throws {
    // Un montage d'aujourd'hui se relit à l'identique.
    var edit = RecordingEdit()
    edit.clips = [Clip(start: 0, end: 3)]
    edit.audio.microphoneVolume = 0.4
    edit.camera.corner = .topRight
    edit.camera.shape = .rounded
    edit.camera.size = 0.3
    let reread = try JSONDecoder().decode(RecordingEdit.self, from: JSONEncoder().encode(edit))
    #expect(reread == edit)
    // Un montage enregistré avant l'arrivée du son et de la webcam n'a pas ces réglages dans son fichier :
    // ils prennent leur valeur d'origine, et le reste est relu normalement.
    var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(edit)) as? [String: Any])
    object["audio"] = nil
    object["camera"] = nil
    let stripped = try JSONDecoder().decode(RecordingEdit.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(stripped.audio == AudioSettings() && stripped.camera == CameraSettings())
    #expect(stripped.clips == edit.clips && stripped.zoom == edit.zoom)
}
