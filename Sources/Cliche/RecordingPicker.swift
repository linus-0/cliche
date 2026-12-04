import AppKit
import AVFoundation
import SwiftUI

// Lancement d'un enregistrement d'écran : une petite barre flottante propose « Écran entier », « Fenêtre »,
// « Zone » ou « Page web », et ce qu'on enregistre en plus (micro, son du Mac, caméra).
// « Zone » ouvre une sélection à la souris, qu'on peut ajuster avant de lancer ; « Fenêtre » fait choisir
// une fenêtre d'un clic. Les repères d'écran sont décrits dans RecordingOverlays.swift (`RecordingScreenSpace`).

// MARK: - Point d'entrée

@MainActor
enum RecordingPicker {
    private static var session: PickerSession?

    /// Affiche la barre de choix. `completion` est appelé une seule fois : le choix, ou nil si l'utilisateur annule.
    /// Si une barre est déjà affichée, elle est d'abord fermée (son completion reçoit nil).
    /// - Parameter mode: mode déjà choisi (menu de l'icône › Enregistrer ▸) : pas de barre, on passe
    ///   directement au tracé de la zone ou au choix de la fenêtre, avec le micro, le son du Mac et la caméra
    ///   retenus la dernière fois. nil : la barre demande le mode.
    static func present(settings: AppSettings = .shared, mode: RecordingMode? = nil,
                        completion: @escaping (RecordingChoice?) -> Void) {
        dismiss()
        guard let screen = RecordingScreenSpace.screenUnderMouse() else {
            completion(nil) // aucun écran branché
            return
        }
        let session = PickerSession(screen: screen, settings: settings, completion: completion)
        self.session = session
        session.start(mode: mode)
    }

    static var isPresented: Bool { session != nil }

    /// Ferme la barre (et la sélection en cours) ; `completion` reçoit nil.
    static func dismiss() {
        session?.finish(nil)
    }

    fileprivate static func sessionDidEnd(_ ended: PickerSession) {
        if session === ended { session = nil }
    }
}

// MARK: - Déroulé d'un choix

/// Ce qu'on enregistre : les quatre boutons de la barre, et les éléments du menu de l'icône › Enregistrer ▸.
enum RecordingMode: CaseIterable, Identifiable {
    case display, window, area, webPage

    var id: Self { self }

    var title: String {
        switch self {
        case .display: return "Écran entier"
        case .window: return "Fenêtre"
        case .area: return "Zone"
        case .webPage: return "Page web"
        }
    }

    var symbol: String {
        switch self {
        case .display: return "display"
        case .window: return "macwindow"
        case .area: return "rectangle.dashed"
        case .webPage: return "globe"
        }
    }

    /// Titre dans les menus, calqué sur celui des captures (« Capturer une zone » ↔ « Enregistrer une zone »).
    var menuTitle: String {
        switch self {
        case .display: return "Enregistrer l'écran entier"
        case .window: return "Enregistrer une fenêtre"
        case .area: return "Enregistrer une zone"
        case .webPage: return "Enregistrer la page web"
        }
    }

    var help: String {
        switch self {
        case .display: return "Enregistrer tout cet écran"
        case .window: return "Choisir une fenêtre : elle seule est enregistrée, même si on la déplace"
        case .area: return "Tracer à la souris la zone à enregistrer, puis l'ajuster"
        case .webPage: return "Enregistrer la page du navigateur, sans onglets ni barre d'adresse"
        }
    }
}

/// De l'affichage de la barre jusqu'au choix (ou à l'annulation).
@MainActor
private final class PickerSession {
    /// Écran où la barre est affichée.
    private let screen: NSScreen
    private let settings: AppSettings
    private let options: PickerOptionsModel
    private var completion: ((RecordingChoice?) -> Void)?
    private var bar: RecordingKeyPanel?
    private var areaSelection: AreaSelection?
    private var windowSelection: WindowSelection?
    private var escapeToken: Int?
    private var screenObserver: NSObjectProtocol?
    /// App au premier plan avant la barre : elle retrouve le focus à la fin.
    private var previousApp: NSRunningApplication?
    /// Aperçu de la caméra, tant que la barre est affichée et que la caméra est choisie.
    private var preview: MediaCapture?
    private var bubble: CameraBubble?
    private var previewDevice: String?

    init(screen: NSScreen, settings: AppSettings, completion: @escaping (RecordingChoice?) -> Void) {
        self.screen = screen
        self.settings = settings
        self.options = PickerOptionsModel(settings: settings)
        self.completion = completion
    }

