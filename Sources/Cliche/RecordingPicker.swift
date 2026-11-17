import AppKit
import SwiftUI

// Lancement d'un enregistrement d'écran : une petite barre flottante propose « Écran entier »,
// « Zone » ou « Page web ». « Zone » ouvre une sélection à la souris sur tous les écrans.
// Les repères d'écran sont décrits dans RecordingOverlays.swift (`RecordingScreenSpace`).

// MARK: - Point d'entrée

@MainActor
enum RecordingPicker {
    private static var session: PickerSession?

    /// Affiche la barre de choix. `completion` est appelé une seule fois : le choix, ou nil si l'utilisateur annule.
    /// Si une barre est déjà affichée, elle est d'abord fermée (son completion reçoit nil).
    static func present(completion: @escaping (RecordingChoice?) -> Void) {
        dismiss()
        guard let screen = RecordingScreenSpace.screenUnderMouse() else {
            completion(nil) // aucun écran branché
            return
        }
        let session = PickerSession(screen: screen, completion: completion)
        self.session = session
        session.start()
    }

    static var isPresented: Bool { session != nil }

    /// Ferme la barre (et la sélection de zone en cours) ; `completion` reçoit nil.
    static func dismiss() {
        session?.finish(nil)
    }

    fileprivate static func sessionDidEnd(_ ended: PickerSession) {
        if session === ended { session = nil }
    }
}

// MARK: - Déroulé d'un choix

private enum PickerMode: CaseIterable, Identifiable {
    case display, area, webPage

    var id: Self { self }

    var title: String {
        switch self {
        case .display: return "Écran entier"
        case .area: return "Zone"
        case .webPage: return "Page web"
        }
    }

    var symbol: String {
        switch self {
        case .display: return "display"
        case .area: return "rectangle.dashed"
        case .webPage: return "globe"
        }
    }

    var help: String {
        switch self {
        case .display: return "Enregistrer tout cet écran"
        case .area: return "Tracer à la souris la zone à enregistrer"
        case .webPage: return "Enregistrer la page du navigateur, sans onglets ni barre d'adresse"
        }
    }
}

/// De l'affichage de la barre jusqu'au choix (ou à l'annulation).
@MainActor
private final class PickerSession {
    /// Écran où la barre est affichée.
    private let screen: NSScreen
    private var completion: ((RecordingChoice?) -> Void)?
    private var bar: RecordingKeyPanel?
    private var selection: AreaSelection?
    private var escapeToken: Int?
    private var screenObserver: NSObjectProtocol?
    /// App au premier plan avant la barre : elle retrouve le focus à la fin.
    private var previousApp: NSRunningApplication?

    init(screen: NSScreen, completion: @escaping (RecordingChoice?) -> Void) {
        self.screen = screen
        self.completion = completion
    }

    func start() {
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
        showBar()
    }

