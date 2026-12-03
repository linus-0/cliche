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

// MARK: - Enregistrements ratés ou interrompus

@Test func dossierSansVideoRetire() throws {
    let base = try temporaryBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let manager = FileManager.default

    // Dossier vide, ou avec les seuls restes d'un enregistrement raté : retiré.
    let vide = try RecordingStore.newFolder(in: base, now: Date(timeIntervalSince1970: 1_800_000_000))
    let restes = try RecordingStore.newFolder(in: base, now: Date(timeIntervalSince1970: 1_800_000_100))
    try Data("{}".utf8).write(to: restes.appendingPathComponent(RecordingFiles.pending))
    try Data().write(to: restes.appendingPathComponent(RecordingFiles.journal))
    // Un vrai enregistrement, et un dossier où l'utilisateur a rangé autre chose : gardés.
    let complet = try RecordingStore.newFolder(in: base, now: Date(timeIntervalSince1970: 1_800_000_200))
    try writeRecording(in: complet, track: nil)
    let perso = try RecordingStore.newFolder(in: base, now: Date(timeIntervalSince1970: 1_800_000_300))
    try Data("notes".utf8).write(to: perso.appendingPathComponent("notes.txt"))
    let ailleurs = base.appendingPathComponent("Mes exports", isDirectory: true)
    try manager.createDirectory(at: ailleurs, withIntermediateDirectories: true)

    RecordingStore.removeEmptyFolders(in: base)
    #expect(!manager.fileExists(atPath: vide.path))
    #expect(!manager.fileExists(atPath: restes.path))
    #expect(manager.fileExists(atPath: complet.path))
    #expect(manager.fileExists(atPath: perso.path))
    #expect(manager.fileExists(atPath: ailleurs.path))
}

@Test func journalDeLaSourisRelu() throws {
    let base = try temporaryBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let url = base.appendingPathComponent(RecordingFiles.journal)
    let journal = try #require(CursorJournal(url: url))
    let shape = CursorShape(id: 0, png: Data([1, 2, 3]), width: 17, height: 23, hotspotX: 4, hotspotY: 4)
    journal.add(.shape(shape))
    journal.add(.shapeChange(CursorShapeChange(t: 100, shape: 0)))
    journal.add(.firstFrame(100.5))
    journal.add(.sample(CursorSample(t: 100, x: 0.1, y: 0.2)))
    journal.add(.click(CursorClick(t: 101, x: 0.3, y: 0.4, button: 1)))
    journal.add(.pause(102))
    journal.add(.resume(104))
    journal.add(.sample(CursorSample(t: 105, x: 0.5, y: 0.6)))
    journal.add(.pause(106))
    journal.flush()
    // Une dernière ligne coupée en plein milieu, comme après une coupure de courant.
    let handle = try FileHandle(forWritingTo: url)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("{\"sample\":{\"_0\":{\"t\":10".utf8))
    try handle.close()

    let contents = try #require(CursorJournal.read(url: url))
    #expect(contents.shapes == [shape])
    #expect(contents.shapeChanges == [CursorShapeChange(t: 100, shape: 0)])
    #expect(contents.firstFrame == 100.5)
    #expect(contents.samples.map(\.t) == [100, 105])
    #expect(contents.clicks == [CursorClick(t: 101, x: 0.3, y: 0.4, button: 1)])
    #expect(contents.pauses == [RecordingPause(start: 102, end: 104)])
    #expect(contents.openPause == 106)
}