    func start(mode: RecordingMode? = nil) {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = front
        }
        escapeToken = RecordingEscapeKey.begin { [weak self] in self?.finish(nil) }
        // Écran branché, débranché ou déplacé : les cadres ne sont plus valables, on annule.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(nil) }
        }
        options.onCameraChanged = { [weak self] in self?.updateCameraPreview() }
        options.onLayoutChanged = { [weak self] in self?.resizeBar() }
        if let mode {
            // Mode déjà choisi : pas de barre. Écran entier et page web se terminent aussitôt ; la zone et la
            // fenêtre ouvrent leur sélection, avec la pastille de la caméra si elle est retenue.
            choose(mode)
        } else {
            showBar()
        }
        updateCameraPreview()
    }

    private func showBar() {
        let root = PickerBarView(options: options,
                                 settings: settings,
                                 onChoose: { [weak self] mode in self?.choose(mode) },
                                 onClose: { [weak self] in self?.finish(nil) })
        let hosting = FirstMouseHostingView(rootView: root)
        var size = hosting.fittingSize
        if size.width < 1 || size.height < 1 { size = NSSize(width: 470, height: 132) }
        size = NSSize(width: size.width.rounded(.up), height: size.height.rounded(.up))

        // Centrée en bas de l'écran, au-dessus du Dock. Repère Cocoa : y part du bas.
        let area = screen.visibleFrame
        let frame = NSRect(x: (area.midX - size.width / 2).rounded(),
                           y: (area.minY + 56).rounded(),
                           width: size.width,
                           height: size.height)
        let panel = RecordingKeyPanel.make(frame: frame, level: .statusBar)
        panel.hasShadow = true
        panel.onEscape = { [weak self] in self?.finish(nil) }

        let backdrop = RecordingChrome.backdrop(cornerRadius: 18)
        backdrop.frame = NSRect(origin: .zero, size: size)
        hosting.frame = backdrop.bounds
        hosting.autoresizingMask = [.width, .height]
        backdrop.addSubview(hosting)
        panel.contentView = backdrop
        bar = panel

        // App de barre des menus : sans cela, la barre ne reçoit ni le clavier ni le survol.
        NSApp.activate(ignoringOtherApps: true)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 1
        }
    }

    /// Le contenu de la barre a changé de taille (message « macOS refuse l'accès ») : la fenêtre suit,
    /// en gardant son bord bas et son centre.
    private func resizeBar() {
        guard let bar, let hosting = bar.contentView?.subviews.first else { return }
        // Après la mise à jour de l'affichage.
        DispatchQueue.main.async {
            let size = hosting.fittingSize
            guard size.width > 1, size.height > 1 else { return }
            let frame = bar.frame
            let resized = NSRect(x: (frame.midX - size.width / 2).rounded(), y: frame.minY,
                                 width: size.width.rounded(.up), height: size.height.rounded(.up))
            if resized != frame {
                bar.setFrame(resized, display: true)
                bar.invalidateShadow()
            }
        }
    }

    private func closeBar() {
        bar?.onEscape = nil
        bar?.orderOut(nil)
        bar?.close()
        bar = nil
    }

    /// Montre (ou retire) la pastille d'aperçu selon que la caméra est choisie ou non.
    private func updateCameraPreview() {
        let wanted = settings.recordCamera && MediaPermission.isGranted(.video)
        let device = wanted ? MediaDevices.camera(id: settings.cameraID) : nil
        guard device?.uniqueID != previewDevice else { return }
        closeCameraPreview()
        guard let device, completion != nil, let capture = try? MediaCapture(microphone: nil, camera: device) else { return }
        previewDevice = device.uniqueID
        preview = capture
        let bubble = CameraBubble(session: capture.session, on: screen)
        self.bubble = bubble
        bubble.show()
        Task { await capture.start() }
    }

    private func closeCameraPreview() {
        bubble?.close()
        bubble = nil
        preview?.stop()
        preview = nil
        previewDevice = nil
    }

    private func choose(_ mode: RecordingMode) {
        switch mode {
        case .display: finish(.display(screen))
        case .webPage: finish(.webPage)
        case .area: startAreaSelection()
        case .window: startWindowSelection()
        }
    }

    private func startAreaSelection() {
        guard completion != nil, areaSelection == nil else { return }
        closeBar()
        let selection = AreaSelection(
            lastArea: settings.lastRecordingArea,
            onSelect: { [weak self] screen, rect in self?.finish(.area(screen, rect)) },
            onCancel: { [weak self] in self?.finish(nil) }
        )
        areaSelection = selection
        selection.show()
    }

    private func startWindowSelection() {
        guard completion != nil, windowSelection == nil else { return }
        closeBar()
        let selection = WindowSelection(
            onSelect: { [weak self] window in self?.finish(.window(window.id, window.frame)) },
            onCancel: { [weak self] in self?.finish(nil) }
        )
        windowSelection = selection
        selection.show()
    }

    func finish(_ choice: RecordingChoice?) {
        guard let completion else { return }
        self.completion = nil

        closeBar()
        closeCameraPreview()
        areaSelection?.close()
        areaSelection = nil
        windowSelection?.close()
        windowSelection = nil
        RecordingEscapeKey.end(escapeToken)
        escapeToken = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        RecordingPicker.sessionDidEnd(self)

        // On rend le focus à l'app d'avant : sinon le premier clic de l'enregistrement ne servirait
        // qu'à la réveiller.
        if NSApp.isActive, let previousApp, !previousApp.isTerminated {
            previousApp.activate(options: [])
        }
        completion(choice)
    }
}

// MARK: - Micro, son du Mac, caméra

struct MediaDeviceChoice: Identifiable, Equatable {
    let id: String
    let name: String
}

/// Ce qu'on enregistre en plus de l'écran : les bascules de la barre, leurs autorisations et les appareils.
@MainActor
final class PickerOptionsModel: ObservableObject {
    let settings: AppSettings
    @Published private(set) var microphones: [MediaDeviceChoice] = []
    @Published private(set) var cameras: [MediaDeviceChoice] = []
    /// Autorisation refusée par macOS : la barre explique comment l'accorder.
    @Published var denied: Permission? {
        didSet { if denied != oldValue { onLayoutChanged?() } }
    }
    var onCameraChanged: (() -> Void)?
    /// La barre a une ligne de plus ou de moins.
    var onLayoutChanged: (() -> Void)?

