import AVFoundation
import Foundation
import Testing
@testable import Cliche

// Écriture d'un enregistrement : pauses, son et webcam dans leurs fichiers, reprise après une pause.
// L'écran, le micro et la caméra sont remplacés par des images et des sons fabriqués sur place.

@Test func pausesRetireesDuTemps() {
    var timeline = PauseTimeline()
    #expect(timeline.shift(at: 10) == 0)
    #expect(timeline.recordingTime(10) == 10)

    let paused = timeline.pause(at: 12)
    let pausedAgain = timeline.pause(at: 13) // déjà en pause
    #expect(paused && !pausedAgain)
    #expect(timeline.isPaused)
    #expect(timeline.shift(at: 11) == 0)
    #expect(timeline.shift(at: 12.5) == nil)
    #expect(timeline.recordingTime(14) == 12) // ramené au début de la pause
    let resumed = timeline.resume(at: 15)
    let resumedAgain = timeline.resume(at: 16) // on enregistre déjà
    #expect(resumed && !resumedAgain)
    #expect(!timeline.isPaused)
    #expect(timeline.pauses == [RecordingPause(start: 12, end: 15)])

    // Après la pause, le temps enregistré a trois secondes de retard sur l'horloge.
    #expect(timeline.shift(at: 15) == 3)
    #expect(timeline.shift(at: 14.99) == nil)
    #expect(timeline.recordingTime(20) == 17)
    #expect(timeline.recordingTime(13) == 12)
    #expect(timeline.clamped(13) == 12)

    timeline.pause(at: 21)
    timeline.resume(at: 22)
    #expect(timeline.shift(at: 30) == 4)
    #expect(timeline.pausedDuration(before: 21.5) == 3.5)

    // Arrêt pendant une pause : l'enregistrement s'arrête là où la pause a commencé.
    timeline.pause(at: 40)
    let stopped = timeline.stop(at: 45)
    #expect(stopped == 40)
    #expect(timeline.isStopped)
    #expect(timeline.shift(at: 39) == 4)
    #expect(timeline.shift(at: 41) == nil)
    #expect(timeline.recordingTime(50) == 36)
    let pausedAfterStop = timeline.pause(at: 60)
    let resumedAfterStop = timeline.resume(at: 61)
    #expect(!pausedAfterStop && !resumedAfterStop)
    let stoppedAgain = timeline.stop(at: 99) // sans effet la deuxième fois
    #expect(stoppedAgain == 40)

    // Arrêt hors pause : à l'instant demandé.
    var plain = PauseTimeline()
    let plainStop = plain.stop(at: 8)
    #expect(plainStop == 8)
    #expect(plain.shift(at: 7.9) == 0 && plain.shift(at: 8) == nil)

    // Relu depuis le journal d'un enregistrement interrompu pendant une pause.
    let recovered = PauseTimeline(pauses: [RecordingPause(start: 5, end: 6), RecordingPause(start: 2, end: 3)], open: 9)
    #expect(recovered.pauses.map(\.start) == [2, 5])
    #expect(recovered.recordingTime(8) == 6 && recovered.recordingTime(12) == 7)
    #expect(recovered.shift(at: 10) == nil)
}

@Test func horlogePartageeEntreLesPistes() {
    let clock = RecordingClock()
    #expect(!clock.isPaused)
    #expect(clock.pause(at: 100))
    #expect(clock.isPaused && clock.shift(at: 101) == nil)
    #expect(clock.resume(at: 103))
    #expect(clock.shift(at: 104) == 3)
    #expect(clock.recordingTime(104) == 101)
    #expect(clock.stop(at: 110) == 110)
    #expect(clock.shift(at: 111) == nil)
    #expect(clock.snapshot.pauses == [RecordingPause(start: 100, end: 103)])
}