@Test func enregistrementInterrompuRecupere() async throws {
    let base = try temporaryBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let folder = try RecordingStore.newFolder(in: base)
    // Ce qu'un plantage laisse sur le disque : la vidéo, le témoin « en cours » et le journal de la souris.
    try await makeMovie(at: folder.appendingPathComponent(RecordingFiles.video), width: 320, height: 200, frames: 45, fps: 30)
    let created = Date(timeIntervalSince1970: 1_800_000_000)
    RecordingStore.savePending(PendingRecording(pointWidth: 160, pointHeight: 100, fps: 30, kind: "area", createdAt: created),
                               in: folder)
    let journal = try #require(CursorJournal(url: folder.appendingPathComponent(RecordingFiles.journal)))
    journal.add(.firstFrame(1000))
    for step in 0...20 {
        journal.add(.sample(CursorSample(t: 999.5 + Double(step) * 0.1, x: Double(step) / 20, y: 0.5)))
    }
    journal.add(.click(CursorClick(t: 1000.8, x: 0.65, y: 0.5)))
    journal.add(.click(CursorClick(t: 1009, x: 0.9, y: 0.5))) // après la fin de la vidéo : écarté
    journal.flush()

    #expect(RecordingStore.interruptedFolders(in: base).map(\.lastPathComponent) == [folder.lastPathComponent])
    #expect(!RecordingStore.isRecordingFolder(folder))
    let recovered = await RecordingRecovery.recoverInterrupted(in: base)
    #expect(recovered.map(\.lastPathComponent) == [folder.lastPathComponent])

    let contents = try RecordingStore.load(folder: folder)
    #expect(contents.info.pixelWidth == 320 && contents.info.pixelHeight == 200)
    #expect(contents.info.scale == 2)
    #expect(contents.info.kind == "area")
    #expect(contents.info.createdAt == created)
    #expect(abs(contents.info.duration - 1.5) < 0.1)
    // La piste est recalée sur la première image : la mesure prise à 1000,0 s devient t = 0.
    #expect(contents.track.samples.first?.t == 0)
    #expect(abs((contents.track.samples.first?.x ?? 0) - 0.25) < 0.001)
    #expect(contents.track.clicks.count == 1)
    #expect(abs((contents.track.clicks.first?.t ?? 0) - 0.8) < 0.001)
    // Plus de fichiers de travail : l'enregistrement n'est plus vu comme interrompu.
    #expect(RecordingStore.interruptedFolders(in: base).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(RecordingFiles.journal).path))
}

@Test func enregistrementInterrompuAvecSonEtPause() async throws {
    let base = try temporaryBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let folder = try RecordingStore.newFolder(in: base)
    // Ce qu'un plantage laisse : la vidéo, le son du micro dans son fichier, une vidéo de webcam illisible
    // (interrompue avant son premier fragment), le témoin « en cours » et le journal.
    try await makeMovie(at: folder.appendingPathComponent(RecordingFiles.video), frames: 60)
    _ = try await makeSoundtrack(at: folder.appendingPathComponent(RecordingFiles.microphone), frequency: 440,
                                 start: 1000.25, duration: 1.5)
    let camera = folder.appendingPathComponent(RecordingFiles.camera)
    try Data("pas une vidéo".utf8).write(to: camera)
    let created = Date(timeIntervalSince1970: 1_800_000_000)
    RecordingStore.savePending(PendingRecording(pointWidth: 160, pointHeight: 100, fps: 30, kind: "display", createdAt: created),
                               in: folder)
    let journal = try #require(CursorJournal(url: folder.appendingPathComponent(RecordingFiles.journal)))
    journal.add(.firstFrame(1000))
    journal.add(.mediaStart(CursorJournal.MediaStart(file: RecordingFiles.microphone, time: 1000.25)))
    journal.add(.sample(CursorSample(t: 1000, x: 0.1, y: 0.5)))
    journal.add(.sample(CursorSample(t: 1001, x: 0.2, y: 0.5)))
    journal.add(.pause(1001.2))
    journal.add(.sample(CursorSample(t: 1002, x: 0.9, y: 0.9))) // pendant la pause : ne doit pas rester
    journal.add(.resume(1003.2))
    journal.add(.sample(CursorSample(t: 1003.7, x: 0.4, y: 0.5)))
    journal.flush()

    let read = try #require(CursorJournal.read(url: folder.appendingPathComponent(RecordingFiles.journal)))
    #expect(read.mediaStarts == [RecordingFiles.microphone: 1000.25])
    #expect(read.timeline.pauses == [RecordingPause(start: 1001.2, end: 1003.2)])

    let recovered = await RecordingRecovery.recoverInterrupted(in: base)
    #expect(recovered.map(\.lastPathComponent) == [folder.lastPathComponent])
    let contents = try RecordingStore.load(folder: folder)
    // Le micro est retrouvé, avec son quart de seconde de retard sur la vidéo.
    #expect(contents.info.audio == [RecordingAudioFile(kind: AudioTrackKind.microphone, file: RecordingFiles.microphone, offset: 0.25)])
    #expect(contents.audio.map(\.file) == [RecordingFiles.microphone])
    // La vidéo de la webcam, illisible, n'est pas reprise (et ne traîne plus dans le dossier).
    #expect(contents.info.cameraOffset == nil && contents.cameraURL == nil)
    #expect(!FileManager.default.fileExists(atPath: camera.path))
    // La souris : ce qu'elle a fait pendant la pause a disparu, la suite est avancée de deux secondes.
    // À la coupe (1,2 s), deux repères : où elle était au début de la pause, puis où elle est à la reprise,
    // pour que le curseur saute au lieu de glisser.
    let times = contents.track.samples.map(\.t)
    #expect(times.count == 5)
    #expect(zip(times, [0, 1, 1.196, 1.199, 1.7]).allSatisfy { abs($0 - $1) < 0.001 }, "instants : \(times)")
    if contents.track.samples.count == 5 {
        // Début de la pause : entre 0,2 (à 1 s) et 0,9 (une seconde plus tard), aux deux dixièmes du chemin.
        #expect(abs(contents.track.samples[2].x - 0.34) < 0.01, "avant la coupe : \(contents.track.samples[2].x)")
        // Reprise : entre 0,9 et 0,4, presque arrivée.
        #expect(abs(contents.track.samples[3].x - 0.547) < 0.01, "après la coupe : \(contents.track.samples[3].x)")
    }
    #expect(!contents.track.samples.contains { $0.x == 0.9 })

    // Un fichier son déclaré mais absent du dossier est ignoré à l'ouverture.
    try FileManager.default.removeItem(at: folder.appendingPathComponent(RecordingFiles.microphone))
    #expect(try RecordingStore.load(folder: folder).audio.isEmpty)
}

