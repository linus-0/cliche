import SwiftUI

// Réglages de montage d'un enregistrement, affichés dans la colonne de droite :
// zooms (réglages généraux et zoom sélectionné) et curseur de la souris.

// MARK: - Annulation des réglages continus

/// Regroupe en une seule annulation les changements d'un même réglage qui se suivent de près
/// (un curseur qu'on fait glisser) : `registerUndo()` n'est appelé qu'au premier changement.
final class RecordingUndoGrouping {
    private var key: String?
    private var date = Date.distantPast
    private var lastEdit: RecordingEdit?

    func change(_ key: String, in state: RecordingEditorState, _ body: () -> Void) {
        let now = Date()
        // Le geste continue si c'est le même réglage, à moins d'une seconde du changement précédent,
        // et que rien d'autre n'a modifié le montage entre-temps (annulation, ligne de temps…).
        let continuing = self.key == key && now.timeIntervalSince(date) < 1 && lastEdit == state.edit
        if !continuing { state.registerUndo() }
        body()
        self.key = key
        date = now
        lastEdit = state.edit
    }
}

// MARK: - Éléments communs

/// Une ligne « titre … interrupteur ».
private struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .font(.callout)
    }
}

private extension View {
    /// Grise un réglage qui ne sert à rien pour l'instant.
    func dimmed(_ inactive: Bool) -> some View {
        disabled(inactive).opacity(inactive ? 0.5 : 1)
    }
}

// MARK: - Zooms

struct ZoomInspectorSection: View {
    @ObservedObject var state: RecordingEditorState

    @State private var undo = RecordingUndoGrouping()

    init(state: RecordingEditorState) {
        _state = ObservedObject(wrappedValue: state)
    }

    var body: some View {
        let off = !state.edit.zoom.enabled
        let noCursor = !state.hasCursor
        InspectorSection("Zooms") {
            SwitchRow(title: "Zooms", isOn: enabledBinding)
            Group {
                SliderRow(title: "Force", value: scaleBinding, range: 1.2...4) { RecordingUIFormat.factor($0) }
                    .dimmed(off)
                SliderRow(title: "Entrée", value: setting(\.easeIn, key: "entrée"), range: 0.2...2) { RecordingUIFormat.seconds($0) }
                    .dimmed(off)
                SliderRow(title: "Sortie", value: setting(\.easeOut, key: "sortie"), range: 0.2...2) { RecordingUIFormat.seconds($0) }
                    .dimmed(off)
                SliderRow(title: "Maintien après un clic", value: holdBinding, range: 0.5...5) { RecordingUIFormat.seconds($0) }
                    .dimmed(off || noCursor)
                SliderRow(title: "Suivi de la souris", value: setting(\.follow, key: "suivi"), range: 0...1) { RecordingUIFormat.percent($0) }
                    .dimmed(off || noCursor)
                SliderRow(title: "Flou de mouvement", value: setting(\.motionBlur, key: "flou"), range: 0...1) { RecordingUIFormat.percent($0) }
                    .dimmed(off)
                Button {
                    state.regenerateAutoZooms()
                } label: {
                    Label("Recalculer les zooms", systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity)
                }
                .disabled(off || noCursor)
                .help(noCursor ? "Cette vidéo n'a pas de suivi de la souris"
                               : "Recrée les zooms automatiques à partir des clics ; tes zooms manuels sont conservés")
            }
            if let segment = selectedSegment {
                Divider()
                selectedZoom(segment)
            }
        }
    }

    private var selectedSegment: ZoomSegment? {
        guard let id = state.selectedSegmentID else { return nil }
        return state.edit.segments.first { $0.id == id }
    }

    private func selectedZoom(_ segment: ZoomSegment) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Zoom sélectionné")
                .font(.callout.weight(.semibold))
            if segment.isAutomatic {
                Text("Zoom automatique : si tu le modifies, il sera conservé au prochain recalcul.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SliderRow(title: "Force", value: selectedScaleBinding(segment.id), range: 1.05...6) { RecordingUIFormat.factor($0) }
            SwitchRow(title: "Suivre la souris", isOn: followBinding(segment.id))
                .dimmed(!state.hasCursor)
            Button(role: .destructive) {
                state.removeZoom(segment.id)
            } label: {
                Label("Supprimer", systemImage: "trash")
            }
            .help("Supprimer ce zoom")
        }
    }

