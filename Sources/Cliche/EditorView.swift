import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Fenêtre d'édition

struct EditorView: View {
    @ObservedObject var doc: EditorDocument
    let onCopy: () -> Void
    let onSave: () -> Void
    var onCancelExport: () -> Void = {}
    /// Lecture de la vidéo montée (nil pour une image).
    var player: RecordingPlayerController?
    var onCopyText: () -> Void = {}
    var onShare: () -> Void = {}
    /// Fichier de l'image finale, fabriqué au moment où on commence à la glisser hors de la fenêtre.
    var dragFile: () -> URL? = { nil }
    /// Images ou vidéos déposées sur la fenêtre.
    var onOpenFiles: ([URL]) -> Void = { _ in }

    /// Hauteur de la ligne de temps d'une vidéo, avec sa piste d'annotations s'il y en a.
    static func timelineHeight(for doc: EditorDocument) -> CGFloat {
        guard doc.recording != nil else { return 0 }
        return RecordingTimelineView.height(annotationLanes: RecordingTimelineView.annotationLanes(for: doc.annotations.count))
    }

    /// Largeur du panneau de réglages, à droite, et de la barre d'outils, à gauche.
    static let inspectorWidth: CGFloat = 268
    static let toolStripWidth: CGFloat = 54

    var body: some View {
        Group {
            if let state = doc.recording, let player {
                recordingBody(state: state, player: player)
            } else {
                classicBody
            }
        }
        // Si le contenu ne tient pas en hauteur, c'est le bas qui est rogné, jamais la barre du haut.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottom) {
            ToastView(message: doc.toast)
                .padding(.bottom, Self.timelineHeight(for: doc))
        }
        .overlay {
            if let progress = doc.exportProgress {
                ExportProgressView(progress: progress, onCancel: onCancelExport)
            }
        }
        // Une image ou une vidéo déposée sur la fenêtre s'ouvre dans un nouvel éditeur.
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            let group = DispatchGroup()
            var urls: [URL] = []
            for provider in providers {
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    DispatchQueue.main.async {
                        if let url { urls.append(url) }
                        group.leave()
                    }
                }
            }
            group.notify(queue: .main) {
                if !urls.isEmpty { onOpenFiles(urls) }
            }
            return !providers.isEmpty
        }
    }
}

struct ExportProgressView: View {
    let progress: Double
    let onCancel: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.18)
            VStack(spacing: 12) {
                Text("Export de la vidéo…")
                    .font(.headline)
                ProgressView(value: min(max(progress, 0), 1))
                    .frame(width: 240)
                Text("\(Int((progress * 100).rounded())) %")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button("Annuler", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
        }
    }
}

extension EditorView {
    /// Image : outils de dessin et zone de dessin.
    private var classicBody: some View {
        VStack(spacing: 0) {
            TopBar(doc: doc, onCopy: onCopy, onSave: onSave, onCopyText: onCopyText, onShare: onShare, dragFile: dragFile)
                .disabled(doc.isCropping)
                .zIndex(1)
            Divider()
            HStack(spacing: 0) {
                ToolStrip(doc: doc)
                    .disabled(doc.isCropping)
                    .zIndex(1)
                Divider()
                VStack(spacing: 0) {
                    if doc.isCropping {
                        CropStage(doc: doc)
                    } else {
                        CanvasRepresentable(doc: doc)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                    }
                }
                Divider()
                InspectorView(doc: doc)
                    .frame(width: Self.inspectorWidth)
                    .disabled(doc.isCropping)
            }
        }
    }

