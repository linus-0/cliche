import Foundation
import Testing
@testable import Cliche

private func temporaryBase() throws -> URL {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("cliche-store-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return base
}

private func writeRecording(in folder: URL, track: CursorTrack?) throws {
    let info = RecordingInfo(pixelWidth: 2880, pixelHeight: 1800, pointWidth: 1440, pointHeight: 900,
                             duration: 12.5, fps: 30, kind: "display", createdAt: Date(timeIntervalSince1970: 1_800_000_000))
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(info).write(to: folder.appendingPathComponent(RecordingFiles.info))
    try Data("vidéo".utf8).write(to: folder.appendingPathComponent(RecordingFiles.video))
    if let track {
        try encoder.encode(track).write(to: folder.appendingPathComponent(RecordingFiles.cursor))
    }
}

@Test func dossiersDEnregistrementDistincts() throws {
    let base = try temporaryBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let first = try RecordingStore.newFolder(in: base, now: now)
    let second = try RecordingStore.newFolder(in: base, now: now)
    #expect(first != second)
    #expect(first.lastPathComponent.hasPrefix("Enregistrement "))
    #expect(FileManager.default.fileExists(atPath: second.path))
}

@Test func enregistrementReluAvecSonMontage() throws {
    let base = try temporaryBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let folder = try RecordingStore.newFolder(in: base)
    #expect(!RecordingStore.isRecordingFolder(folder))

    let track = CursorTrack(samples: [CursorSample(t: 0, x: 0.1, y: 0.2)],
                            clicks: [CursorClick(t: 1, x: 0.5, y: 0.5)],
                            shapes: [CursorShape(id: 1, png: Data([1, 2, 3]), width: 17, height: 23, hotspotX: 4, hotspotY: 4)],
                            shapeChanges: [CursorShapeChange(t: 0, shape: 1)])
    try writeRecording(in: folder, track: track)
    #expect(RecordingStore.isRecordingFolder(folder))
    #expect(RecordingStore.recordingFolder(containing: folder.appendingPathComponent(RecordingFiles.video)) == folder)
    #expect(RecordingStore.recordingFolder(containing: base) == nil)

    var contents = try RecordingStore.load(folder: folder)
    #expect(contents.info.scale == 2)
    #expect(contents.track == track)
    #expect(contents.edit == nil)

    var edit = RecordingEdit()
    edit.zoom.scale = 3
    edit.cursor.size = 2.5
    edit.clips = [Clip(start: 0, end: 4), Clip(start: 6, end: 12.5, speed: 2)]
    edit.segments = [ZoomSegment(start: 1, end: 3, scale: 3)]
    RecordingStore.save(edit, in: folder)
    contents = try RecordingStore.load(folder: folder)
    #expect(contents.edit == edit)
}

@Test func enregistrementSansSuiviDeLaSouris() throws {
    let base = try temporaryBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let folder = try RecordingStore.newFolder(in: base)
    try writeRecording(in: folder, track: nil)
    #expect(try RecordingStore.load(folder: folder).track == .empty)
}

@Test func enregistrementsRecentsSeulement() throws {
    let base = try temporaryBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let recording = try RecordingStore.newFolder(in: base, now: Date(timeIntervalSince1970: 1_800_000_000))
    try writeRecording(in: recording, track: nil)
    _ = try RecordingStore.newFolder(in: base, now: Date(timeIntervalSince1970: 1_800_000_100)) // dossier vide
    // (Comparaison par nom : le dossier temporaire a deux chemins équivalents, /var et /private/var.)
    #expect(RecordingStore.recent(in: base).map(\.lastPathComponent) == [recording.lastPathComponent])
    #expect(RecordingStore.recent(in: base.appendingPathComponent("absent")).isEmpty)
}