    // MARK: Liaisons

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { state.edit.zoom.enabled },
            set: { value in
                guard value != state.edit.zoom.enabled else { return }
                state.registerUndo()
                state.edit.zoom.enabled = value
            }
        )
    }

    private func setting(_ keyPath: WritableKeyPath<ZoomSettings, Double>, key: String) -> Binding<Double> {
        Binding(
            get: { state.edit.zoom[keyPath: keyPath] },
            set: { value in
                guard value != state.edit.zoom[keyPath: keyPath] else { return }
                undo.change(key, in: state) {
                    state.edit.zoom[keyPath: keyPath] = value
                }
            }
        )
    }

    /// La force générale s'applique aussi aux zooms automatiques, qui restent automatiques.
    private var scaleBinding: Binding<Double> {
        Binding(
            get: { state.edit.zoom.scale },
            set: { value in
                guard value != state.edit.zoom.scale else { return }
                undo.change("force", in: state) {
                    var edit = state.edit
                    edit.zoom.scale = value
                    for index in edit.segments.indices where edit.segments[index].isAutomatic {
                        edit.segments[index].scale = value
                    }
                    state.edit = edit
                }
            }
        )
    }

    /// Le maintien change la durée des zooms automatiques : ils sont recalculés au fil du réglage.
    private var holdBinding: Binding<Double> {
        Binding(
            get: { state.edit.zoom.hold },
            set: { value in
                guard value != state.edit.zoom.hold else { return }
                undo.change("maintien", in: state) {
                    state.edit.zoom.hold = value
                    state.regenerateAutoZooms(registerUndo: false)
                }
            }
        )
    }

    private func selectedScaleBinding(_ id: UUID) -> Binding<Double> {
        Binding(
            get: { state.edit.segments.first { $0.id == id }?.scale ?? state.edit.zoom.scale },
            set: { value in
                guard let segment = state.edit.segments.first(where: { $0.id == id }), segment.scale != value else { return }
                undo.change("zoom-\(id.uuidString)", in: state) {
                    state.setZoomScale(id, scale: value)
                }
            }
        )
    }

    /// Choisir si le zoom suit la souris le rend manuel.
    private func followBinding(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { state.edit.segments.first { $0.id == id }?.followsCursor ?? false },
            set: { value in
                guard let index = state.edit.segments.firstIndex(where: { $0.id == id }),
                      state.edit.segments[index].followsCursor != value else { return }
                state.registerUndo()
                var edit = state.edit
                edit.segments[index].followsCursor = value
                edit.segments[index].isAutomatic = false
                state.edit = edit
            }
        )
    }
}

// MARK: - Curseur

struct CursorInspectorSection: View {
    @ObservedObject var state: RecordingEditorState

    @State private var undo = RecordingUndoGrouping()

    init(state: RecordingEditorState) {
        _state = ObservedObject(wrappedValue: state)
    }

    var body: some View {
        let cursor = state.edit.cursor
        // Sans suivi de la souris, toute la section est grisée.
        let off = !state.hasCursor
        let hidden = off || !cursor.visible
        InspectorSection("Curseur") {
            if off {
                Text("Cette vidéo n'a pas de suivi de la souris.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SwitchRow(title: "Afficher le curseur", isOn: flag(\.visible))
                .dimmed(off)
            SliderRow(title: "Taille", value: number(\.size, key: "taille"), range: 0.5...4) { RecordingUIFormat.factor($0) }
                .dimmed(hidden)
            SliderRow(title: "Lissage", value: number(\.smoothing, key: "lissage"), range: 0...1) { RecordingUIFormat.percent($0) }
                .dimmed(hidden)
            SwitchRow(title: "Effet au clic", isOn: flag(\.clickEffect))
                .dimmed(off)
            SliderRow(title: "Taille de l'effet", value: number(\.clickEffectSize, key: "effet"), range: 0.5...3) { RecordingUIFormat.factor($0) }
                .dimmed(off || !cursor.clickEffect)
            SwitchRow(title: "Masquer à l'arrêt", isOn: flag(\.hideWhenIdle))
                .dimmed(hidden)
            SliderRow(title: "Délai", value: number(\.idleDelay, key: "délai"), range: 0.5...5) { RecordingUIFormat.seconds($0) }
                .dimmed(hidden || !cursor.hideWhenIdle)
        }
    }

    // MARK: Liaisons

    private func flag(_ keyPath: WritableKeyPath<CursorSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { state.edit.cursor[keyPath: keyPath] },
            set: { value in
                guard value != state.edit.cursor[keyPath: keyPath] else { return }
                state.registerUndo()
                state.edit.cursor[keyPath: keyPath] = value
            }
        )
    }

    private func number(_ keyPath: WritableKeyPath<CursorSettings, Double>, key: String) -> Binding<Double> {
        Binding(
            get: { state.edit.cursor[keyPath: keyPath] },
            set: { value in
                guard value != state.edit.cursor[keyPath: keyPath] else { return }
                undo.change(key, in: state) {
                    state.edit.cursor[keyPath: keyPath] = value
                }
            }
        )
    }
}