    init(settings: AppSettings) {
        self.settings = settings
        microphones = MediaDevices.microphones().map { MediaDeviceChoice(id: $0.uniqueID, name: $0.localizedName) }
        cameras = MediaDevices.cameras().map { MediaDeviceChoice(id: $0.uniqueID, name: $0.localizedName) }
        // Une autorisation retirée depuis la dernière fois : la bascule ne doit pas rester allumée.
        if settings.recordMicrophone, !MediaPermission.isGranted(.audio) { settings.recordMicrophone = false }
        if settings.recordCamera, !MediaPermission.isGranted(.video) { settings.recordCamera = false }
    }

    func toggleSystemAudio() {
        settings.recordSystemAudio.toggle()
    }

    func toggleMicrophone() {
        if settings.recordMicrophone {
            settings.recordMicrophone = false
            return
        }
        Task {
            if await MediaPermission.request(.audio) {
                settings.recordMicrophone = true
                if denied == .microphone { denied = nil }
            } else {
                denied = .microphone
            }
        }
    }

    func toggleCamera() {
        if settings.recordCamera {
            settings.recordCamera = false
            onCameraChanged?()
            return
        }
        Task {
            if await MediaPermission.request(.video) {
                settings.recordCamera = true
                if denied == .camera { denied = nil }
                onCameraChanged?()
            } else {
                denied = .camera
            }
        }
    }

    func chooseMicrophone(_ id: String?) {
        settings.microphoneID = id
    }

    func chooseCamera(_ id: String?) {
        settings.cameraID = id
        onCameraChanged?()
    }
}

// MARK: - Barre de choix

/// Les boutons réagissent dès le premier clic, même si la barre n'est plus la fenêtre active.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct PickerBarView: View {
    @ObservedObject var options: PickerOptionsModel
    @ObservedObject var settings: AppSettings
    let onChoose: (RecordingMode) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(RecordingMode.allCases) { mode in
                    Button { onChoose(mode) } label: {
                        VStack(spacing: 7) {
                            Image(systemName: mode.symbol)
                                .font(.system(size: 22, weight: .regular))
                                .frame(height: 26)
                            Text(mode.title)
                                .font(.system(size: 12, weight: .medium))
                        }
                        .frame(width: 104, height: 68)
                    }
                    .buttonStyle(PickerButtonStyle())
                    .help(mode.help)
                }
                Divider()
                    .frame(height: 40)
                    .padding(.horizontal, 4)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(PickerButtonStyle())
                .help("Fermer (Échap)")
            }
            Divider()
            HStack(spacing: 6) {
                OptionChip(title: "Micro", symbol: settings.recordMicrophone ? "mic.fill" : "mic.slash",
                           isOn: settings.recordMicrophone, hint: "Enregistrer ta voix",
                           onHint: "Ta voix est enregistrée. Clique pour couper le micro.",
                           devices: options.microphones, selected: settings.microphoneID,
                           onToggle: { options.toggleMicrophone() }, onChoose: { options.chooseMicrophone($0) })
                OptionChip(title: "Son du Mac", symbol: settings.recordSystemAudio ? "speaker.wave.2.fill" : "speaker.slash",
                           isOn: settings.recordSystemAudio, hint: "Enregistrer ce qu'on entend dans les haut-parleurs",
                           onHint: "Le son du Mac est enregistré. Clique pour le couper.",
                           devices: [], selected: nil,
                           onToggle: { options.toggleSystemAudio() }, onChoose: { _ in })
                OptionChip(title: "Caméra", symbol: settings.recordCamera ? "video.fill" : "video.slash",
                           isOn: settings.recordCamera, hint: "Te filmer : la pastille se place ensuite au montage",
                           onHint: "La caméra est allumée. Clique pour la couper.",
                           devices: options.cameras, selected: settings.cameraID,
                           onToggle: { options.toggleCamera() }, onChoose: { options.chooseCamera($0) })
            }
            if let denied = options.denied {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(denied == .camera ? "macOS refuse l'accès à la caméra." : "macOS refuse l'accès au micro.")
                        .font(.system(size: 12))
                    Button("Ouvrir les Réglages") {
                        if let url = denied.settingsURL { NSWorkspace.shared.open(url) }
                    }
                    .controlSize(.small)
                }
                .padding(.top, 2)
            }
        }
        .padding(8)
        .fixedSize()
        .focusEffectDisabled()
    }
}

/// Bascule « Micro », « Son du Mac » ou « Caméra », avec le choix de l'appareil s'il y en a plusieurs.
private struct OptionChip: View {
    let title: String
    let symbol: String
    let isOn: Bool
    /// Bulle d'aide quand la bascule est éteinte, et quand elle est allumée.
    let hint: String
    let onHint: String
    let devices: [MediaDeviceChoice]
    let selected: String?
    let onToggle: () -> Void
    let onChoose: (String?) -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 18)
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                }
                .padding(.leading, 10)
                .padding(.trailing, devices.count > 1 ? 4 : 10)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isOn ? onHint : hint)
            if devices.count > 1 {
                Menu {
                    deviceButton("Par défaut du système", id: nil)
                    Divider()
                    ForEach(devices) { device in
                        deviceButton(device.name, id: device.id)
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 18, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .padding(.trailing, 4)
                .help("Choisir l'appareil")
            }
        }
        .foregroundStyle(isOn ? Color.white : Color.primary)
        .background(Capsule().fill(isOn ? Color.accentColor : Color.primary.opacity(0.08)))
    }

    /// Ligne du menu des appareils, cochée si c'est celui en service.
    @ViewBuilder
    private func deviceButton(_ name: String, id: String?) -> some View {
        Button {
            onChoose(id)
        } label: {
            if selected == id {
                Label(name, systemImage: "checkmark")
            } else {
                Text(name)
            }
        }
    }
}