    private func showBar() {
        let root = PickerBarView(onChoose: { [weak self] mode in self?.choose(mode) },
                                 onClose: { [weak self] in self?.finish(nil) })
        let hosting = FirstMouseHostingView(rootView: root)
        var size = hosting.fittingSize
        if size.width < 1 || size.height < 1 { size = NSSize(width: 392, height: 84) }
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

    private func closeBar() {
        bar?.onEscape = nil
        bar?.orderOut(nil)
        bar?.close()
        bar = nil
    }

    private func choose(_ mode: PickerMode) {
        switch mode {
        case .display: finish(.display(screen))
        case .webPage: finish(.webPage)
        case .area: startAreaSelection()
        }
    }

    private func startAreaSelection() {
        guard completion != nil, selection == nil else { return }
        closeBar()
        let selection = AreaSelection(
            onSelect: { [weak self] screen, rect in self?.finish(.area(screen, rect)) },
            onCancel: { [weak self] in self?.finish(nil) }
        )
        self.selection = selection
        selection.show()
    }

    func finish(_ choice: RecordingChoice?) {
        guard let completion else { return }
        self.completion = nil

        closeBar()
        selection?.close()
        selection = nil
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

// MARK: - Barre de choix

/// Les boutons réagissent dès le premier clic, même si la barre n'est plus la fenêtre active.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct PickerBarView: View {
    let onChoose: (PickerMode) -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(PickerMode.allCases) { mode in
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
        .padding(8)
        .fixedSize()
        .focusEffectDisabled()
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

/// Un voile par écran ; on trace la zone en glissant.
@MainActor
private final class AreaSelection {
    private let onSelect: (NSScreen, CGRect) -> Void
    private let onCancel: () -> Void
    private var panels: [RecordingKeyPanel] = []

    init(onSelect: @escaping (NSScreen, CGRect) -> Void, onCancel: @escaping () -> Void) {
        self.onSelect = onSelect
        self.onCancel = onCancel
    }

    func show() {
        let mouse = NSEvent.mouseLocation
        var underMouse: RecordingKeyPanel?
        for screen in NSScreen.screens {
            // Une fenêtre par écran, posée exactement sur son cadre (repère Cocoa).
            let panel = RecordingKeyPanel.make(frame: screen.frame, level: .screenSaver)
            // Dit explicitement : la fenêtre reçoit aussi les clics dans ses parties transparentes.
            panel.ignoresMouseEvents = false
            panel.onEscape = { [weak self] in self?.onCancel() }
            let view = AreaSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size), screen: screen)
            view.autoresizingMask = [.width, .height]
            view.onSelect = { [weak self] screen, rect in self?.onSelect(screen, rect) }
            panel.contentView = view
            panel.orderFrontRegardless()
            panels.append(panel)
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
        NSCursor.arrow.set()
    }
}

/// Voile sombre d'un écran. La vue est retournée : origine en haut à gauche, y vers le bas.
private final class AreaSelectionView: NSView {
    /// Plus petite zone acceptée, en points.
    static let minimumSide: CGFloat = 64

    private enum Hint {
        case start, tooSmall

        var text: String {
            switch self {
            case .start: return "Glisse pour tracer la zone à enregistrer · Échap pour annuler"
            case .tooSmall: return "Zone trop petite : il faut au moins 64 × 64 points. Recommence."
            }
        }
    }

    /// Écran recouvert par cette vue : la zone tracée lui est limitée.
    private let screen: NSScreen
    var onSelect: ((NSScreen, CGRect) -> Void)?

    /// Point où le tracé a commencé (repère de la vue) ; nil hors d'un tracé.
    private var anchor: CGPoint?
    /// Zone en cours de tracé (repère de la vue).
    private var selection: CGRect?
    private var hint: Hint? = .start

    init(frame: NSRect, screen: NSScreen) {
        self.screen = screen
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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

    // MARK: Souris

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        let point = location(of: event)
        anchor = point
        selection = CGRect(origin: point, size: .zero)
        hint = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        // La souris peut passer sur un autre écran : `location(of:)` garde le point dans celui-ci.
        selection = CGRect(from: anchor, to: location(of: event))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let anchor else { return }
        let traced = CGRect(from: anchor, to: location(of: event))
        self.anchor = nil
        selection = nil

        let region = globalRegion(for: traced)
        if isLargeEnough(region) {
            onSelect?(screen, region)
            return
        }
        // Simple clic : on redonne la consigne. Tracé trop petit : on le dit.
        hint = traced.width < 4 && traced.height < 4 ? .start : .tooSmall
        needsDisplay = true
    }

    // MARK: Curseur en croix

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.activeAlways, .inVisibleRect, .cursorUpdate, .mouseEnteredAndExited, .mouseMoved],
                                       owner: self,
                                       userInfo: nil))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.crosshair.set()
    }

    override func mouseEntered(with event: NSEvent) {
        NSCursor.crosshair.set()
    }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.crosshair.set()
    }

    // MARK: Dessin

    override func draw(_ dirtyRect: NSRect) {
        // Voile sombre, découpé autour de la zone tracée.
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

            drawSizeLabel(for: selection)
        } else if let hint {
            drawHint(hint.text)
        }
    }

    /// Dimensions de la zone, en points, sous son coin bas droit (ou dedans s'il n'y a pas la place).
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
        let origin = CGPoint(x: (bounds.midX - size.width / 2).rounded(), y: (bounds.height * 0.16).rounded())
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
