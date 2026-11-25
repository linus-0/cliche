import AppKit
import Testing
@testable import Cliche

// Zoom ajouté d'un clic dans une zone vide de la piste des zooms.

@Test func zoomAjouteAuClicCentreSurLInstant() throws {
    let track = CursorTrack(samples: [CursorSample(t: 0, x: 0.2, y: 0.4), CursorSample(t: 10, x: 0.8, y: 0.4)])
    let state = RecordingEditorState(duration: 10, track: track)
    let zoom = try #require(state.addZoom(centeredAtOutput: 5))
    #expect(zoom.start == 4 && zoom.end == 6)
    #expect(!zoom.isAutomatic)
    #expect(zoom.followsCursor)
    // Il vise l'endroit où se trouvait la souris à l'instant cliqué.
    #expect(abs(zoom.centerX - 0.5) < 0.0001 && abs(zoom.centerY - 0.4) < 0.0001)
    #expect(state.selectedSegmentID == zoom.id)
    #expect(state.edit.segments == [zoom])
}

@Test func zoomAuClicGlisseContreLesBoutsDeLaVideo() throws {
    let state = RecordingEditorState(duration: 10, track: .empty)
    // Trop près du début ou de la fin pour être centré : il garde ses deux secondes.
    let first = try #require(state.addZoom(centeredAtOutput: 0.4))
    #expect(first.start == 0 && first.end == 2)
    let last = try #require(state.addZoom(centeredAtOutput: 9.8))
    #expect(last.start == 8 && last.end == 10)
    // Sans suivi de la souris, il vise le milieu de l'image et ne suit rien.
    #expect(!last.followsCursor && last.centerX == 0.5 && last.centerY == 0.5)
    #expect(state.edit.segments.map(\.id) == [first.id, last.id])
}

@Test func zoomAuClicRefuseDansUnZoomOuSansPlace() throws {
    let state = RecordingEditorState(duration: 10, track: .empty)
    let first = try #require(state.addZoom(atOutput: 2))   // de 2 à 4
    _ = try #require(state.addZoom(atOutput: 4.2))         // de 4,2 à 6,2
    #expect(state.canUndo)
    let before = state.edit

    #expect(state.addZoom(centeredAtOutput: 3) == nil)     // dans un zoom existant
    #expect(state.zoomRange(centeredAtOutput: 3) == nil)
    #expect(state.addZoom(centeredAtOutput: 4.1) == nil)   // 0,2 s de libre : moins que le minimum
    #expect(state.zoomRange(centeredAtOutput: 4.1) == nil)
    #expect(state.edit == before)

    // Un refus ne laisse rien dans la pile d'annulation : annuler défait le dernier vrai ajout.
    state.undo()
    #expect(state.edit.segments.map(\.id) == [first.id])
}

@Test func zoomAuClicNeChevauchePasSesVoisins() throws {
    let state = RecordingEditorState(duration: 10, track: .empty)
    _ = try #require(state.addZoom(atOutput: 2))           // de 2 à 4
    _ = try #require(state.addZoom(atOutput: 7))           // de 7 à 9

    // Assez de place, mais le voisin est proche : le zoom glisse contre lui.
    let pushed = try #require(state.zoomRange(centeredAtOutput: 4.5))
    #expect(pushed == 4...6)
    let pulled = try #require(state.zoomRange(centeredAtOutput: 6.9))
    #expect(pulled == 5...7)

    // Moins de deux secondes entre deux voisins : il remplit le trou, sans dépasser.
    let state2 = RecordingEditorState(duration: 10, track: .empty)
    _ = try #require(state2.addZoom(atOutput: 2))          // de 2 à 4
    _ = try #require(state2.addZoom(atOutput: 5))          // de 5 à 7
    let squeezed = try #require(state2.addZoom(centeredAtOutput: 4.3))
    #expect(squeezed.start == 4 && squeezed.end == 5)
    #expect(state2.edit.segments.map(\.start) == [2, 4, 5])
    for (previous, next) in zip(state2.edit.segments, state2.edit.segments.dropFirst()) {
        #expect(previous.end <= next.start)
    }
    // Après le dernier zoom, il bute contre la fin de la vidéo.
    let tail = try #require(state.addZoom(centeredAtOutput: 9.5))
    #expect(tail.start == 9 && tail.end == 10)
}

@Test func zoomAuClicUneSeuleAnnulation() throws {
    let state = RecordingEditorState(duration: 10, track: .empty)
    #expect(!state.canUndo)
    let zoom = try #require(state.addZoom(centeredAtOutput: 5))
    #expect(state.canUndo)
    state.undo()
    #expect(state.edit.segments.isEmpty)
    #expect(!state.canUndo)
    #expect(state.selectedSegmentID == nil)
    state.redo()
    #expect(state.edit.segments == [zoom])
}

@Test func zoomAuClicSurUnMontageCoupeEtAccelere() throws {
    // Deux passages gardés : 0–4 à vitesse 2 (2 s à l'écran), puis 6–10 à vitesse 1.
    var edit = RecordingEdit()
    edit.clips = [Clip(start: 0, end: 4, speed: 2), Clip(start: 6, end: 10)]
    let state = RecordingEditorState(duration: 10, track: .empty, edit: edit)
    // L'instant de sortie 4 tombe dans le second passage, au temps source 8.
    let zoom = try #require(state.addZoom(centeredAtOutput: 4))
    #expect(zoom.start == 7 && zoom.end == 9)
    let shown = try #require(TimelineMath.zoomOutputRange(zoom, in: state.timeline))
    #expect(shown == 3...5)
}