    /// Vidéo (enregistrement d'écran ou vidéo importée) : en mode « Aperçu », lecture du résultat ; en mode
    /// « Annoter », outils de dessin sur l'image arrêtée. Dessous, la ligne de temps ; à droite, les réglages.
    private func recordingBody(state: RecordingEditorState, player: RecordingPlayerController) -> some View {
        let annotating = doc.videoMode == .annotate && !doc.isCropping
        return VStack(spacing: 0) {
            RecordingTopBar(doc: doc, state: state, onCopy: onCopy, onSave: onSave, onShare: onShare)
                .disabled(doc.isCropping)
                .zIndex(1)
            Divider()
            HStack(spacing: 0) {
                if annotating {
                    ToolStrip(doc: doc)
                        .zIndex(1)
                    Divider()
                }
                VStack(spacing: 0) {
                    if doc.isCropping {
                        CropStage(doc: doc)
                    } else if annotating {
                        VideoAnnotationBar(doc: doc)
                            .zIndex(1)
                        Divider()
                        CanvasRepresentable(doc: doc)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                    } else {
                        RecordingPlayerRepresentable(controller: player)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                    }
                    Divider()
                    RecordingTimelineView(state: state, filmstrip: doc.filmstrip, doc: doc,
                                          annotationLanes: RecordingTimelineView.annotationLanes(for: doc.annotations.count))
                        .frame(height: Self.timelineHeight(for: doc))
                        .disabled(doc.isCropping)
                        .zIndex(1)
                }
                Divider()
                InspectorView(doc: doc)
                    .frame(width: Self.inspectorWidth)
                    .disabled(doc.isCropping)
            }
        }
    }
}

/// Barre du haut d'une vidéo : le mode (aperçu ou annotation), l'annulation et l'export.
/// (La durée du montage est dans la ligne de temps.)
struct RecordingTopBar: View {
    @ObservedObject var doc: EditorDocument
    @ObservedObject var state: RecordingEditorState
    let onCopy: () -> Void
    let onSave: () -> Void
    var onShare: () -> Void = {}