private struct PickerButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PickerButtonBody(configuration: configuration)
    }
}

private struct PickerButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        configuration.label
            .foregroundStyle(.primary)
            .background(shape.fill(Color.primary.opacity(configuration.isPressed ? 0.18 : (isHovered ? 0.09 : 0))))
            .contentShape(shape)
            .onHover { isHovered = $0 }
    }
}

// MARK: - Sélection d'une zone

/// Un voile par écran ; on trace la zone en glissant, puis on l'ajuste avant de lancer l'enregistrement.
@MainActor
private final class AreaSelection {
    private let lastArea: CGRect?
    private let onSelect: (NSScreen, CGRect) -> Void
    private let onCancel: () -> Void
    private var panels: [RecordingKeyPanel] = []
    private var views: [AreaSelectionView] = []

    /// `lastArea` : zone de la dernière fois (coordonnées globales), reproposée si son écran est toujours là.
    init(lastArea: CGRect?, onSelect: @escaping (NSScreen, CGRect) -> Void, onCancel: @escaping () -> Void) {
        self.lastArea = lastArea
        self.onSelect = onSelect
        self.onCancel = onCancel
    }

    func show() {
        let mouse = NSEvent.mouseLocation
        var underMouse: RecordingKeyPanel?
        // La zone de la dernière fois, ramenée dans un écran s'ils ont changé depuis.
        let proposal = lastArea.flatMap { RecordingAreaMemory.proposal(for: $0, screens: NSScreen.screens.map(\.globalFrame)) }
        for (index, screen) in NSScreen.screens.enumerated() {
            // Une fenêtre par écran, posée exactement sur son cadre (repère Cocoa).
            // Juste sous les menus : au-dessus du Dock et de la barre des menus, mais le menu « Taille » et
            // les bulles d'aide s'ouvrent par-dessus le voile.
            let panel = RecordingKeyPanel.make(frame: screen.frame, level: RecordingChrome.veilLevel)
            // Dit explicitement : la fenêtre reçoit aussi les clics dans ses parties transparentes.
            panel.ignoresMouseEvents = false
            panel.onEscape = { [weak self] in self?.onCancel() }
            // La zone de la dernière fois, sur son écran (repère de la vue : coin haut gauche de l'écran).
            var initial: CGRect?
            if let proposal, proposal.screen == index {
                initial = proposal.area.offsetBy(dx: -screen.globalFrame.minX, dy: -screen.globalFrame.minY)
            }
            let view = AreaSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size), screen: screen, initial: initial)
            view.autoresizingMask = [.width, .height]
            view.onSelect = { [weak self] screen, rect in self?.onSelect(screen, rect) }
            view.onCancel = { [weak self] in self?.onCancel() }
            view.onBeginTrace = { [weak self, weak view] in
                // Une seule zone à la fois : tracer sur un écran efface celle des autres.
                self?.views.forEach { if $0 !== view { $0.clearSelection() } }
            }
            panel.contentView = view
            panel.orderFrontRegardless()
            panels.append(panel)
            views.append(view)
            if NSMouseInRect(mouse, screen.frame, false) { underMouse = panel }
        }
        // Le curseur en croix n'est respecté que pour l'app au premier plan.
        NSApp.activate(ignoringOtherApps: true)
        if let key = underMouse ?? panels.first {
            key.makeKey()
            key.makeFirstResponder(key.contentView)
        }
        NSCursor.crosshair.set()
    }

    func close() {
        for panel in panels {
            panel.onEscape = nil
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
        views.removeAll()
        NSCursor.arrow.set()
    }
}

/// La zone enregistrée la dernière fois (`AppSettings.lastRecordingArea`), reproposée à la suivante.
enum RecordingAreaMemory {
    /// Écran (indice dans `screens`, cadres en coordonnées globales) et zone à reproposer ; nil s'il n'y a
    /// pas d'écran ou si la zone ne peut plus faire 64 × 64 points.
    /// La zone qui tient toujours dans un écran est reprise telle quelle. Sinon (écran débranché, définition
    /// plus petite), elle va sur l'écran qu'elle recouvre le plus (le premier si aucun), réduite à sa taille
    /// s'il le faut, et poussée à l'intérieur.
    static func proposal(for area: CGRect, screens: [CGRect],
                         minimumSide: CGFloat = 64) -> (screen: Int, area: CGRect)? {
        guard !screens.isEmpty, area.width >= 1, area.height >= 1 else { return nil }
        if let index = screens.firstIndex(where: { $0.insetBy(dx: -0.5, dy: -0.5).contains(area) }) {
            return (index, area)
        }
        func overlap(_ screen: CGRect) -> CGFloat {
            let common = screen.intersection(area)
            return common.isNull ? 0 : common.width * common.height
        }
        let index = screens.indices.max { overlap(screens[$0]) < overlap(screens[$1]) } ?? 0
        let screen = screens[index]
        let width = min(area.width, screen.width).rounded(.down)
        let height = min(area.height, screen.height).rounded(.down)
        guard width >= minimumSide, height >= minimumSide else { return nil }
        let x = min(max(area.minX, screen.minX), screen.maxX - width).rounded()
        let y = min(max(area.minY, screen.minY), screen.maxY - height).rounded()
        return (index, CGRect(x: x, y: y, width: width, height: height))
    }
}

