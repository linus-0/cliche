import AppKit
import Carbon
import SwiftUI

// Fenêtres affichées autour d'un enregistrement d'écran : compte à rebours avant le départ et
// cadre autour de la zone enregistrée. On y trouve aussi les outils partagés avec la barre de
// choix (RecordingPicker.swift) : conversion de repères, touche Échap, fenêtres flottantes.

// MARK: - Repères d'écran

/// Conversions entre les deux repères d'écran utilisés par macOS.
///
/// - Repère Cocoa (`NSScreen.frame`, `NSWindow.frame`, `NSEvent.mouseLocation`) : origine en BAS à
///   gauche de l'écran principal, y vers le HAUT.
/// - Coordonnées globales (`CGDisplayBounds`, `CGWindow`, `RecordingChoice`, `RecordingTarget`) :
///   origine en HAUT à gauche de l'écran principal, y vers le BAS.
///
/// Les deux repères sont en points et partagent le même axe x : seul y change. L'« écran principal »
/// est `NSScreen.screens[0]` (celui dont le cadre Cocoa commence en 0, 0), pas `NSScreen.main`
/// (qui est l'écran de la fenêtre active).
@MainActor
enum RecordingScreenSpace {
    /// Hauteur de l'écran principal : c'est elle qui relie les deux repères.
    static var primaryHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
    }

    /// Retourne un rectangle d'un repère à l'autre (la même formule sert dans les deux sens).
    ///
    /// Pour un point, `yGlobal = hauteurPrincipale − yCocoa`. Pour un rectangle, l'origine change de
    /// coin : en Cocoa c'est le coin bas gauche, en global le coin haut gauche. Le haut du rectangle
    /// vaut `maxY` en Cocoa, donc `yGlobal = hauteurPrincipale − maxY` ; la taille ne change pas.
    ///
    /// Exemple, écran principal de 982 points de haut et écran externe de 1080 points posé au-dessus :
    /// le cadre Cocoa de l'écran externe commence à y = 982, son cadre global à y = 982 − (982 + 1080) = −1080.
    nonisolated static func flipped(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        let r = rect.standardized
        return CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// Rectangle Cocoa (cadre de fenêtre, d'écran…) → coordonnées globales.
    static func globalRect(fromCocoa rect: CGRect) -> CGRect {
        flipped(rect, primaryHeight: primaryHeight)
    }

    /// Rectangle en coordonnées globales → repère Cocoa (pour placer une fenêtre).
    static func cocoaRect(fromGlobal rect: CGRect) -> CGRect {
        flipped(rect, primaryHeight: primaryHeight)
    }

    /// Arrondit un rectangle à des points entiers et le limite à `screenFrame` (même repère que `rect`).
    /// Le résultat peut être vide si le rectangle est en dehors de l'écran.
    nonisolated static func snapped(_ rect: CGRect, within screenFrame: CGRect) -> CGRect {
        let r = rect.standardized
        // Bords de l'écran ramenés vers l'intérieur s'ils n'étaient pas entiers (ils le sont en pratique).
        let left = screenFrame.minX.rounded(.up)
        let top = screenFrame.minY.rounded(.up)
        let right = screenFrame.maxX.rounded(.down)
        let bottom = screenFrame.maxY.rounded(.down)
        let x0 = min(max(r.minX.rounded(), left), right)
        let x1 = min(max(r.maxX.rounded(), left), right)
        let y0 = min(max(r.minY.rounded(), top), bottom)
        let y1 = min(max(r.maxY.rounded(), top), bottom)
        return CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }

    /// Écran où se trouve la souris (à défaut, celui de la fenêtre active, puis l'écran principal).
    static func screenUnderMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
    }
}

// MARK: - Touche Échap

private let escapeHotKeySignature: OSType = 0x434C_4553 // 'CLES'
/// Loin des numéros de `HotKeyCenter`, qui partent de 1.
private let escapeHotKeyNumber: UInt32 = 0xE5C0_0001