@Test func pisteDeLaSourisSansLesPauses() {
    // Première image à 1000 s ; pause de 1002 à 1005 ; arrêt à 1008 : cinq secondes de vidéo.
    var raw = CursorTracker.RawTrack()
    for step in 0...80 {
        let t = 1000 + Double(step) * 0.1
        raw.samples.append(CursorSample(t: t, x: Double(step) / 80, y: 0.5))
    }
    raw.clicks = [CursorClick(t: 1001, x: 0.1, y: 0.5), CursorClick(t: 1003, x: 0.4, y: 0.5), CursorClick(t: 1006, x: 0.7, y: 0.5)]
    let png = Data([1, 2, 3])
    raw.shapes = [CursorShape(id: 0, png: png, width: 16, height: 16, hotspotX: 0, hotspotY: 0),
                  CursorShape(id: 1, png: png, width: 20, height: 20, hotspotX: 1, hotspotY: 1),
                  CursorShape(id: 2, png: png, width: 24, height: 24, hotspotX: 2, hotspotY: 2)]
    // La forme change deux fois pendant la pause : seule la dernière vaut à la reprise.
    raw.shapeChanges = [CursorShapeChange(t: 999, shape: 0), CursorShapeChange(t: 1003, shape: 1), CursorShapeChange(t: 1004, shape: 2)]

    var pauses = PauseTimeline()
    pauses.pause(at: 1002)
    pauses.resume(at: 1005)
    let track = CursorTracker.track(from: raw, start: 1000, duration: 5, pauses: pauses)

    #expect(track.samples.first?.t == 0)
    #expect((track.samples.last?.t ?? 0) <= 5 && (track.samples.last?.t ?? 0) > 4.8)
    #expect(zip(track.samples, track.samples.dropFirst()).allSatisfy { $0.t < $1.t })
    // Juste avant la pause, la souris est à x ≈ 0,24 ; juste après, à x ≈ 0,63 (elle a bougé pendant la pause).
    let before = track.rawPosition(at: 1.9)?.x ?? -1
    let after = track.rawPosition(at: 2.05)?.x ?? -1
    #expect(abs(before - 0.2375) < 0.01, "avant la pause : \(before)")
    #expect(abs(after - 0.63125) < 0.01, "après la pause : \(after)")
    // Le clic fait pendant la pause a disparu ; celui d'après est avancé de trois secondes.
    #expect(track.clicks.count == 2)
    #expect(abs(track.clicks[0].t - 1) < 0.001 && abs(track.clicks[1].t - 3) < 0.001)
    // Formes : la flèche du début, puis la dernière forme prise pendant la pause, à l'instant de la reprise.
    #expect(track.shapeChanges.map(\.t) == [0, 2])
    #expect(track.shapes.map(\.width) == [16, 24])

    // Sans pause, le résultat est celui d'avant.
    #expect(CursorTracker.track(from: raw, start: 1000, duration: 5, pauses: PauseTimeline())
            == CursorTracker.track(from: raw, start: 1000, duration: 5))
}

/// Durée et niveau de la piste son d'un fichier.
private func soundtrackLevel(_ url: URL) async throws -> (duration: Double, peak: Float, channels: Int) {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    let duration = try await track.load(.timeRange).duration.seconds
    let description = try #require(try await track.load(.formatDescriptions).first?.audioStreamBasicDescription)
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
        var values = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size)
        guard !values.isEmpty else { continue }
        let status = values.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
        }
        if status == noErr { peak = max(peak, values.map { abs($0) }.max() ?? 0) }
    }
    return (duration, peak, Int(description.mChannelsPerFrame))
}

@Test func bandeSonEcriteDansSonFichier() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    // Micro mono à 48 kHz, puis son du Mac en stéréo, puis un micro à 44,1 kHz.
    let mono = try await makeSoundtrack(at: folder.appendingPathComponent(RecordingFiles.microphone), frequency: 440, duration: 2)
    #expect(mono.firstHostTime == 100 && mono.firstRecordingTime == 100 && mono.samples > 60)
    let monoLevel = try await soundtrackLevel(mono.url)
    #expect(abs(monoLevel.duration - 2) < 0.1, "durée : \(monoLevel.duration)")
    #expect(monoLevel.peak > 0.3 && monoLevel.peak < 0.5, "niveau : \(monoLevel.peak)")
    #expect(monoLevel.channels == 1)

    let stereo = try await makeSoundtrack(at: folder.appendingPathComponent(RecordingFiles.systemAudio), frequency: 330,
                                          duration: 1.5, channels: 2)
    let stereoLevel = try await soundtrackLevel(stereo.url)
    #expect(abs(stereoLevel.duration - 1.5) < 0.1, "durée : \(stereoLevel.duration)")
    #expect(stereoLevel.channels == 2 && stereoLevel.peak > 0.3)

    let other = try await makeSoundtrack(at: folder.appendingPathComponent("micro-44.mov"), frequency: 440, duration: 1,
                                         sampleRate: 44_100)
    let otherLevel = try await soundtrackLevel(other.url)
    #expect(abs(otherLevel.duration - 1) < 0.1, "durée : \(otherLevel.duration)")

    // Réglages d'encodage : mono et stéréo acceptés, le reste refusé (la piste manquera, sans rien casser).
    func settings(rate: Double, channels: UInt32, format: AudioFormatID = kAudioFormatLinearPCM) -> [String: Any]? {
        SideTrackWriter.audioSettings(for: AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: format, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 1,
            mBytesPerFrame: 0, mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0))
    }
    #expect(settings(rate: 48_000, channels: 2)?[AVEncoderBitRateKey] as? Int == 128_000)
    #expect(settings(rate: 44_100, channels: 1)?[AVSampleRateKey] as? Int == 44_100)
    #expect(settings(rate: 24_000, channels: 1)?[AVSampleRateKey] as? Int == 48_000) // casque Bluetooth
    #expect(settings(rate: 48_000, channels: 8) == nil)
    #expect(settings(rate: 48_000, channels: 2, format: kAudioFormatMPEG4AAC) == nil)
}