/// Tailles et proportions proposées pour la zone.
enum AreaPreset: Hashable, Identifiable {
    case size(Int, Int)
    case ratio(Int, Int)
    case wholeScreen

    var id: Self { self }

    static let sizes: [AreaPreset] = [.size(1920, 1080), .size(1280, 720), .size(1080, 1080), .size(1080, 1920)]
    static let ratios: [AreaPreset] = [.ratio(16, 9), .ratio(4, 3), .ratio(1, 1), .ratio(9, 16)]

    var title: String {
        switch self {
        case .size(let width, let height): return "\(width) × \(height)"
        case .ratio(let width, let height): return "\(width):\(height)"
        case .wholeScreen: return "Tout l'écran"
        }
    }

    /// Vrai si la taille tient dans un écran de cette taille (les proportions tiennent toujours).
    func fits(in bounds: CGSize) -> Bool {
        if case .size(let width, let height) = self {
            return CGFloat(width) <= bounds.width && CGFloat(height) <= bounds.height
        }
        return true
    }

    /// La zone `rect` une fois le préréglage appliqué, sans sortir de `bounds`.
    func applied(to rect: CGRect, in bounds: CGSize) -> CGRect {
        switch self {
        case .size(let width, let height):
            return CropMath.resizedAroundCenter(rect, to: CGSize(width: width, height: height), in: bounds)
        case .ratio(let width, let height):
            return CropMath.withAspect(rect, ratio: CGFloat(width) / CGFloat(height), in: bounds)
        case .wholeScreen:
            return CGRect(origin: .zero, size: bounds)
        }
    }
}

@MainActor
private final class AreaBarModel: ObservableObject {
    @Published var size = CGSize.zero
    @Published var bounds = CGSize.zero
}

/// Barre posée près de la zone tracée : sa taille, les préréglages, et les boutons pour lancer ou annuler.
private struct AreaBarView: View {
    @ObservedObject var model: AreaBarModel
    let onPreset: (AreaPreset) -> Void
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text("\(Int(model.size.width)) × \(Int(model.size.height))")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .help("Taille de la zone, en points (sur un écran Retina, la vidéo compte deux fois plus de pixels)")
            Menu("Taille") {
                ForEach(AreaPreset.sizes.filter { $0.fits(in: model.bounds) }) { preset in
                    Button(preset.title) { onPreset(preset) }
                }
                Divider()
                ForEach(AreaPreset.ratios) { preset in
                    Button("Format \(preset.title)") { onPreset(preset) }
                }
                Divider()
                Button(AreaPreset.wholeScreen.title) { onPreset(.wholeScreen) }
            }
            .fixedSize()
            .help("Donner à la zone une taille ou des proportions précises")
            Button("Annuler", action: onCancel)
                .keyboardShortcut(.cancelAction)
            Button("Démarrer", action: onConfirm)
                .keyboardShortcut(.defaultAction)
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .fixedSize()
    }
}

/// Voile sombre d'un écran. La vue est retournée : origine en haut à gauche, y vers le bas.
private final class AreaSelectionView: NSView {
    /// Plus petite zone acceptée, en points.
    static let minimumSide: CGFloat = 64
    /// Distance à laquelle on attrape une poignée, en points.
    private static let handleReach: CGFloat = 9

    private enum Hint {
        case start, tooSmall, adjust

        var text: String {
            switch self {
            case .start: return "Glisse pour tracer la zone à enregistrer · Échap pour annuler"
            case .tooSmall: return "Zone trop petite : il faut au moins 64 × 64 points. Recommence."
            case .adjust: return "Ajuste la zone avec les poignées, ou trace-en une autre · Entrée pour démarrer"
            }
        }
    }

    private enum Drag {
        case none
        case trace(origin: CGPoint)
        case handle(CropMath.Handle, start: CGRect, origin: CGPoint)
        case move(start: CGRect, origin: CGPoint)
    }

    /// Écran recouvert par cette vue : la zone tracée lui est limitée.
    private let screen: NSScreen
    var onSelect: ((NSScreen, CGRect) -> Void)?
    var onCancel: (() -> Void)?
    var onBeginTrace: (() -> Void)?

    /// Zone en cours (repère de la vue) : en train d'être tracée, ou déjà tracée et ajustable.
    private var selection: CGRect?
    private var drag = Drag.none
    private var hint: Hint?
    private let barModel = AreaBarModel()
    private var bar: NSView?

    init(frame: NSRect, screen: NSScreen, initial: CGRect?) {
        self.screen = screen
        super.init(frame: frame)
        if let initial, initial.width >= Self.minimumSide, initial.height >= Self.minimumSide {
            selection = initial
            hint = .adjust
        } else {
            hint = .start
        }
        barModel.bounds = frame.size
        installBar()
        selectionChanged()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func clearSelection() {
        guard selection != nil else { return }
        selection = nil
        drag = .none
        hint = .start
        selectionChanged()
    }

    // MARK: Barre d'actions

    private func installBar() {
        let root = AreaBarView(model: barModel,
                               onPreset: { [weak self] preset in self?.apply(preset) },
                               onCancel: { [weak self] in self?.onCancel?() },
                               onConfirm: { [weak self] in self?.confirm() })
        let hosting = FirstMouseHostingView(rootView: root)
        hosting.isHidden = true
        addSubview(hosting)
        bar = hosting
    }

    /// Vrai une fois la zone tracée (on ne la montre pas comme ajustable pendant le premier tracé).
    private var isAdjustable: Bool {
        guard let selection, isLargeEnough(selection) else { return false }
        if case .trace = drag { return false }
        return true
    }

    private func selectionChanged() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        guard let bar else { return }
        guard let selection, isAdjustable else {
            bar.isHidden = true
            return
        }
        barModel.size = selection.size
        let size = bar.fittingSize
        // Sous la zone ; sinon au-dessus ; sinon à l'intérieur, en bas.
        var y = selection.maxY + 10
        if y + size.height > bounds.maxY - 6 { y = selection.minY - size.height - 10 }
        if y < bounds.minY + 6 { y = selection.maxY - size.height - 10 }
        let x = min(max(selection.midX - size.width / 2, bounds.minX + 6), bounds.maxX - size.width - 6)
        bar.frame = CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        bar.isHidden = false
    }

