import SwiftUI

/// Fenêtre « Raccourcis clavier » : tout ce qui se fait au clavier, au même endroit.
struct ShortcutsHelpView: View {
    @ObservedObject var settings: AppSettings

    private struct Row: Identifiable {
        let keys: String
        let label: String
        var id: String { keys + label }
    }

    private var captureRows: [Row] {
        ShortcutAction.allCases.map { action in
            Row(keys: settings.shortcut(for: action)?.display ?? "—", label: action.title)
        }
    }

    private var toolRows: [Row] {
        Tool.allCases.map { Row(keys: $0.key.uppercased(), label: $0.label) }
            + [Row(keys: "K", label: "Recadrer à la souris")]
    }

    private let editorRows = [
        Row(keys: "⌘C", label: "Copier l'image ou la vidéo finale"),
        Row(keys: "⌘S", label: "Enregistrer sous…"),
        Row(keys: "⌘Z  ⇧⌘Z", label: "Annuler, rétablir (annotations, cadre, recadrage, montage)"),
        Row(keys: "⌫", label: "Supprimer l'annotation sélectionnée"),
        Row(keys: "← ↑ → ↓", label: "Déplacer la sélection de 1 point (10 avec ⇧)"),
        Row(keys: "⇧ + glisser", label: "Carré, cercle, flèche à 45°, proportions gardées"),
        Row(keys: "⌘+  ⌘−", label: "Agrandir ou réduire l'image (aussi : pincer, ⌘ + défilement)"),
        Row(keys: "⌘0  ⌘1", label: "Image entière, taille réelle"),
        Row(keys: "Échap", label: "Désélectionner")
    ]

    private let recordingRows = [
        Row(keys: "Espace", label: "Lecture, pause"),
        Row(keys: "C", label: "Couper le passage et le zoom à la tête de lecture"),
        Row(keys: "← →", label: "Reculer ou avancer d'une image (d'une seconde avec ⇧)"),
        Row(keys: "⌫", label: "Supprimer le zoom ou le passage sélectionné"),
        Row(keys: "Pincer", label: "Agrandir la ligne de temps (aussi : ⌘ + défilement)")
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                section("Capturer, depuis n'importe quelle app", captureRows,
                        note: "Ces raccourcis se changent dans Réglages › Raccourcis.")
                section("Outils de l'éditeur", toolRows, columns: 2)
                section("Dans l'éditeur", editorRows)
                section("Montage d'un enregistrement", recordingRows)
            }
            .padding(22)
        }
        .frame(minWidth: 520, minHeight: 420)
    }

    private func section(_ title: String, _ rows: [Row], columns: Int = 1, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .leading), count: columns),
                      alignment: .leading, spacing: 6) {
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(row.keys)
                            .font(.callout.monospaced().weight(.medium))
                            .frame(width: columns > 1 ? 28 : 96, alignment: .leading)
                        Text(row.label)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                }
            }
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
