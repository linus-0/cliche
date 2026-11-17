import Foundation
import Testing
@testable import Cliche

@Test func correspondanceDesTempsAvecCoupeEtVitesse() {
    // 0–4 s gardé, 4–6 s coupé, 6–10 s gardé en accéléré ×2.
    let timeline = ClipTimeline(clips: [Clip(start: 0, end: 4), Clip(start: 6, end: 10, speed: 2)])
    #expect(timeline.outputDuration == 6)
    #expect(timeline.sourceTime(output: 1) == 1)
    #expect(timeline.sourceTime(output: 4) == 6)
    #expect(timeline.sourceTime(output: 5) == 8)
    #expect(timeline.sourceTime(output: 99) == 10)
    #expect(timeline.outputTime(source: 3) == 3)
    #expect(timeline.outputTime(source: 5) == nil)
    #expect(timeline.outputTime(source: 8) == 5)
    #expect(timeline.nearestOutputTime(source: 4.4) == 4)
    #expect(timeline.nearestOutputTime(source: 5.9) == 4)
}

@Test func couperPuisRetirerUnPassageEtAnnuler() {
    let state = RecordingEditorState(duration: 10, track: .empty)
    #expect(state.edit.clips.count == 1)
    #expect(state.splitClip(atOutput: 4))
    #expect(state.splitClip(atOutput: 6))
    #expect(state.edit.clips.map(\.start) == [0, 4, 6])
    #expect(!state.splitClip(atOutput: 6.05)) // trop près d'un bord

    #expect(state.removeClip(state.edit.clips[1].id))
    #expect(state.outputDuration == 8)
    #expect(state.timeline.sourceTime(output: 5) == 7)

    state.undo()
    #expect(state.edit.clips.count == 3)
    state.redo()
    #expect(state.edit.clips.count == 2)

    // On ne peut pas retirer le dernier passage.
    #expect(state.removeClip(state.edit.clips[0].id))
    #expect(!state.removeClip(state.edit.clips[0].id))
}

@Test func rognerUnPassageSansEmpieterSurLeVoisin() {
    let state = RecordingEditorState(duration: 10, track: .empty)
    state.splitClip(atOutput: 5)
    let first = state.edit.clips[0].id
    let second = state.edit.clips[1].id
    state.trimClip(first, end: 3)
    state.trimClip(second, start: 1) // ne peut pas remonter avant la fin du premier
    #expect(state.edit.clips[0].end == 3)
    #expect(state.edit.clips[1].start == 3)
    state.trimClip(second, end: 99)
    #expect(state.edit.clips[1].end == 10)
    state.setClipSpeed(second, speed: 2)
    #expect(state.outputDuration == 3 + 3.5)
}

@Test func zoomsSansChevauchement() throws {
    let track = CursorTrack(samples: [CursorSample(t: 0, x: 0.2, y: 0.4), CursorSample(t: 10, x: 0.8, y: 0.4)])
    let state = RecordingEditorState(duration: 10, track: track)
    let first = try #require(state.addZoom(atOutput: 2))
    #expect(first.start == 2 && first.end == 4)
    #expect(abs(first.centerX - 0.32) < 0.0001)

    #expect(state.addZoom(atOutput: 3) == nil) // déjà un zoom ici
    let second = try #require(state.addZoom(atOutput: 5))

    // Étirer le premier jusqu'au second, pas au-delà.
    state.updateZoom(first.id, start: 2, end: 9)
    #expect(state.edit.segments[0].end == 5)
    // Déplacer le second au-delà de la fin : il garde sa longueur.
    state.updateZoom(second.id, start: 9.5, end: 11.5)
    #expect(state.edit.segments[1].end == 10)
    #expect(abs(state.edit.segments[1].start - 8) < 0.0001)

    // Tirer le bord gauche du second au-delà de son voisin : la fin ne bouge pas.
    state.updateZoom(second.id, start: 1, end: 10)
    #expect(state.edit.segments[1].start == 5)
    #expect(state.edit.segments[1].end == 10)

    state.removeZoom(first.id)
    #expect(state.edit.segments.count == 1)
    state.undo()
    #expect(state.edit.segments.count == 2)
}

@Test func zoomsAutomatiquesRemplacesMaisPasLesManuels() throws {
    let state = RecordingEditorState(duration: 20, track: .empty)
    let manual = try #require(state.addZoom(atOutput: 5))
    state.autoZoomProvider = { settings in
        [ZoomSegment(start: 1, end: 3, scale: settings.scale, isAutomatic: true),
         ZoomSegment(start: 4, end: 6, scale: settings.scale, isAutomatic: true),   // chevauche le zoom manuel
         ZoomSegment(start: 12, end: 14, scale: settings.scale, isAutomatic: true)]
    }
    state.regenerateAutoZooms()
    #expect(state.edit.segments.map(\.start) == [1, 5, 12])
    state.edit.zoom.scale = 3
    state.regenerateAutoZooms()
    #expect(state.edit.segments.count == 3)
    #expect(state.edit.segments.first { $0.id == manual.id }?.scale == 2)
    #expect(state.edit.segments[0].scale == 3)
}

@Test func positionBruteInterpolee() {
    let track = CursorTrack(samples: [CursorSample(t: 1, x: 0, y: 0), CursorSample(t: 3, x: 1, y: 0.5)])
    #expect(track.rawPosition(at: 0) == CGPoint(x: 0, y: 0))
    #expect(track.rawPosition(at: 2) == CGPoint(x: 0.5, y: 0.25))
    #expect(track.rawPosition(at: 9) == CGPoint(x: 1, y: 0.5))
    #expect(CursorTrack.empty.rawPosition(at: 1) == nil)
}