    private func apply(_ preset: AreaPreset) {
        guard let selection else { return }
        self.selection = rounded(preset.applied(to: selection, in: bounds.size))
        selectionChanged()
    }

    private func confirm() {
        guard let selection else { return }
        let region = globalRegion(for: selection)
        guard isLargeEnough(region) else {
            hint = .tooSmall
            needsDisplay = true
            return
        }
        onSelect?(screen, region)
    }

    // MARK: Repères

    /// Position de la souris dans la vue, ramenée dans l'écran et arrondie au point entier.
    private func location(of event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(point.x.rounded(), bounds.minX), bounds.maxX),
                       y: min(max(point.y.rounded(), bounds.minY), bounds.maxY))
    }

    /// Rectangle de la vue → coordonnées globales, en points entiers, limité à cet écran.
    /// Trajet : vue (y vers le bas) → fenêtre → écran, repère Cocoa (y vers le haut) → global (y vers le bas).
    private func globalRegion(for rect: CGRect) -> CGRect {
        guard let window else { return .zero }
        let cocoa = window.convertToScreen(convert(rect, to: nil))
        let global = RecordingScreenSpace.globalRect(fromCocoa: cocoa)
        return RecordingScreenSpace.snapped(global, within: screen.globalFrame)
    }

    private func isLargeEnough(_ region: CGRect) -> Bool {
        region.width >= Self.minimumSide && region.height >= Self.minimumSide
    }

    private func rounded(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(), width: rect.width.rounded(), height: rect.height.rounded())
    }

    // MARK: Souris

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        let point = location(of: event)
        // Un clic sur la barre d'actions, à côté de ses boutons, ne doit pas effacer la zone.
        if let bar, !bar.isHidden, bar.frame.contains(point) { return }
        if let selection, isAdjustable {
            if let handle = CropMath.handle(at: point, on: selection, reach: Self.handleReach) {
                drag = .handle(handle, start: selection, origin: point)
                return
            }
            if selection.contains(point) {
                if event.clickCount >= 2 {
                    confirm()
                    return
                }
                drag = .move(start: selection, origin: point)
                return
            }
        }
        // En dehors de la zone : on en trace une nouvelle.
        onBeginTrace?()
        drag = .trace(origin: point)
        selection = CGRect(origin: point, size: .zero)
        hint = nil
        selectionChanged()
    }

    override func mouseDragged(with event: NSEvent) {
        // La souris peut passer sur un autre écran : `location(of:)` garde le point dans celui-ci.
        let point = location(of: event)
        switch drag {
        case .none:
            return
        case .trace(let origin):
            selection = CGRect(from: origin, to: point)
        case .handle(let handle, let start, let origin):
            let delta = CGSize(width: point.x - origin.x, height: point.y - origin.y)
            selection = rounded(CropMath.resized(start, handle: handle, by: delta, in: bounds.size,
                                                 keepingAspect: event.modifierFlags.contains(.shift),
                                                 minimumSide: Self.minimumSide))
        case .move(let start, let origin):
            let delta = CGSize(width: point.x - origin.x, height: point.y - origin.y)
            selection = rounded(CropMath.moved(start, by: delta, in: bounds.size))
        }
        selectionChanged()
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            drag = .none
            selectionChanged()
        }
        guard case .trace(let origin) = drag else { return }
        let traced = CGRect(from: origin, to: location(of: event))
        if isLargeEnough(globalRegion(for: traced)) {
            selection = rounded(traced)
            hint = nil
        } else {
            // Simple clic : on redonne la consigne. Tracé trop petit : on le dit.
            selection = nil
            hint = traced.width < 4 && traced.height < 4 ? .start : .tooSmall
        }
    }

    // MARK: Clavier

    /// Entrée lance l'enregistrement, les flèches déplacent la zone d'un point (dix avec Majuscule).
    /// Les autres touches sont ignorées, sans le « bip » d'une touche refusée.
    override func keyDown(with event: NSEvent) {
        guard let selection, isAdjustable else { return }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 36, 76: // Entrée, Entrée du pavé numérique
            confirm()
        case 123: nudge(selection, dx: -step, dy: 0)
        case 124: nudge(selection, dx: step, dy: 0)
        case 126: nudge(selection, dx: 0, dy: -step)
        case 125: nudge(selection, dx: 0, dy: step)
        default: break
        }
    }

    private func nudge(_ rect: CGRect, dx: CGFloat, dy: CGFloat) {
        selection = CropMath.moved(rect, by: CGSize(width: dx, height: dy), in: bounds.size)
        selectionChanged()
    }

    // MARK: Curseurs

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.activeAlways, .inVisibleRect, .cursorUpdate, .mouseEnteredAndExited, .mouseMoved],
                                       owner: self,
                                       userInfo: nil))
    }

    private func cursor(at point: CGPoint) -> NSCursor {
        guard let selection, isAdjustable else { return .crosshair }
        if let handle = CropMath.handle(at: point, on: selection, reach: Self.handleReach) {
            switch handle {
            case .left, .right: return .resizeLeftRight
            case .top, .bottom: return .resizeUpDown
            default: return .crosshair
            }
        }
        return selection.contains(point) ? .openHand : .crosshair
    }

    private func updateCursor(with event: NSEvent) {
        cursor(at: convert(event.locationInWindow, from: nil)).set()
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor(with: event) }
    override func mouseEntered(with event: NSEvent) { updateCursor(with: event) }
    override func mouseMoved(with event: NSEvent) { updateCursor(with: event) }

    // MARK: Dessin

    override func draw(_ dirtyRect: NSRect) {
        // Voile sombre, découpé autour de la zone.
        let veil = NSBezierPath(rect: bounds)
        if let selection, !selection.isEmpty {
            veil.appendRect(selection)
            veil.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.4).setFill()
        veil.fill()

        if let selection, !selection.isEmpty {
            // Presque invisible, mais pas tout à fait transparent : la fenêtre garde les clics ici.
            NSColor.white.withAlphaComponent(0.01).setFill()
            selection.fill()

            // Liseré d'un point, juste à l'extérieur de la zone.
            let border = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1
            NSColor.white.setStroke()
            border.stroke()

            if isAdjustable {
                drawHandles(on: selection)
            } else {
                drawSizeLabel(for: selection)
            }
        }
        if let hint, !(hint == .adjust && !isAdjustable) {
            drawHint(hint.text)
        }
    }

    private func drawHandles(on selection: CGRect) {
        for handle in CropMath.Handle.allCases {
            let center = CropMath.position(of: handle, on: selection)
            let square = CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8)
            let path = NSBezierPath(roundedRect: square, xRadius: 2, yRadius: 2)
            NSColor.white.setFill()
            path.fill()
            NSColor.black.withAlphaComponent(0.55).setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }

    /// Dimensions de la zone pendant le tracé, sous son coin bas droit (ou dedans s'il n'y a pas la place).
    private func drawSizeLabel(for selection: CGRect) {
        let region = globalRegion(for: selection)
        let text = "\(Int(region.width)) × \(Int(region.height))"
        let color = isLargeEnough(region) ? NSColor.black.withAlphaComponent(0.75) : NSColor.systemOrange
        let size = pillSize(for: text, font: Self.labelFont)

        var origin = CGPoint(x: selection.maxX - size.width, y: selection.maxY + 8)
        if origin.y + size.height > bounds.maxY - 4 {
            origin.y = selection.maxY - size.height - 8
        }
        origin.x = min(max(origin.x, bounds.minX + 4), bounds.maxX - size.width - 4)
        origin.y = max(origin.y, bounds.minY + 4)
        drawPill(text, font: Self.labelFont, in: CGRect(origin: origin, size: size), radius: 6, background: color)
    }

    private func drawHint(_ text: String) {
        let size = pillSize(for: text, font: Self.hintFont)
        let origin = CGPoint(x: (bounds.midX - size.width / 2).rounded(), y: (bounds.height * 0.1).rounded())
        drawPill(text, font: Self.hintFont, in: CGRect(origin: origin, size: size), radius: size.height / 2,
                 background: NSColor.black.withAlphaComponent(0.7))
    }

    private static let labelFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    private static let hintFont = NSFont.systemFont(ofSize: 13, weight: .medium)

    private func pillSize(for text: String, font: NSFont) -> CGSize {
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        return CGSize(width: (textSize.width + 20).rounded(.up), height: (textSize.height + 10).rounded(.up))
    }

    private func drawPill(_ text: String, font: NSFont, in rect: CGRect, radius: CGFloat, background: NSColor) {
        background.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let textSize = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2),
                                withAttributes: attributes)
    }
}

