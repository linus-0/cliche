import CoreGraphics
import Foundation
import Testing
@testable import Cliche

// Réglages de montage repris d'un enregistrement à l'autre : zooms, curseur, pastille de la webcam, volumes.
// Chaque test a ses propres réglages (une suite UserDefaults à lui) : rien ne dépend de la machine.

private func scratchDefaults() -> (UserDefaults, String) {
    let name = "cliche-tests-\(UUID().uuidString)"
    return (UserDefaults(suiteName: name)!, name)
}

private func temporaryFolder() throws -> URL {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("cliche-defaults-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return base
}

private func info(duration: Double, kind: String = "display") -> RecordingInfo {
    RecordingInfo(pixelWidth: 320, pixelHeight: 200, pointWidth: 320, pointHeight: 200, duration: duration, fps: 30,
                  kind: kind, createdAt: Date(timeIntervalSince1970: 1_800_000_000))
}

/// Un enregistrement tout neuf (pas encore de montage), ouvert avec les réglages de `defaults`.
@MainActor
private func newRecording(_ video: VideoSource, _ first: CGImage, defaults: UserDefaults) -> EditorDocument {
    EditorDocument(video: video, firstFrame: first, info: info(duration: video.duration), track: .empty, folder: nil,
                   defaults: defaults)
}

@Test func reglagesDeMontageRetenusDansLeurPropreRangement() {
    let (defaults, name) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: name) }
    let stored = RecordingStore.Defaults(store: defaults)

    // Rien de retenu : les valeurs d'origine.
    #expect(stored.newEdit == RecordingEdit())

    stored.camera = CameraSettings(visible: true, size: 0.4, corner: .topRight, shape: .rounded, mirrored: false)
    stored.zoom.scale = 3
    stored.cursor.size = 2.5
    stored.audio = AudioSettings(systemVolume: 0.5, microphoneVolume: 1.2, videoVolume: 0.3)

    let again = RecordingStore.Defaults(store: defaults)
    #expect(again.camera == CameraSettings(visible: true, size: 0.4, corner: .topRight, shape: .rounded, mirrored: false))
    #expect(again.zoom.scale == 3 && again.cursor.size == 2.5)
    #expect(again.audio.systemVolume == 0.5 && again.audio.microphoneVolume == 1.2)
    // Le volume d'une vidéo importée n'est jamais repris.
    #expect(again.audio.videoVolume == 1)
    // Un montage neuf part de ces réglages, sans zoom ni coupe.
    let edit = again.newEdit
    #expect(edit.camera == again.camera && edit.audio == again.audio && edit.zoom == again.zoom && edit.cursor == again.cursor)
    #expect(edit.segments.isEmpty && edit.clips.isEmpty)
}

@Test func seulsLesReglagesChangesSontRetenus() {
    let (defaults, name) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: name) }
    let stored = RecordingStore.Defaults(store: defaults)

    // Un ancien enregistrement, avec ses réglages à lui.
    var old = RecordingEdit()
    old.zoom.scale = 3.5
    old.cursor.size = 3
    old.camera.corner = .topLeft
    old.audio.microphoneVolume = 0.4

    // On y fait une coupe : aucun réglage n'a changé, rien n'est retenu.
    var cut = old
    cut.clips = [Clip(start: 0, end: 1), Clip(start: 2, end: 3)]
    stored.remember(from: old, to: cut)
    #expect(stored.newEdit == RecordingEdit())

    // On change la forme de la pastille : la pastille est retenue, pas le reste.
    var reshaped = cut
    reshaped.camera.shape = .rounded
    stored.remember(from: cut, to: reshaped)
    #expect(stored.camera == reshaped.camera)
    #expect(stored.zoom == ZoomSettings() && stored.cursor == CursorSettings() && stored.audio == AudioSettings())

    // Le volume du son du Mac : lui seul, pas celui du micro qu'on n'a pas touché.
    var quieter = reshaped
    quieter.audio.systemVolume = 0.6
    stored.remember(from: reshaped, to: quieter)
    #expect(stored.audio.systemVolume == 0.6 && stored.audio.microphoneVolume == 1)
}

@Test func bandeSonCoupeeNonRetenuePourLaProchaineFois() {
    let (defaults, name) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: name) }
    let stored = RecordingStore.Defaults(store: defaults)

    var edit = RecordingEdit()
    var next = edit
    next.audio.microphoneVolume = 0.7
    stored.remember(from: edit, to: next)
    #expect(stored.audio.microphoneVolume == 0.7)

    // Micro coupé pour cet enregistrement : le prochain garde le dernier volume audible.
    edit = next
    next.audio.microphoneVolume = 0
    next.audio.systemVolume = 0
    stored.remember(from: edit, to: next)
    #expect(stored.audio.microphoneVolume == 0.7 && stored.audio.systemVolume == 1)

    // Le volume d'une vidéo importée ne concerne qu'elle.
    edit = next
    next.audio.videoVolume = 0.2
    stored.remember(from: edit, to: next)
    #expect(stored.newEdit.audio.videoVolume == 1)
}