/// Capte la touche Échap partout sur le Mac tant qu'une interface de lancement est affichée
/// (barre de choix, sélection de zone, compte à rebours), même si Cliché n'a pas le focus.
///
/// Même API Carbon que `HotKeyCenter` (aucune autorisation nécessaire), mais le raccourci n'est
/// enregistré que le temps de l'affichage : le reste du temps, Échap reste aux autres apps.
@MainActor
enum RecordingEscapeKey {
    private static var actions: [(token: Int, action: () -> Void)] = []
    private static var nextToken = 1
    private static var hotKeyRef: EventHotKeyRef?
    private static var eventHandlerRef: EventHandlerRef?

    /// Commence à capter Échap. Renvoie un jeton à rendre à `end`, ou nil si macOS refuse le
    /// raccourci : il faut alors que la fenêtre soit « key » pour recevoir la touche elle-même.
    /// Si plusieurs interfaces sont affichées, c'est la dernière arrivée qui reçoit la touche.
    static func begin(_ action: @escaping () -> Void) -> Int? {
        guard installHandlerIfNeeded(), registerHotKeyIfNeeded() else { return nil }
        let token = nextToken
        nextToken += 1
        actions.append((token, action))
        return token
    }

    static func end(_ token: Int?) {
        guard let token else { return }
        actions.removeAll { $0.token == token }
        if actions.isEmpty, let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    fileprivate static func fire() {
        actions.last?.action()
    }

    private static func registerHotKeyIfNeeded() -> Bool {
        if hotKeyRef != nil { return true }
        let hotKeyID = EventHotKeyID(signature: escapeHotKeySignature, id: escapeHotKeyNumber)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(kVK_Escape), 0, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        hotKeyRef = ref
        return true
    }

    /// Le gestionnaire installé en dernier est appelé en premier : celui-ci passe donc avant celui de
    /// `HotKeyCenter`, et lui laisse (« non géré ») tous les raccourcis qui ne sont pas le sien.
    private static func installHandlerIfNeeded() -> Bool {
        if eventHandlerRef != nil { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event,
                                           EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID),
                                           nil,
                                           MemoryLayout<EventHotKeyID>.size,
                                           nil,
                                           &hotKeyID)
            guard status == noErr,
                  hotKeyID.signature == escapeHotKeySignature,
                  hotKeyID.id == escapeHotKeyNumber else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async { RecordingEscapeKey.fire() }
            return noErr
        }, 1, &spec, nil, &eventHandlerRef)
        return status == noErr && eventHandlerRef != nil
    }
}

// MARK: - Fenêtres flottantes

/// Fenêtre flottante sans bord ni fond, qui peut recevoir le clavier sans que Cliché passe au premier plan.
final class RecordingKeyPanel: NSPanel {
    /// Appelé quand la fenêtre est « key » et reçoit Échap (filet de sécurité de `RecordingEscapeKey`).
    var onEscape: (() -> Void)?

    // Une fenêtre sans bord refuse le clavier par défaut.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, Int(event.keyCode) == kVK_Escape, let onEscape {
            onEscape()
            return
        }
        super.sendEvent(event)
    }

    /// `frame` : repère Cocoa.
    static func make(frame: NSRect, level: NSWindow.Level) -> RecordingKeyPanel {
        // Pas de variante avec `screen:` : elle interpréterait `frame` par rapport à cet écran.
        let panel = RecordingKeyPanel(contentRect: frame,
                                      styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered,
                                      defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = level
        // Un NSPanel se cache par défaut quand l'app n'est plus au premier plan.
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isMovable = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setFrame(frame, display: false)
        return panel
    }
}

