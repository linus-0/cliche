import SwiftUI

// Réglages de montage d'un enregistrement, affichés dans la colonne de droite sous des onglets :
// zooms (réglages généraux et zoom sélectionné), curseur de la souris, cadre, et — si l'enregistrement
// en a — le son et la webcam.

// MARK: - Onglets

enum RecordingInspectorTab: String, CaseIterable, Identifiable {
    case zooms, cursor, frame, media

    var id: String { rawValue }

    var title: String {
        switch self {
        case .zooms: return "Zooms"
        case .cursor: return "Curseur"
        case .frame: return "Cadre"
        case .media: return "Médias"
        }
    }

    /// Les onglets utiles pour une vidéo : celui du curseur seulement si la souris a été suivie
    /// (enregistrement de Cliché), le dernier seulement s'il y a du son ou une webcam.
    static func available(hasCursor: Bool = true, hasSound: Bool, hasCamera: Bool) -> [RecordingInspectorTab] {
        allCases.filter { tab in
            switch tab {
            case .cursor: return hasCursor
            case .media: return hasSound || hasCamera
            default: return true
            }
        }
    }

    /// Nom du dernier onglet, selon ce que l'enregistrement contient.
    static func mediaTitle(hasSound: Bool, hasCamera: Bool) -> String {
        if hasSound && hasCamera { return "Médias" }
        return hasCamera ? "Caméra" : "Son"
    }
}

/// Colonne de droite de l'éditeur d'un enregistrement.
struct RecordingInspector: View {
    @ObservedObject var doc: EditorDocument
    @ObservedObject var state: RecordingEditorState
    /// L'onglet ouvert est retenu d'un enregistrement à l'autre.
    @AppStorage("inspector.recordingTab") private var storedTab = RecordingInspectorTab.zooms.rawValue