// MARK: - Choix d'une fenêtre

/// Une fenêtre visible à l'écran, telle que macOS la décrit.
struct ScreenWindow: Equatable {
    let id: CGWindowID
    /// Cadre en coordonnées globales (origine en haut à gauche de l'écran principal).
    let frame: CGRect
    /// Nom de l'app à laquelle elle appartient.
    let owner: String
}

enum WindowFinder {
    /// Plus petite fenêtre qu'on propose d'enregistrer, en points.
    static let minimumSide: CGFloat = 64

    /// Les fenêtres ordinaires visibles, de la plus en avant à la plus en arrière, sans celles de Cliché.
    static func visibleWindows() -> [ScreenWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return windows(from: list, excludingProcess: ProcessInfo.processInfo.processIdentifier)
    }

    /// Tri des descriptions données par macOS : on ne garde que les vraies fenêtres (pas les menus, le Dock,
    /// les fenêtres invisibles ou minuscules), et pas celles du processus `excluded`.
    static func windows(from list: [[String: Any]], excludingProcess excluded: pid_t) -> [ScreenWindow] {
        list.compactMap { entry in
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let pid = entry[kCGWindowOwnerPID as String] as? Int, pid_t(pid) != excluded,
                  let number = entry[kCGWindowNumber as String] as? Int,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width >= minimumSide, frame.height >= minimumSide else { return nil }
            return ScreenWindow(id: CGWindowID(number), frame: frame,
                                owner: entry[kCGWindowOwnerName as String] as? String ?? "")
        }
    }