@MainActor
enum RecordingChrome {
    /// Niveau des voiles de sélection (zone, fenêtre) : au-dessus de tout, sauf des menus et des bulles d'aide.
    static let veilLevel = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)

    /// Fond translucide aux coins arrondis, qui floute ce qui se trouve derrière la fenêtre.
    static func backdrop(cornerRadius: CGFloat, dark: Bool = false) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.maskImage = roundedMask(radius: cornerRadius)
        if dark { view.appearance = NSAppearance(named: .vibrantDark) }
        return view
    }

    /// Masque étirable : les coins gardent leur rayon quelle que soit la taille de la vue.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

// MARK: - Compte à rebours

@MainActor
enum RecordingCountdown {
    private static var current: CountdownSession?

    /// Affiche 3, 2, 1 sur cet écran puis appelle completion(true). Échap annule : completion(false).
    /// Avec seconds == 0 : completion(true) tout de suite.
    /// Un compte à rebours déjà en cours est annulé (son completion reçoit false).
    static func run(on screen: NSScreen, seconds: Int, completion: @escaping (_ finished: Bool) -> Void) {
        current?.finish(false)
        guard seconds > 0 else {
            completion(true)
            return
        }
        let session = CountdownSession(screen: screen, seconds: seconds, completion: completion)
        current = session
        session.start()
    }

    fileprivate static func sessionDidEnd(_ session: CountdownSession) {
        if current === session { current = nil }
    }
}

@MainActor
private final class CountdownModel: ObservableObject {
    @Published var value: Int

    init(value: Int) {
        self.value = value
    }
}

private struct CountdownView: View {
    @ObservedObject var model: CountdownModel

    var body: some View {
        ZStack {
            Text("\(model.value)")
                .font(.system(size: 92, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .id(model.value)
                .transition(.asymmetric(insertion: .scale(scale: 1.4).combined(with: .opacity),
                                        removal: .scale(scale: 0.6).combined(with: .opacity)))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.3), value: model.value)
    }
}

@MainActor
private final class CountdownSession {
    private static let side: CGFloat = 168

    private let panel: RecordingKeyPanel
    private let model: CountdownModel
    private let seconds: Int
    private var completion: ((Bool) -> Void)?
    private var escapeToken: Int?
    private var ticking: Task<Void, Never>?

    init(screen: NSScreen, seconds: Int, completion: @escaping (Bool) -> Void) {
        // Centre de l'écran, directement dans le repère Cocoa (celui des cadres de fenêtre).
        let area = screen.frame
        let frame = NSRect(x: (area.midX - Self.side / 2).rounded(),
                           y: (area.midY - Self.side / 2).rounded(),
                           width: Self.side,
                           height: Self.side)
        let panel = RecordingKeyPanel.make(frame: frame, level: .screenSaver)
        panel.ignoresMouseEvents = true
        // Par précaution : la pastille n'apparaît pas dans une capture qui démarrerait trop tôt.
        panel.sharingType = .none

        let model = CountdownModel(value: seconds)
        let backdrop = RecordingChrome.backdrop(cornerRadius: 40, dark: true)
        backdrop.frame = NSRect(origin: .zero, size: frame.size)
        let hosting = NSHostingView(rootView: CountdownView(model: model))
        hosting.sizingOptions = []
        hosting.frame = backdrop.bounds
        hosting.autoresizingMask = [.width, .height]
        backdrop.addSubview(hosting)
        panel.contentView = backdrop

        self.panel = panel
        self.model = model
        self.seconds = seconds
        self.completion = completion
    }