@Test func dossierSansVideoMaisAvecSonRetire() throws {
    let base = try temporaryBase()
    defer { try? FileManager.default.removeItem(at: base) }
    // Enregistrement raté : il ne reste que le son et la webcam, inutiles sans la vidéo de l'écran.
    let folder = try RecordingStore.newFolder(in: base)
    for name in RecordingFiles.sideFiles + [RecordingFiles.journal] {
        try Data("x".utf8).write(to: folder.appendingPathComponent(name))
    }
    #expect(RecordingStore.removeIfEmpty(folder))
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    // Avec un fichier que Cliché ne connaît pas, on ne touche à rien.
    let other = try RecordingStore.newFolder(in: base)
    try Data("x".utf8).write(to: other.appendingPathComponent("notes.txt"))
    #expect(!RecordingStore.removeIfEmpty(other))
}

@MainActor
@Test func enregistrementOuvertAvecSaWebcamEtSonSon() async throws {
    let base = try temporaryBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let name = "cliche-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }

    // Un enregistrement complet : l'écran, la webcam, le micro, et un fichier « son du Mac » déclaré mais vide.
    let folder = try RecordingStore.newFolder(in: base)
    try await makeMovie(at: folder.appendingPathComponent(RecordingFiles.video), frames: 30)
    try await makeMovie(at: folder.appendingPathComponent(RecordingFiles.camera), width: 160, height: 120, frames: 30)
    _ = try await makeSoundtrack(at: folder.appendingPathComponent(RecordingFiles.microphone), frequency: 440, duration: 1)
    try Data().write(to: folder.appendingPathComponent(RecordingFiles.systemAudio))
    let info = RecordingInfo(pixelWidth: 320, pixelHeight: 200, pointWidth: 160, pointHeight: 100, duration: 1, fps: 30,
                             kind: "area", createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                             audio: [RecordingAudioFile(kind: AudioTrackKind.system, file: RecordingFiles.systemAudio, offset: 0),
                                     RecordingAudioFile(kind: AudioTrackKind.microphone, file: RecordingFiles.microphone, offset: 0.1),
                                     RecordingAudioFile(kind: AudioTrackKind.microphone, file: "../ailleurs.mov", offset: 0)],
                             cameraOffset: -0.05)
    try RecordingStore.write(info, CursorTrack(samples: [CursorSample(t: 0, x: 0.5, y: 0.5)]), in: folder)

    let doc = try await EditorDocument.recording(in: folder, defaults: defaults)
    #expect(doc.recording != nil && doc.recordingFolder == folder)
    #expect(doc.camera != nil)
    #expect(doc.video?.displayName == folder.lastPathComponent)
    // Le fichier vide et le fichier hors du dossier sont laissés de côté.
    #expect(doc.soundtracks.map(\.kind) == [AudioTrackKind.microphone])
    #expect(doc.soundtracks.first?.offset == 0.1)
    #expect(doc.hasSoundtrack(AudioTrackKind.microphone) && !doc.hasSoundtrack(AudioTrackKind.system))
    let rendered = try VideoRenderer.makeComposition(doc, maxSize: VideoRenderer.exportMaxSize)
    #expect(rendered.structure.hasCamera && rendered.structure.audioTracks == 1)
}