    var body: some View {
        HStack(spacing: 14) {
            Picker("Mode", selection: $doc.videoMode) {
                Text("Aperçu").tag(EditorDocument.VideoMode.preview)
                Text("Annoter").tag(EditorDocument.VideoMode.annotate)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 180)
            .help("Aperçu : lire la vidéo telle qu'elle sera exportée. Annoter : dessiner sur l'image où se trouve la tête de lecture.")
            Label(doc.recordingInfo?.isImported == true ? "Vidéo" : "Enregistrement d'écran",
                  systemImage: doc.recordingInfo?.isImported == true ? "film" : "record.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button { doc.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(.borderless)
                .disabled(!doc.canUndo)
                .help("Annuler (⌘Z)")
            Button { doc.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .buttonStyle(.borderless)
                .disabled(!doc.canRedo)
                .help("Rétablir (⇧⌘Z)")
            Divider().frame(height: 22)
            Button(action: onShare) { Image(systemName: "square.and.arrow.up") }
                .buttonStyle(.borderless)
                .help("Exporter la vidéo et la partager (AirDrop, Mail, Messages…)")
                .disabled(doc.exportProgress != nil)
            Button(action: onSave) { Label("Enregistrer…", systemImage: "square.and.arrow.down") }
                .help("Enregistrer en MP4 ou en GIF (⌘S)")
                .disabled(doc.exportProgress != nil)
            Button(action: onCopy) { Label("Copier", systemImage: "doc.on.doc") }
                .buttonStyle(.borderedProminent)
                .help("Exporter et copier la vidéo (⌘C)")
                .disabled(doc.exportProgress != nil)
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
    }
}

/// Durée du montage, tenue à jour dans le pied de l'inspecteur.
struct RecordingDurationLabel: View {
    @ObservedObject var state: RecordingEditorState

    var body: some View {
        Text("Durée : \(formatTime(state.outputDuration))")
    }
}

// MARK: - Annotation d'une vidéo

/// Au-dessus de l'image, en mode « Annoter » : le style de l'annotation, et le passage où elle est visible.
struct VideoAnnotationBar: View {
    @ObservedObject var doc: EditorDocument

    var body: some View {
        HStack(spacing: 14) {
            // Les réglages gardent leur taille (sinon « Remplir » perdait son libellé) ; c'est ce qui suit qui
            // se raccourcit quand la place manque.
            AnnotationStyleControls(doc: doc, showsHint: false)
                .fixedSize()
            Spacer(minLength: 8)
            if let selected = doc.selected {
                // Libellé complet, puis abrégé, puis l'horloge seule : le menu ne doit jamais élargir la fenêtre.
                ViewThatFits(in: .horizontal) {
                    timingMenu(Label(Self.summary(of: selected, in: doc), systemImage: "clock"))
                    timingMenu(Label(Self.shortSummary(of: selected, in: doc), systemImage: "clock"))
                    timingMenu(Image(systemName: "clock"))
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    hint("L'image est montrée sans zoom ni curseur ; dans la vidéo, les annotations suivent l'image.")
                    hint("Image sans zoom ni curseur")
                    Color.clear.frame(width: 0, height: 0)
                }
                .help("Sélectionne une annotation pour choisir quand elle apparaît et disparaît.")
            }
        }
        .padding(.horizontal, 14)
        // Si les couleurs perso sont nombreuses et la fenêtre étroite, la barre est rognée à droite
        // au lieu d'élargir toute la fenêtre (et de pousser outils et réglages hors de l'écran).
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .frame(height: 40)
        .clipped()
    }

    private func timingMenu<Title: View>(_ title: Title) -> some View {
        Menu {
            Button("Pendant toute la vidéo") { doc.clearSelectedTiming() }
            Divider()
            Button("Apparaît ici (\(formatTime(doc.displayTime(forSource: doc.currentTime))))") { doc.setSelectedStartHere() }
            Button("Disparaît ici (\(formatTime(doc.displayTime(forSource: doc.currentTime))))") { doc.setSelectedEndHere() }
        } label: {
            title
        }
        .fixedSize()
        .help("Choisir le passage de la vidéo pendant lequel cette annotation est visible. On peut aussi tirer les bords de sa barre, dans la ligne de temps.")
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
    }

    /// Version courte du passage : « 0:02,0 – 0:05,5 », « Dès 0:02,0 », « → 0:05,5 », « Toujours ».
    static func shortSummary(of annotation: Annotation, in doc: EditorDocument) -> String {
        let start = annotation.start.map { formatTime(doc.displayTime(forSource: $0)) }
        let end = annotation.end.map { formatTime(doc.displayTime(forSource: $0)) }
        switch (start, end) {
        case (let start?, let end?): return "\(start) – \(end)"
        case (let start?, nil): return "Dès \(start)"
        case (nil, let end?): return "→ \(end)"
        case (nil, nil): return "Toujours"
        }
    }

    /// « Toute la vidéo », « De 0:02,0 à 0:05,5 », « Dès 0:02,0 », « Jusqu'à 0:05,5 » (instants de la vidéo montée).
    static func summary(of annotation: Annotation, in doc: EditorDocument) -> String {
        let start = annotation.start.map { formatTime(doc.displayTime(forSource: $0)) }
        let end = annotation.end.map { formatTime(doc.displayTime(forSource: $0)) }
        switch (start, end) {
        case (let start?, let end?): return "De \(start) à \(end)"
        case (let start?, nil): return "Dès \(start)"
        case (nil, let end?): return "Jusqu'à \(end)"
        case (nil, nil): return "Toute la vidéo"
        }
    }
}

struct CanvasRepresentable: NSViewRepresentable {
    let doc: EditorDocument

    func makeNSView(context: Context) -> CanvasView {
        CanvasView(doc: doc)
    }

    func updateNSView(_ nsView: CanvasView, context: Context) {
        nsView.needsDisplay = true
    }
}

struct ToastView: View {
    let message: ToastMessage?

    var body: some View {
        if let message {
            Label(message.text, systemImage: message.symbol)
                .font(.callout.weight(.medium))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                .padding(.bottom, 24)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

// MARK: - Barre du haut : style des annotations + export

struct TopBar: View {
    @ObservedObject var doc: EditorDocument
    let onCopy: () -> Void
    let onSave: () -> Void
    var onCopyText: () -> Void = {}
    var onShare: () -> Void = {}
    var dragFile: () -> URL? = { nil }

    var body: some View {
        HStack(spacing: 14) {
            AnnotationStyleControls(doc: doc)
            Spacer(minLength: 8)
            Button { doc.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(.borderless)
                .disabled(!doc.canUndo)
                .help("Annuler (⌘Z)")
            Button { doc.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .buttonStyle(.borderless)
                .disabled(!doc.canRedo)
                .help("Rétablir (⇧⌘Z)")
            Divider().frame(height: 22)
            Button(action: onCopyText) { Image(systemName: "text.viewfinder") }
                .buttonStyle(.borderless)
                .help("Copier le texte lu dans la capture (⇧⌘C)")
                .disabled(doc.exportProgress != nil)
            Button(action: onShare) { Image(systemName: "square.and.arrow.up") }
                .buttonStyle(.borderless)
                .help("Partager (AirDrop, Mail, Messages…)")
                .disabled(doc.exportProgress != nil)
            if doc.video == nil {
                // Pastille à glisser hors de la fenêtre : l'image finale se dépose dans Slack, Mail, le Finder…
                Label("Glisser", systemImage: "hand.draw")
                    .font(.callout)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                    .contentShape(Capsule())
                    .onDrag {
                        dragFile().flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider()
                    }
                    .help("Glisse cette pastille vers une autre app (Slack, Mail, le Finder…) pour y déposer l'image finale")
            }
            Button(action: onSave) { Label("Enregistrer…", systemImage: "square.and.arrow.down") }
                .help("Enregistrer sous… (⌘S)")
                .disabled(doc.exportProgress != nil)
            Button(action: onCopy) { Label("Copier", systemImage: "doc.on.doc") }
                .buttonStyle(.borderedProminent)
                .help(doc.video == nil ? "Copier l'image dans le presse-papiers (⌘C)" : "Exporter et copier la vidéo (⌘C)")
                .disabled(doc.exportProgress != nil)
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
    }
}

/// Réglages de style des annotations : couleur, taille, remplissage. Ceux qui s'affichent sont ceux qui
/// servent, à l'annotation sélectionnée ou, à défaut, à l'outil en main.
struct AnnotationStyleControls: View {
    @ObservedObject var doc: EditorDocument
    /// Petite phrase d'aide pour les outils sans réglage.
    var showsHint = true

    var body: some View {
        let kind = doc.selected?.kind ?? doc.tool
        HStack(spacing: 14) {
            if kind.usesColor {
                ColorRow(doc: doc)
                Divider().frame(height: 22)
            }
            if kind.usesSize {
                if kind.isRegion {
                    Text("Force")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Picker("Taille", selection: sizeBinding) {
                    Text("S").tag(0)
                    Text("M").tag(1)
                    Text("L").tag(2)
                    Text("XL").tag(3)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
                .help(kind.sizeHelp)
            }
            if kind.usesFill {
                Toggle("Remplir", isOn: filledBinding)
                    .toggleStyle(.checkbox)
                    .help(kind == .text ? "Texte dans une bulle colorée" : "Remplissage translucide de la forme")
            }
            if showsHint, let hint = kind.hint {
                Text(hint)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var sizeBinding: Binding<Int> {
        Binding(get: { doc.sizeLevel }, set: { doc.setSize($0) })
    }

    private var filledBinding: Binding<Bool> {
        Binding(get: { doc.filled }, set: { doc.setFilled($0) })
    }
}

struct ColorRow: View {
    @ObservedObject var doc: EditorDocument
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        HStack(spacing: 7) {
            ForEach(RGBA.annotationPalette.indices, id: \.self) { index in
                ColorDot(color: RGBA.annotationPalette[index], isOn: doc.color == RGBA.annotationPalette[index]) {
                    doc.setColor(RGBA.annotationPalette[index])
                }
            }
            // Couleurs perso déjà utilisées (clic droit pour en oublier une).
            ForEach(settings.customColors, id: \.hexString) { color in
                ColorDot(color: color, isOn: doc.color.hexString == color.hexString) {
                    doc.setColor(color)
                }
                .help("Couleur perso \(color.hexString)")
                .contextMenu {
                    Button("Oublier cette couleur") { settings.forgetColor(color) }
                }
            }
            ColorPicker("Couleur personnalisée", selection: customBinding, supportsOpacity: false)
                .labelsHidden()
                .help("Autre couleur : elle rejoindra les pastilles dès que tu t'en sers")
        }
    }

    private var customBinding: Binding<CGColor> {
        Binding(get: { doc.color.cgColor }, set: { doc.setColor(RGBA(cgColor: $0)) })
    }
}

struct ColorDot: View {
    let color: RGBA
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color.swiftUIColor)
                .frame(width: 18, height: 18)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                .overlay(
                    Circle()
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .padding(-4)
                        .opacity(isOn ? 1 : 0)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Barre d'outils verticale

struct ToolStrip: View {
    @ObservedObject var doc: EditorDocument

    private let groups: [[Tool]] = [
        [.select],
        [.rectangle, .roundedRect, .ellipse, .arrow, .text],
        [.focus, .blur, .pixelate, .redact],
        [.step, .pen, .highlighter]
    ]

    var body: some View {
        VStack(spacing: 4) {
            // Les outils défilent si la fenêtre est trop basse : sans cela, la colonne imposait sa
            // hauteur à toute la fenêtre, et la barre du haut passait sous le titre.
            ScrollView(.vertical, showsIndicators: false) {
                tools
            }
            StripButton(symbol: "trash", help: "Effacer toutes les annotations (annulable avec ⌘Z)", isOn: false) {
                doc.clearAll()
            }
            .disabled(doc.annotations.isEmpty)
        }
        .padding(.vertical, 10)
        .frame(width: EditorView.toolStripWidth)
    }

    private var tools: some View {
        VStack(spacing: 4) {
            ForEach(groups.indices, id: \.self) { groupIndex in
                if groupIndex > 0 {
                    Divider()
                        .frame(width: 28)
                        .padding(.vertical, 4)
                }
                ForEach(groups[groupIndex]) { tool in
                    StripButton(symbol: tool.symbol, help: "\(tool.label) (\(tool.key.uppercased()))", isOn: doc.tool == tool) {
                        doc.tool = tool
                    }
                }
                if groupIndex == 0 {
                    StripButton(symbol: "crop", help: "Recadrer à la souris (K)", isOn: doc.isCropping) {
                        doc.beginCropping()
                    }
                }
            }
        }
        .frame(width: EditorView.toolStripWidth)
    }
}

/// Bouton de la barre verticale : un symbole, mis en valeur quand il est actif.
struct StripButton: View {
    let symbol: String
    let help: String
    let isOn: Bool
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 36, height: 34)
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .opacity(isEnabled ? 1 : 0.35)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isOn ? Color.accentColor : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Panneau de droite : fond, cadre, format

struct InspectorView: View {
    @ObservedObject var doc: EditorDocument

    var body: some View {
        if let state = doc.recording {
            // Enregistrement : trois onglets plutôt qu'une longue colonne à faire défiler.
            RecordingInspector(doc: doc, state: state)
        } else {
            ScrollView {
                FrameInspector(doc: doc)
                    .padding(16)
            }
        }
    }
}

/// Fond, cadre, recadrage, format : les réglages communs aux images, aux vidéos et aux enregistrements.
struct FrameInspector: View {
    @ObservedObject var doc: EditorDocument
    @ObservedObject private var backgrounds = BackgroundLibrary.shared
    // Les images et les vidéos ont chacune leurs préréglages : le menu ne montre que ceux du document.
    @ObservedObject private var imagePresets = StylePresetStore.images
    @ObservedObject private var videoPresets = StylePresetStore.videos

    private var presets: StylePresetStore {
        doc.styleKind == .image ? imagePresets : videoPresets
    }

    private let columns = Array(repeating: GridItem(.fixed(40), spacing: 8), count: 5)

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            presetSection
            backgroundSection
            frameSection
            cropSection
            formatSection
            infoFooter
        }
    }

    // MARK: Préréglages de style

    /// Préréglage qui correspond exactement au cadre en cours, s'il y en a un.
    private var currentPreset: StylePreset? {
        let style = doc.style
        return presets.presets.first { $0.style == style }
    }

    private var presetSection: some View {
        InspectorSection("Style") {
            Menu {
                ForEach(presets.presets) { preset in
                    Button(preset.name) { doc.applyPreset(preset) }
                }
                if !presets.presets.isEmpty { Divider() }
                Button("Enregistrer le style actuel…") { savePreset() }
                Button("Importer un préréglage…") { importPreset() }
                if !presets.presets.isEmpty {
                    Menu("Exporter pour un collègue") {
                        ForEach(presets.presets) { preset in
                            Button(preset.name) { exportPreset(preset) }
                        }
                    }
                    Menu("Supprimer") {
                        ForEach(presets.presets) { preset in
                            Button(preset.name, role: .destructive) { presets.remove(preset.id) }
                        }
                    }
                }
            } label: {
                Label(currentPreset?.name ?? "Préréglages", systemImage: "paintpalette")
            }
            .help(doc.styleKind == .image
                  ? "Préréglages des captures (les vidéos ont les leurs). Un préréglage retient le fond, la marge, les coins, l'ombre, le format et tes couleurs perso. Exporte-le pour que toute l'équipe ait le même rendu."
                  : "Préréglages des vidéos (les captures ont les leurs). Un préréglage retient le fond, la marge, les coins, l'ombre, le format et tes couleurs perso. Exporte-le pour que toute l'équipe ait le même rendu.")
        }
    }

    private func savePreset() {
        let alert = NSAlert()
        alert.messageText = "Enregistrer le style actuel"
        alert.informativeText = "Le fond, la marge, les coins, l'ombre, le format et tes couleurs perso seront retenus sous ce nom."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "Nom du préréglage"
        field.stringValue = currentPreset?.name ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Enregistrer")
        alert.addButton(withTitle: "Annuler")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        presets.save(name: name, style: doc.style, palette: AppSettings.shared.customColors)
        doc.showToast("Style « \(name) » enregistré")
    }

    private func importPreset() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [StylePresetStore.fileType, .json]
        panel.allowsMultipleSelection = false
        panel.message = "Choisis un préréglage de style Cliché (.\(StylePresetStore.fileExtension))"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let preset = try presets.importData(try Data(contentsOf: url))
            doc.applyPreset(preset)
            doc.showToast("Style « \(preset.name) » importé")
        } catch {
            doc.showToast(error.localizedDescription, kind: .warning)
        }
    }

    private func exportPreset(_ preset: StylePreset) {
        guard let data = presets.exportData(for: preset) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [StylePresetStore.fileType]
        panel.nameFieldStringValue = "\(preset.name).\(StylePresetStore.fileExtension)"
        panel.message = "Envoie ce fichier à tes collègues : ils l'importent depuis le même menu."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            doc.showToast("Préréglage exporté")
        } catch {
            doc.showToast(error.localizedDescription, kind: .warning)
        }
    }

    private var backgroundSection: some View {
        InspectorSection("Fond") {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                BackgroundSwatch(background: .transparent, picture: nil, isOn: doc.background == .transparent) {
                    setBackground(.transparent)
                }
                ForEach(GradientPreset.all.indices, id: \.self) { index in
                    BackgroundSwatch(background: .gradient(index), picture: nil, isOn: doc.background == .gradient(index)) {
                        setBackground(.gradient(index))
                    }
                }
                // Identifiés par leur couleur : avec leur rang (0, 1, 2), ils portaient les mêmes
                // identifiants que les trois premiers dégradés, et la grille ne les affichait pas.
                ForEach(RGBA.backgroundSolids, id: \.hexString) { color in
                    BackgroundSwatch(background: .solid(color), picture: nil, isOn: doc.background == .solid(color)) {
                        setBackground(.solid(color))
                    }
                }
                // Images de fond perso : gardées d'une capture à l'autre.
                ForEach(backgrounds.items) { item in
                    BackgroundSwatch(background: .image, picture: item.thumbnail,
                                     isOn: doc.background == .image && doc.backgroundImageID == item.id) {
                        doc.setBackgroundImage(id: item.id)
                    }
                    .contextMenu {
                        Button("Retirer cette image") { removeBackground(item.id) }
                    }
                }
            }
            HStack(spacing: 10) {
                ColorPicker("Couleur", selection: solidBinding, supportsOpacity: false)
                    .fixedSize()
                Spacer()
                Button(action: chooseBackgroundImage) {
                    Label("Image…", systemImage: "photo")
                }
            }
            .font(.callout)
        }
    }

    private var frameSection: some View {
        InspectorSection("Cadre") {
            SliderRow(title: "Marge", value: styleBinding(\.padding, key: "marge"), range: 0...200) { "\(Int($0)) pt" }
            SliderRow(title: "Coins arrondis", value: styleBinding(\.cornerRadius, key: "coins"), range: 0...48) { "\(Int($0)) pt" }
            SliderRow(title: "Ombre", value: styleBinding(\.shadow, key: "ombre"), range: 0...1) { "\(Int(($0 * 100).rounded())) %" }
        }
    }

    private var cropSection: some View {
        let w = doc.sourceImage.width
        let h = doc.sourceImage.height
        return InspectorSection("Recadrage") {
            Button {
                beginCropping()
            } label: {
                Label("Recadrer à la souris", systemImage: "crop")
                    .frame(maxWidth: .infinity)
            }
            .help("Tirer les bords directement sur l'image (touche K)")
            Button {
                doc.autoCrop()
            } label: {
                Label("Retirer les bordures", systemImage: "wand.and.stars")
                    .frame(maxWidth: .infinity)
            }
            .help("Détecte et retire les bandes noires ou les marges unies autour de l'image")
            // Marges retirées de chaque côté, au pixel près.
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    CropField(title: "Haut", value: cropBinding(\.top), limit: h)
                    CropField(title: "Bas", value: cropBinding(\.bottom), limit: h)
                }
                GridRow {
                    CropField(title: "Gauche", value: cropBinding(\.left), limit: w)
                    CropField(title: "Droite", value: cropBinding(\.right), limit: w)
                }
            }
            if !doc.cropInsets.isZero {
                Button("Retirer le recadrage") { doc.setCrop(.zero) }
                    .buttonStyle(.link)
                    .font(.callout)
            }
        }
    }

    /// Pour un enregistrement, on recadre sur l'image de la tête de lecture.
    private func beginCropping() {
        if let state = doc.recording {
            if state.isPlaying { state.togglePlay() }
            doc.seek(to: state.timeline.sourceTime(output: state.currentTime))
        }
        doc.beginCropping()
    }

    private func cropBinding(_ edge: WritableKeyPath<CropInsets, Int>) -> Binding<Int> {
        Binding(
            get: { doc.cropInsets[keyPath: edge] },
            set: { value in
                var insets = doc.cropInsets
                insets[keyPath: edge] = max(0, value)
                doc.setCrop(insets)
            }
        )
    }

    private var formatSection: some View {
        InspectorSection("Format") {
            Picker("Format", selection: aspectBinding) {
                ForEach(AspectPreset.allCases) { preset in
                    Text(preset.label).tag(preset)
                }
            }
            .labelsHidden()
        }
    }

    private var infoFooter: some View {
        let layout = doc.layout()
        return VStack(alignment: .leading, spacing: 3) {
            Text("Source : \(doc.sourceImage.width) × \(doc.sourceImage.height) px")
            if !doc.cropInsets.isZero {
                Text("Après recadrage : \(doc.image.width) × \(doc.image.height) px")
            }
            if doc.video != nil {
                let longSide = max(layout.size.width, layout.size.height)
                let shortSide = min(layout.size.width, layout.size.height)
                let k = min(1, 3840 / longSide, 2160 / shortSide)
                Text("Vidéo exportée : jusqu'à \(Int(layout.size.width * k / 2) * 2) × \(Int(layout.size.height * k / 2) * 2) px")
                if let state = doc.recording {
                    RecordingDurationLabel(state: state)
                }
                if doc.background == .transparent {
                    Text("En vidéo, le fond transparent devient noir.")
                        .foregroundStyle(.orange)
                }
            } else {
                Text("Export : \(Int(layout.size.width)) × \(Int(layout.size.height)) px")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var solidBinding: Binding<CGColor> {
        Binding(
            get: {
                if case .solid(let color) = doc.background { return color.cgColor }
                return CGColor(gray: 1, alpha: 1)
            },
            set: { setBackground(.solid(RGBA(cgColor: $0))) }
        )
    }

    // Les réglages du cadre passent par `updateStyle` : ils sont annulables avec ⌘Z.

    private func setBackground(_ background: Background) {
        doc.updateStyle("fond") { $0.background = background }
    }

    private func styleBinding(_ keyPath: WritableKeyPath<FrameStyle, Double>, key: String) -> Binding<Double> {
        Binding(
            get: { doc.style[keyPath: keyPath] },
            set: { value in doc.updateStyle(key) { $0[keyPath: keyPath] = value } }
        )
    }

    private var aspectBinding: Binding<AspectPreset> {
        Binding(
            get: { doc.aspect },
            set: { value in doc.updateStyle("format") { $0.aspect = value } }
        )
    }

    private func chooseBackgroundImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Choisis une image de fond"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // L'image est copiée dans la bibliothèque : elle reste proposée pour les captures suivantes.
        if let id = backgrounds.add(fileAt: url) {
            doc.setBackgroundImage(id: id)
        } else {
            doc.showToast("Cette image n'a pas pu être lue", kind: .warning)
        }
    }

    private func removeBackground(_ id: String) {
        if doc.background == .image, doc.backgroundImageID == id {
            setBackground(.gradient(0))
        }
        backgrounds.remove(id)
    }
}

/// Marge retirée d'un côté, en pixels : un champ à saisir et deux flèches.
struct CropField: View {
    let title: String
    @Binding var value: Int
    /// Dimension de l'image dans ce sens : la marge ne peut pas la dépasser.
    let limit: Int

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)
            TextField(title, value: $value, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .multilineTextAlignment(.trailing)
                .frame(width: 46)
            Stepper(title, value: $value, in: 0...max(limit, 0))
                .labelsHidden()
                .controlSize(.small)
        }
        .help("\(title) : pixels retirés de ce côté")
    }
}

struct InspectorSection<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            Slider(value: $value, in: range)
                .controlSize(.small)
        }
    }
}

struct BackgroundSwatch: View {
    let background: Background
    let picture: CGImage?
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            swatchFill
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2.5)
                        .padding(-4)
                        .opacity(isOn ? 1 : 0)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText)
    }

    @ViewBuilder
    private var swatchFill: some View {
        switch background {
        case .transparent:
            CheckerView()
        case .gradient(let index):
            LinearGradient(colors: GradientPreset.all[index].colors.map { $0.swiftUIColor },
                           startPoint: .topLeading,
                           endPoint: .bottomTrailing)
        case .solid(let color):
            color.swiftUIColor
        case .image:
            if let picture {
                Image(decorative: picture, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.gray
            }
        }
    }

    private var helpText: String {
        switch background {
        case .transparent: return "Aucun fond (transparent)"
        case .gradient(let index): return GradientPreset.all[index].name
        case .solid(let color): return "Couleur \(color.hexString)"
        case .image: return "Image de fond"
        }
    }
}

struct CheckerView: View {
    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 6
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.96)))
            var y: CGFloat = 0
            var row = 0
            while y < size.height {
                var x: CGFloat = row % 2 == 0 ? 0 : cell
                while x < size.width {
                    context.fill(Path(CGRect(x: x, y: y, width: cell, height: cell)), with: .color(Color(white: 0.82)))
                    x += cell * 2
                }
                y += cell
                row += 1
            }
        }
    }
}