    func start() {
        panel.onEscape = { [weak self] in self?.finish(false) }
        escapeToken = RecordingEscapeKey.begin { [weak self] in self?.finish(false) }

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        // Échap est normalement captée partout : la pastille ne prend alors le clavier à personne.
        // Sinon, elle doit être « key » pour recevoir la touche (sans faire passer Cliché au premier plan).
        if escapeToken == nil { panel.makeKey() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 1
        }

        ticking = Task { @MainActor [weak self] in
            guard let seconds = self?.seconds else { return }
            for remaining in stride(from: seconds, through: 1, by: -1) {
                self?.model.value = remaining
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            self?.finish(true)
        }
    }

    func finish(_ finished: Bool) {
        guard let completion else { return }
        self.completion = nil
        ticking?.cancel()
        ticking = nil
        RecordingEscapeKey.end(escapeToken)
        escapeToken = nil
        panel.onEscape = nil
        panel.orderOut(nil)
        panel.close()
        RecordingCountdown.sessionDidEnd(self)

        if finished {
            // Le temps que la pastille ait vraiment quitté l'écran avant la première image.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { completion(true) }
        } else {
            completion(false)
        }
    }
}

// MARK: - Cadre autour de la zone enregistrée

/// Fin cadre coloré autour de la zone enregistrée, tant que l'enregistrement dure.
/// Il est dessiné à l'extérieur de la zone : il n'apparaît donc pas dans la vidéo.
@MainActor
final class RecordingFrameOverlay {
    /// Épaisseur du liseré, en points.
    static let borderWidth: CGFloat = 2
    /// Dépassement de la fenêtre autour de la zone (au moins l'épaisseur du liseré).
    private static let margin: CGFloat = 4

    private let window: NSWindow

    /// `region` : coordonnées globales.
    init(region: CGRect) {
        // Bords entiers, repoussés vers l'extérieur : le liseré ne mord jamais sur la zone.
        let valid = !region.isNull && !region.isInfinite
        let hole = valid ? region.standardized.integral : .zero
        let frame = RecordingScreenSpace.cocoaRect(fromGlobal: hole).insetBy(dx: -Self.margin, dy: -Self.margin)

        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.canHide = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // Par précaution, la fenêtre est aussi exclue des captures d'écran.
        window.sharingType = .none
        window.contentView = FrameBorderView(frame: NSRect(origin: .zero, size: frame.size),
                                             margin: Self.margin,
                                             borderWidth: Self.borderWidth)
        window.setFrame(frame, display: false)
        self.window = window
    }

    deinit {
        // Filet de sécurité si `close()` a été oublié : une fenêtre affichée resterait à l'écran.
        let window = self.window
        DispatchQueue.main.async { window.close() }
    }

    func show() {
        window.orderFrontRegardless()
    }

    /// La zone enregistrée a bougé (fenêtre déplacée) : le cadre la suit.
    func move(to region: CGRect) {
        guard !region.isNull, !region.isInfinite else { return }
        let frame = RecordingScreenSpace.cocoaRect(fromGlobal: region.standardized.integral)
            .insetBy(dx: -Self.margin, dy: -Self.margin)
        if frame != window.frame { window.setFrame(frame, display: true) }
    }

    /// Cadre orange pendant une pause, rouge quand ça enregistre.
    func setPaused(_ paused: Bool) {
        guard let border = window.contentView as? FrameBorderView, border.isPaused != paused else { return }
        border.isPaused = paused
        border.needsDisplay = true
    }

    func close() {
        window.orderOut(nil)
        window.close()
    }
}

private final class FrameBorderView: NSView {
    private let margin: CGFloat
    private let borderWidth: CGFloat
    var isPaused = false

    init(frame: NSRect, margin: CGFloat, borderWidth: CGFloat) {
        self.margin = margin
        self.borderWidth = borderWidth
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        // La zone enregistrée, au milieu de la vue : rien n'y est dessiné.
        let hole = bounds.insetBy(dx: margin, dy: margin)
        guard hole.width > 0, hole.height > 0 else { return }
        // Bord extérieur arrondi, bord intérieur à angles droits : un liseré arrondi des deux côtés
        // recouvrirait les coins de la zone, et se verrait dans la vidéo.
        let outer = hole.insetBy(dx: -borderWidth, dy: -borderWidth)
        let path = NSBezierPath(roundedRect: outer, xRadius: borderWidth + 1, yRadius: borderWidth + 1)
        path.appendRect(hole)
        path.windingRule = .evenOdd
        (isPaused ? NSColor.systemOrange : NSColor.systemRed).setFill()
        path.fill()
    }
}