@MainActor
@Test func annotationsRecadrageEtCadreGardesAvecLEnregistrement() async throws {
    let base = try temporaryBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let name = "cliche-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }

    let folder = try RecordingStore.newFolder(in: base)
    try await makeMovie(at: folder.appendingPathComponent(RecordingFiles.video), frames: 30)
    let info = RecordingInfo(pixelWidth: 320, pixelHeight: 200, pointWidth: 320, pointHeight: 200, duration: 1, fps: 30,
                             kind: "display", createdAt: Date(timeIntervalSince1970: 1_800_000_000))
    try RecordingStore.write(info, CursorTrack(), in: folder)

    // Ouvert puis refermé sans rien toucher : rien n'est écrit, le cadre restera celui des réglages du moment.
    let untouched = try await EditorDocument.recording(in: folder, defaults: defaults)
    untouched.saveRecordingEdit()
    #expect(RecordingStore.loadFrame(in: folder) == nil)

    // Annoté, recadré, habillé autrement : tout est gardé dans le dossier de l'enregistrement.
    let doc = try await EditorDocument.recording(in: folder, defaults: defaults)
    doc.annotations = [Annotation(kind: .redact, rect: CGRect(x: 100, y: 60, width: 80, height: 40), color: RGBA.redaction,
                                  size: 1, filled: false, start: 0.2, end: 0.8)]
    doc.setCrop(CropInsets(top: 10, left: 20, bottom: 0, right: 0))
    doc.updateStyle("marge") { $0.padding = 33 }
    doc.updateStyle("fond") { $0.background = .gradient(4) }
    doc.saveRecordingEdit()
    let saved = try #require(RecordingStore.loadFrame(in: folder))
    #expect(saved.crop == CropInsets(top: 10, left: 20, bottom: 0, right: 0))
    #expect(saved.style.padding == 33 && saved.style.background == .gradient(4))
    // Dans le fichier, les annotations sont dans le repère de la vidéo entière (avant recadrage).
    #expect(saved.annotations.first?.rect == CGRect(x: 100, y: 60, width: 80, height: 40))
    #expect(saved.annotations.first?.start == 0.2 && saved.annotations.first?.end == 0.8)

    // Rouvert plus tard, avec d'autres réglages par défaut : on retrouve l'enregistrement tel qu'on l'a laissé.
    let otherName = "cliche-tests-\(UUID().uuidString)"
    let others = UserDefaults(suiteName: otherName)!
    defer { others.removePersistentDomain(forName: otherName) }
    let reopened = try await EditorDocument.recording(in: folder, defaults: others)
    #expect(reopened.cropInsets == doc.cropInsets)
    #expect(reopened.annotations == doc.annotations)
    #expect(reopened.padding == 33 && reopened.background == .gradient(4))
    // Le cadre retrouvé ne devient pas celui des prochaines captures.
    #expect(others.object(forKey: "style.padding") == nil)
    #expect(others.object(forKey: "video.style.padding") == nil)
    // Et rien n'est à annuler à l'ouverture.
    #expect(!reopened.canUndo)
}