@Test func bandeSonSansCeQuiSePassePendantUnePause() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    // Trois secondes de son, dont une seconde de pause au milieu : il en reste deux dans le fichier.
    let clock = RecordingClock()
    let started = LockedBox<Double?>(nil)
    let writer = SideTrackWriter(url: folder.appendingPathComponent(RecordingFiles.microphone), clock: clock) { started.set($0) }
    let rate = 48_000.0
    var position = Int(200 * rate)
    let end = Int(203 * rate)
    var paused = false
    var resumed = false
    while position < end {
        let time = Double(position) / rate
        if !paused, time >= 201 {
            clock.pause(at: 201)
            paused = true
        }
        if !resumed, time >= 202 {
            clock.resume(at: 202)
            resumed = true
        }
        let tone = try makeTone(frequency: 440, start: position, count: 960, sampleRate: rate)
        writer.appendAudio(tone, hostTime: tone.presentationTimeStamp)
        position += 960
        try await Task.sleep(nanoseconds: 500_000)
    }
    #expect(writer.writtenSamples > 85 && writer.writtenSamples <= 101) // 50 morceaux par seconde, deux secondes gardées
    clock.stop(at: 203)
    // Après l'arrêt, plus rien n'est accepté.
    let late = try makeTone(frequency: 440, start: Int(203.5 * rate), count: 960, sampleRate: rate)
    let before = writer.writtenSamples
    writer.appendAudio(late, hostTime: late.presentationTimeStamp)
    #expect(writer.writtenSamples == before)

    let summary = try #require(await writer.finish(atHostTime: 203))
    #expect(started.value == 200)
    #expect(summary.firstHostTime == 200)
    let level = try await soundtrackLevel(summary.url)
    #expect(abs(level.duration - 2) < 0.1, "durée : \(level.duration)")
    #expect(level.peak > 0.3)
    // Terminer deux fois ne casse rien (et ne supprime pas le fichier).
    #expect(await writer.finish(atHostTime: 203) == nil)
    #expect(FileManager.default.fileExists(atPath: summary.url.path))

    // Une piste qui n'a rien reçu ne laisse pas de fichier.
    let empty = SideTrackWriter(url: folder.appendingPathComponent(RecordingFiles.systemAudio), clock: RecordingClock())
    #expect(await empty.finish(atHostTime: 10) == nil)
    #expect(!FileManager.default.fileExists(atPath: empty.url.path))
}

@Test func imagesDeLaWebcamEcritesDansLeurFichier() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    // Deux secondes à 30 images par seconde, avec une pause d'une demi-seconde : 1,5 s dans le fichier.
    let clock = RecordingClock()
    let writer = SideTrackWriter(url: folder.appendingPathComponent(RecordingFiles.camera), clock: clock)
    for index in 0..<60 {
        let time = 300 + Double(index) / 30
        if index == 30 { clock.pause(at: time) }
        if index == 45 { clock.resume(at: time) }
        let buffer = try makePixelBuffer(width: 640, height: 360, gray: index < 30 ? 70 : 190)
        writer.appendVideo(buffer, hostTime: CMTime(seconds: time, preferredTimescale: 600))
        try await Task.sleep(nanoseconds: 12_000_000)
    }
    let summary = try #require(await writer.finish(atHostTime: 302))
    #expect(summary.firstHostTime == 300)
    // 45 images hors de la pause ; l'encodeur, s'il est occupé, en saute quelques-unes (elles arrivent ici
    // bien plus vite que d'une vraie caméra).
    #expect(summary.samples >= 15 && summary.samples <= 45, "images écrites : \(summary.samples)")

    let (video, _) = try await VideoSource.load(url: summary.url)
    #expect(video.naturalSize == CGSize(width: 640, height: 360))
    #expect(abs(video.duration - 1.5) < 0.1, "durée : \(video.duration)")
    let early = try #require(await video.frame(at: 0.5))
    let late = try #require(await video.frame(at: 1.3))
    #expect(pixel(early, 320, 180)[0] < 110, "avant la pause : \(pixel(early, 320, 180))")
    #expect(pixel(late, 320, 180)[0] > 150, "après la pause : \(pixel(late, 320, 180))")

    // Taille d'image refusée (impaire) : pas d'exception, la piste manque simplement.
    #expect(SideTrackWriter.videoSettings(width: 641, height: 360) == nil)
    #expect(SideTrackWriter.videoSettings(width: 1280, height: 720) != nil)
    let odd = SideTrackWriter(url: folder.appendingPathComponent("impaire.mov"), clock: RecordingClock())
    let small = try makePixelBuffer(width: 101, height: 75)
    odd.appendVideo(small, hostTime: CMTime(seconds: 1, preferredTimescale: 600))
    #expect(await odd.finish(atHostTime: 2) == nil)
    #expect(!FileManager.default.fileExists(atPath: odd.url.path))
}