@MainActor
@Test func pastilleEtVolumesReprisPourLEnregistrementSuivant() async throws {
    let base = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: base) }
    let (defaults, name) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: name) }
    // Les réglages de la machine ne doivent ni servir ni bouger.
    let machine = [RecordingStore.defaultZoom == ZoomSettings(), RecordingStore.defaultCursor == CursorSettings(),
                   RecordingStore.defaultCamera == CameraSettings(), RecordingStore.defaultAudio == AudioSettings()]
    let machineCamera = RecordingStore.defaultCamera
    let machineAudio = RecordingStore.defaultAudio

    let url = base.appendingPathComponent("ecran.mov")
    try await makeMovie(at: url, frames: 30)
    let (video, first) = try await VideoSource.load(url: url)

    // Premier enregistrement : réglages d'origine, quels que soient ceux de la machine.
    let doc = newRecording(video, first, defaults: defaults)
    let state = try #require(doc.recording)
    #expect(state.edit.camera == CameraSettings() && state.edit.audio == AudioSettings())
    #expect(state.edit.zoom == ZoomSettings() && state.edit.cursor == CursorSettings())

    // On déplace la pastille, on la rapetisse, on baisse le micro, on grossit le curseur.
    state.edit.camera.corner = .topRight
    state.edit.camera.size = 0.18
    state.edit.camera.mirrored = false
    state.edit.audio.microphoneVolume = 0.8
    state.edit.cursor.size = 2
    state.edit.zoom.scale = 2.6
    // Fermer la fenêtre retient tout de suite ce qui vient d'être réglé.
    doc.saveRecordingEdit()

    let next = newRecording(video, first, defaults: defaults)
    let nextEdit = try #require(next.recording).edit
    #expect(nextEdit.camera == CameraSettings(visible: true, size: 0.18, corner: .topRight, shape: .circle, mirrored: false))
    #expect(nextEdit.audio.microphoneVolume == 0.8 && nextEdit.audio.systemVolume == 1)
    #expect(nextEdit.cursor.size == 2 && nextEdit.zoom.scale == 2.6)

    // Annuler un réglage le ramène aussi pour la prochaine fois.
    state.edit.camera.corner = .bottomLeft
    doc.saveRecordingEdit()
    #expect(RecordingStore.Defaults(store: defaults).camera.corner == .bottomLeft)

    #expect(machine == [RecordingStore.defaultZoom == ZoomSettings(), RecordingStore.defaultCursor == CursorSettings(),
                        RecordingStore.defaultCamera == CameraSettings(), RecordingStore.defaultAudio == AudioSettings()])
    #expect(machineCamera == RecordingStore.defaultCamera && machineAudio == RecordingStore.defaultAudio)
}

@MainActor
@Test func enregistrementRouvertGardeSesReglages() async throws {
    let base = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: base) }
    let (defaults, name) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: name) }

    let folder = try RecordingStore.newFolder(in: base)
    try await makeMovie(at: folder.appendingPathComponent(RecordingFiles.video), frames: 60)
    try RecordingStore.write(info(duration: 2), CursorTrack(), in: folder)

    // Le montage fait à l'époque : pastille en haut à gauche, carrée, micro à 40 %, gros curseur.
    var mine = RecordingEdit()
    mine.camera = CameraSettings(visible: false, size: 0.3, corner: .topLeft, shape: .rounded, mirrored: false)
    mine.audio.microphoneVolume = 0.4
    mine.cursor.size = 3
    mine.zoom.scale = 3.2
    mine.clips = [Clip(start: 0, end: 2)]
    RecordingStore.save(mine, in: folder)

    // Depuis, d'autres réglages ont été retenus.
    let stored = RecordingStore.Defaults(store: defaults)
    var latest = CameraSettings()
    latest.corner = .bottomRight
    stored.camera = latest
    stored.audio = AudioSettings(systemVolume: 1, microphoneVolume: 1.3, videoVolume: 1)

    let doc = try await EditorDocument.recording(in: folder, defaults: defaults)
    let state = try #require(doc.recording)
    // Il s'ouvre avec SES réglages, pas ceux du moment.
    #expect(state.edit.camera == mine.camera && state.edit.audio == mine.audio)
    #expect(state.edit.cursor == mine.cursor && state.edit.zoom == mine.zoom)

    // Refermé tel quel, ou après une coupe : les réglages du moment ne bougent pas.
    doc.saveRecordingEdit()
    #expect(state.cut(atOutput: 1) || state.splitClip(atOutput: 1))
    doc.saveRecordingEdit()
    #expect(stored.camera == latest && stored.audio.microphoneVolume == 1.3)
    #expect(stored.cursor == CursorSettings() && stored.zoom == ZoomSettings())
    #expect(RecordingStore.loadEdit(in: folder)?.camera == mine.camera)

    // On y change la taille du curseur : ce réglage-là est retenu, la pastille et les volumes non.
    state.edit.cursor.size = 1.2
    doc.saveRecordingEdit()
    #expect(stored.cursor.size == 1.2)
    #expect(stored.camera == latest && stored.audio.microphoneVolume == 1.3 && stored.zoom == ZoomSettings())
}

@MainActor
@Test func videoImporteeRepriseAvecLesReglagesDeZoom() async throws {
    let base = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: base) }
    let (defaults, name) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: name) }

    let url = base.appendingPathComponent("import.mov")
    try await makeMovie(at: url, frames: 30)
    let (video, first) = try await VideoSource.load(url: url)

    let stored = RecordingStore.Defaults(store: defaults)
    stored.zoom.scale = 3

    // Une vidéo importée part des réglages retenus…
    let doc = EditorDocument(video: video, firstFrame: first, defaults: defaults)
    let state = try #require(doc.recording)
    #expect(doc.recordingInfo?.isImported == true)
    #expect(state.edit.zoom.scale == 3 && state.edit.audio.videoVolume == 1)

    // … et ce qu'on y règle sert aussi la fois suivante, sauf le volume de son propre son.
    state.edit.zoom.easeIn = 1.1
    state.edit.audio.videoVolume = 0
    doc.saveRecordingEdit()
    #expect(stored.zoom.easeIn == 1.1 && stored.zoom.scale == 3)
    #expect(EditorDocument(video: video, firstFrame: first, defaults: defaults).recording?.edit.audio.videoVolume == 1)
}