    var body: some View {
        let hasSound = !doc.soundtracks.isEmpty
        let hasCamera = doc.camera != nil
        let tabs = RecordingInspectorTab.available(hasCursor: state.hasCursor, hasSound: hasSound, hasCamera: hasCamera)
        // L'onglet retenu peut ne pas exister pour cet enregistrement (pas de son ni de webcam).
        let stored = RecordingInspectorTab(rawValue: storedTab) ?? .zooms
        let tab = tabs.contains(stored) ? stored : .zooms
        let selection = Binding(get: { tab.rawValue }, set: { storedTab = $0 })
        VStack(spacing: 0) {
            // Quatre onglets en toutes lettres ne tiennent pas dans les 268 points de la colonne, même en
            // petit : on passe alors à des onglets de largeur égale, plutôt que de déborder des deux côtés.
            ViewThatFits(in: .horizontal) {
                tabPicker(tabs, selection: selection, hasSound: hasSound, hasCamera: hasCamera)
                tabPicker(tabs, selection: selection, hasSound: hasSound, hasCamera: hasCamera)
                    .controlSize(.small)
                InspectorTabStrip(tabs: tabs, selection: selection) { title(of: $0, hasSound: hasSound, hasCamera: hasCamera) }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch tab {
                    case .zooms: ZoomInspectorSection(state: state, doc: doc)
                    case .cursor: CursorInspectorSection(state: state)
                    case .frame: FrameInspector(doc: doc)
                    case .media: MediaInspectorSection(doc: doc, state: state)
                    }
                }
                .padding(16)
            }
        }
        // Sélectionner un zoom dans la ligne de temps montre ses réglages.
        .onChange(of: state.selectedSegmentID) { _, selected in
            if selected != nil { storedTab = RecordingInspectorTab.zooms.rawValue }
        }
    }

    private func title(of tab: RecordingInspectorTab, hasSound: Bool, hasCamera: Bool) -> String {
        tab == .media ? RecordingInspectorTab.mediaTitle(hasSound: hasSound, hasCamera: hasCamera) : tab.title
    }

    private func tabPicker(_ tabs: [RecordingInspectorTab], selection: Binding<String>,
                           hasSound: Bool, hasCamera: Bool) -> some View {
        Picker("Réglages", selection: selection) {
            ForEach(tabs) { tab in
                Text(title(of: tab, hasSound: hasSound, hasCamera: hasCamera))
                    .tag(tab.rawValue)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

/// Onglets de largeur égale, qui se partagent toute la largeur disponible (le sélecteur segmenté du
/// système, lui, prend la largeur de ses libellés et déborde quand il y en a quatre).
private struct InspectorTabStrip: View {
    let tabs: [RecordingInspectorTab]
    @Binding var selection: String
    let title: (RecordingInspectorTab) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs) { tab in
                let isOn = tab.rawValue == selection
                Button {
                    selection = tab.rawValue
                } label: {
                    Text(title(tab))
                        .font(.callout.weight(isOn ? .medium : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(isOn ? Color.primary.opacity(0.13) : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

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

// MARK: - Son et webcam

/// Volume des bandes son et pastille de la webcam.
struct MediaInspectorSection: View {
    @ObservedObject var doc: EditorDocument
    @ObservedObject var state: RecordingEditorState

    @State private var undo = RecordingUndoGrouping()

    var body: some View {
        let hasMicrophone = doc.hasSoundtrack(AudioTrackKind.microphone)
        let hasSystem = doc.hasSoundtrack(AudioTrackKind.system)
        let hasVideoSound = doc.hasSoundtrack(AudioTrackKind.video)
        if hasMicrophone || hasSystem || hasVideoSound {
            InspectorSection("Son") {
                if hasVideoSound {
                    VolumeRow(title: "Son de la vidéo", symbol: "speaker.wave.2.fill", value: volume(\.videoVolume, key: "son-video"))
                }
                if hasMicrophone {
                    VolumeRow(title: "Micro", symbol: "mic.fill", value: volume(\.microphoneVolume, key: "micro"))
                }
                if hasSystem {
                    VolumeRow(title: "Son du Mac", symbol: "speaker.wave.2.fill", value: volume(\.systemVolume, key: "son-du-mac"))
                }
                Text("À 0 %, la bande son n'est pas dans la vidéo exportée.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if doc.camera != nil {
            let hidden = !state.edit.camera.visible
            InspectorSection("Caméra") {
                SwitchRow(title: "Afficher la caméra", isOn: toggle(\.visible))
                Group {
                    HStack(alignment: .center) {
                        Text("Position")
                            .font(.callout)
                        Spacer()
                        CornerPicker(corner: state.edit.camera.corner) { corner in
                            guard corner != state.edit.camera.corner else { return }
                            state.registerUndo()
                            state.edit.camera.corner = corner
                        }
                    }
                    Picker("Forme", selection: shapeBinding) {
                        ForEach(CameraSettings.Shape.allCases) { shape in
                            Text(shape.title).tag(shape)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    SliderRow(title: "Taille", value: sizeBinding,
                              range: CameraSettings.sizeRange) { RecordingUIFormat.percent($0) }
                    SwitchRow(title: "Effet miroir", isOn: toggle(\.mirrored))
                }
                .dimmed(hidden)
            }
        }
    }

    private func volume(_ keyPath: WritableKeyPath<AudioSettings, Double>, key: String) -> Binding<Double> {
        Binding(
            get: { state.edit.audio[keyPath: keyPath] },
            set: { value in
                guard value != state.edit.audio[keyPath: keyPath] else { return }
                undo.change(key, in: state) {
                    state.edit.audio[keyPath: keyPath] = value
                }
            }
        )
    }

    private func toggle(_ keyPath: WritableKeyPath<CameraSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { state.edit.camera[keyPath: keyPath] },
            set: { value in
                guard value != state.edit.camera[keyPath: keyPath] else { return }
                state.registerUndo()
                state.edit.camera[keyPath: keyPath] = value
            }
        )
    }

    private var shapeBinding: Binding<CameraSettings.Shape> {
        Binding(
            get: { state.edit.camera.shape },
            set: { value in
                guard value != state.edit.camera.shape else { return }
                state.registerUndo()
                state.edit.camera.shape = value
            }
        )
    }

    private var sizeBinding: Binding<Double> {
        Binding(
            get: { state.edit.camera.size },
            set: { value in
                guard value != state.edit.camera.size else { return }
                undo.change("taille-camera", in: state) {
                    state.edit.camera.size = value
                }
            }
        )
    }
}

/// Volume d'une bande son : un curseur de 0 à 150 %, et un bouton pour la couper ou la remettre.
private struct VolumeRow: View {
    let title: String
    let symbol: String
    @Binding var value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button {
                    value = value > 0.001 ? 0 : 1
                } label: {
                    Image(systemName: value > 0.001 ? symbol : "speaker.slash.fill")
                        .frame(width: 18)
                }
                .buttonStyle(.borderless)
                .help(value > 0.001 ? "Couper cette bande son" : "Remettre cette bande son")
                Text(title)
                Spacer()
                Text(RecordingUIFormat.percent(value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            Slider(value: $value, in: 0...1.5)
                .controlSize(.small)
        }
    }
}

/// Choix du coin où poser la pastille de la webcam : quatre cases, disposées comme sur la vidéo.
private struct CornerPicker: View {
    let corner: CameraSettings.Corner
    let onChoose: (CameraSettings.Corner) -> Void

    private static let rows: [[CameraSettings.Corner]] = [[.topLeft, .topRight], [.bottomLeft, .bottomRight]]

    var body: some View {
        VStack(spacing: 3) {
            ForEach(Self.rows, id: \.self) { row in
                HStack(spacing: 3) {
                    ForEach(row) { choice in
                        Button {
                            onChoose(choice)
                        } label: {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(choice == corner ? Color.accentColor : Color.primary.opacity(0.14))
                                .frame(width: 30, height: 20)
                        }
                        .buttonStyle(.plain)
                        .help(choice.title)
                    }
                }
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
    }
}

// MARK: - Zooms

struct ZoomInspectorSection: View {
    @ObservedObject var state: RecordingEditorState
    @ObservedObject var doc: EditorDocument

    @State private var undo = RecordingUndoGrouping()

    init(state: RecordingEditorState, doc: EditorDocument) {
        _state = ObservedObject(wrappedValue: state)
        _doc = ObservedObject(wrappedValue: doc)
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
            ZoomTargetPicker(doc: doc, state: state, segment: segment, undo: undo)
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

// MARK: - Cible d'un zoom

/// Mini-carte pour choisir où pointe un zoom : une image de la vidéo, et le cadre de ce que le zoom
/// montrera. On glisse le cadre (ou on clique) pour viser un autre endroit.
struct ZoomTargetPicker: View {
    @ObservedObject var doc: EditorDocument
    @ObservedObject var state: RecordingEditorState
    let segment: ZoomSegment
    let undo: RecordingUndoGrouping

    /// Image de la vidéo au milieu du zoom, limitée à la zone gardée par le recadrage.
    @State private var frame: CGImage?

    private struct FrameKey: Equatable {
        var id: UUID
        var crop: CropInsets
    }

    var body: some View {
        let crop = doc.cropRect
        let aspect = crop.width > 0 && crop.height > 0 ? crop.width / crop.height : 1.6
        VStack(alignment: .leading, spacing: 6) {
            Text("Cible")
                .font(.callout)
            GeometryReader { geo in
                let size = geo.size
                ZStack(alignment: .topLeading) {
                    if let frame {
                        Image(decorative: frame, scale: 1)
                            .resizable()
                            .frame(width: size.width, height: size.height)
                    } else {
                        Color.primary.opacity(0.08)
                    }
                    targetFrame(in: size)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in setCenter(value.location, in: size) }
                )
            }
            .aspectRatio(aspect, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
            )
            .help("Glisse le cadre pour choisir l'endroit que ce zoom montre")
            Text(segment.followsCursor
                 ? "Glisse le cadre pour fixer ce zoom sur un endroit précis : il ne suivra plus la souris."
                 : "Ce zoom reste sur cet endroit. Glisse le cadre pour en viser un autre.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: FrameKey(id: segment.id, crop: doc.cropInsets)) {
            await loadFrame()
        }
    }

    /// Centre du zoom, en position normalisée dans la zone visible (après recadrage).
    private var visibleCenter: CGPoint {
        let source = doc.sourceSize
        let crop = doc.cropRect
        guard source.width > 0, source.height > 0, crop.width > 0, crop.height > 0 else {
            return CGPoint(x: 0.5, y: 0.5)
        }
        let x = (segment.centerX * Double(source.width) - Double(crop.minX)) / Double(crop.width)
        let y = (segment.centerY * Double(source.height) - Double(crop.minY)) / Double(crop.height)
        return CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
    }

    /// Ce que le zoom montre : un cadre de côté 1/force, gardé à l'intérieur de l'image comme le fait la caméra.
    private func targetFrame(in size: CGSize) -> some View {
        let side = 1 / max(segment.scale, 1)
        let center = visibleCenter
        let x = min(max(Double(center.x) - side / 2, 0), 1 - side)
        let y = min(max(Double(center.y) - side / 2, 0), 1 - side)
        let rect = CGRect(x: x * Double(size.width), y: y * Double(size.height),
                          width: side * Double(size.width), height: side * Double(size.height))
        return ZStack(alignment: .topLeading) {
            // Tout ce que le zoom laisse hors champ est assombri.
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                path.addRect(rect)
            }
            .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
            Rectangle()
                .strokeBorder(Color.white, lineWidth: 1.5)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
        }
        .allowsHitTesting(false)
    }

    private func setCenter(_ location: CGPoint, in size: CGSize) {
        let source = doc.sourceSize
        let crop = doc.cropRect
        guard size.width > 0, size.height > 0, source.width > 0, source.height > 0 else { return }
        let visibleX = min(max(Double(location.x / size.width), 0), 1)
        let visibleY = min(max(Double(location.y / size.height), 0), 1)
        // Position dans la zone visible → position dans toute la zone enregistrée.
        let x = (Double(crop.minX) + visibleX * Double(crop.width)) / Double(source.width)
        let y = (Double(crop.minY) + visibleY * Double(crop.height)) / Double(source.height)
        undo.change("cible-\(segment.id.uuidString)", in: state) {
            state.setZoomCenter(segment.id, x: x, y: y)
        }
    }

    private func loadFrame() async {
        guard let video = doc.video else { return }
        let image = await video.frame(at: (segment.start + segment.end) / 2)
        let crop = doc.cropRect
        if let image, crop.width >= 1, crop.height >= 1,
           image.width == Int(doc.sourceSize.width), image.height == Int(doc.sourceSize.height) {
            frame = image.cropping(to: crop) ?? image
        } else {
            frame = image
        }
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