/// Termine l'écriture de la vidéo de l'écran et attend le résultat.
private func finish(_ writer: RecordingFrameWriter, at end: CMTime) async throws -> RecordingFrameWriter.Summary {
    try await withCheckedThrowingContinuation { continuation in
        writer.finish(at: end) { continuation.resume(with: $0) }
    }
}

/// Envoie des images grises à la cadence de 30 par seconde, de `from` à `to` secondes (temps du fichier).
private func feed(_ writer: RecordingFrameWriter, gray: UInt8, from: Double, to: Double, held: Bool = false) async throws {
    var index = Int((from * 30).rounded())
    while Double(index) / 30 < to - 0.0001 {
        let buffer = try makePixelBuffer(width: 320, height: 200, gray: gray)
        if held {
            writer.hold(buffer)
        } else {
            writer.append(buffer, at: CMTime(value: CMTimeValue(index), timescale: 30))
        }
        try await Task.sleep(nanoseconds: 4_000_000)
        writer.retryPending()
        index += 1
    }
}

@Test func repriseApresUnePauseMontreLEcranTelQuIlEst() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    // Une seconde d'écran sombre ; pendant la pause l'écran devient clair, puis ne bouge plus.
    let writer = RecordingFrameWriter(url: folder.appendingPathComponent(RecordingFiles.video), fps: 30)
    try await feed(writer, gray: 60, from: 0, to: 1)
    try await feed(writer, gray: 200, from: 1, to: 1.5, held: true)
    // Reprise : dans le fichier, on est toujours à une seconde. L'écran clair doit y apparaître tout de suite.
    writer.resume(at: CMTime(value: 30, timescale: 30))
    try await Task.sleep(nanoseconds: 30_000_000)
    writer.retryPending()
    let summary = try await finish(writer, at: CMTime(value: 60, timescale: 30))
    #expect(abs(summary.duration - 2) < 0.05, "durée : \(summary.duration)")

    let (video, _) = try await VideoSource.load(url: writer.url)
    #expect(abs(video.duration - 2) < 0.1, "durée : \(video.duration)")
    let before = try #require(await video.frame(at: 0.5))
    let after = try #require(await video.frame(at: 1.5))
    #expect(pixel(before, 160, 100)[0] < 100, "avant la pause : \(pixel(before, 160, 100))")
    #expect(pixel(after, 160, 100)[0] > 160, "après la reprise : \(pixel(after, 160, 100))")
}

@Test func arretPendantUnePauseNeMontreRienDeLaPause() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    // Un écran sombre, qui ne bouge plus après 0,6 s ; à une seconde, la pause, pendant laquelle l'écran
    // devient clair ; puis l'arrêt, toujours en pause.
    let writer = RecordingFrameWriter(url: folder.appendingPathComponent(RecordingFiles.video), fps: 30)
    try await feed(writer, gray: 60, from: 0, to: 0.6)
    try await feed(writer, gray: 200, from: 0.6, to: 1.2, held: true)
    // La vidéo dure une seconde (l'instant où la pause a commencé) et se termine sur l'écran sombre.
    let summary = try await finish(writer, at: CMTime(value: 30, timescale: 30))
    #expect(abs(summary.duration - 1) < 0.05, "durée : \(summary.duration)")

    let (video, _) = try await VideoSource.load(url: writer.url)
    let last = try #require(await video.frame(at: 0.95))
    #expect(pixel(last, 160, 100)[0] < 100, "dernière image : \(pixel(last, 160, 100))")
}

/// Valeur partagée entre fils, pour les tests.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value { lock.withLock { stored } }

    func set(_ value: Value) {
        lock.withLock { stored = value }
    }
}