    /// La fenêtre la plus en avant sous le point `point` (coordonnées globales).
    static func window(at point: CGPoint, in windows: [ScreenWindow]) -> ScreenWindow? {
        windows.first { $0.frame.contains(point) }
    }

    /// Cadre actuel de la fenêtre n° `id` (elle a pu être déplacée) ; nil si elle n'existe plus.
    static func frame(of id: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let bounds = list.first?[kCGWindowBounds as String] as? [String: Any] else { return nil }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }
}

/// Un voile par écran ; la fenêtre survolée est mise en évidence, un clic la choisit.
@MainActor
private final class WindowSelection {
    private let onSelect: (ScreenWindow) -> Void
    private let onCancel: () -> Void
    private var panels: [RecordingKeyPanel] = []

    init(onSelect: @escaping (ScreenWindow) -> Void, onCancel: @escaping () -> Void) {
        self.onSelect = onSelect
        self.onCancel = onCancel
    }

    func show() {
        let mouse = NSEvent.mouseLocation
        var underMouse: RecordingKeyPanel?
        for screen in NSScreen.screens {
            let panel = RecordingKeyPanel.make(frame: screen.frame, level: RecordingChrome.veilLevel)
            panel.ignoresMouseEvents = false
            panel.acceptsMouseMovedEvents = true
            panel.onEscape = { [weak self] in self?.onCancel() }
            let view = WindowSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size), screen: screen)
            view.autoresizingMask = [.width, .height]
            view.onSelect = { [weak self] window in self?.onSelect(window) }
            panel.contentView = view
            panel.orderFrontRegardless()
            panels.append(panel)
            if NSMouseInRect(mouse, screen.frame, false) { underMouse = panel }
        }
        NSApp.activate(ignoringOtherApps: true)
        if let key = underMouse ?? panels.first {
            key.makeKey()
            key.makeFirstResponder(key.contentView)
        }
        NSCursor.pointingHand.set()
    }

    func close() {
        for panel in panels {
            panel.onEscape = nil
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
        NSCursor.arrow.set()
    }
}

/// Voile d'un écran pour le choix d'une fenêtre. Vue retournée : origine en haut à gauche.
private final class WindowSelectionView: NSView {
    private let screen: NSScreen
    var onSelect: ((ScreenWindow) -> Void)?
    /// Les fenêtres visibles, relevées à l'ouverture (les voiles de Cliché n'en font pas partie).
    private let windows: [ScreenWindow]
    private var highlighted: ScreenWindow?

    init(frame: NSRect, screen: NSScreen) {
        self.screen = screen
        self.windows = WindowFinder.visibleWindows()
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    /// Position de la souris en coordonnées globales.
    private var globalMouse: CGPoint {
        let mouse = NSEvent.mouseLocation
        return CGPoint(x: mouse.x, y: RecordingScreenSpace.primaryHeight - mouse.y)
    }

    private func refresh() {
        let found = WindowFinder.window(at: globalMouse, in: windows)
        if found != highlighted {
            highlighted = found
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate],
                                       owner: self,
                                       userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.pointingHand.set()
        refresh()
    }

    override func mouseEntered(with event: NSEvent) {
        NSCursor.pointingHand.set()
        refresh()
    }

    override func mouseExited(with event: NSEvent) {
        refresh()
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.pointingHand.set()
    }

    override func mouseDown(with event: NSEvent) {
        refresh()
        if let highlighted { onSelect?(highlighted) }
    }

    override func draw(_ dirtyRect: NSRect) {
        // La fenêtre survolée, dans le repère de la vue (coin haut gauche de l'écran), limitée à cet écran.
        var hole: CGRect?
        if let highlighted {
            let local = highlighted.frame.offsetBy(dx: -screen.globalFrame.minX, dy: -screen.globalFrame.minY)
            let visible = local.intersection(bounds)
            if !visible.isNull, visible.width > 1, visible.height > 1 { hole = visible }
        }
        let veil = NSBezierPath(rect: bounds)
        if let hole {
            veil.appendRect(hole)
            veil.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.4).setFill()
        veil.fill()

        if let hole, let highlighted {
            NSColor.white.withAlphaComponent(0.01).setFill()
            hole.fill()
            let border = NSBezierPath(rect: hole.insetBy(dx: 1.5, dy: 1.5))
            border.lineWidth = 3
            NSColor.controlAccentColor.setStroke()
            border.stroke()
            let size = "\(Int(highlighted.frame.width)) × \(Int(highlighted.frame.height))"
            let label = highlighted.owner.isEmpty ? size : "\(highlighted.owner) · \(size)"
            drawPill(label, at: CGPoint(x: hole.midX, y: hole.midY))
        } else {
            drawPill("Clique sur la fenêtre à enregistrer · Échap pour annuler",
                     at: CGPoint(x: bounds.midX, y: bounds.height * 0.1))
        }
    }

    private func drawPill(_ text: String, at center: CGPoint) {
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let size = CGSize(width: (textSize.width + 24).rounded(.up), height: (textSize.height + 12).rounded(.up))
        let rect = CGRect(x: (center.x - size.width / 2).rounded(), y: (center.y - size.height / 2).rounded(),
                          width: size.width, height: size.height)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: rect, xRadius: size.height / 2, yRadius: size.height / 2).fill()
        (text as NSString).draw(at: CGPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2),
                                withAttributes: attributes)
    }
}
