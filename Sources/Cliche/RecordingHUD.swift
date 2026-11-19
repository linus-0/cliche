import AppKit
import AVFoundation
import SwiftUI

// Ce qu'on voit pendant un enregistrement : le pupitre (temps écoulé, pause, arrêt, recommencer, supprimer)
// et la pastille de la caméra. Ni l'un ni l'autre n'apparaît dans la vidéo.

/// « 0:07 », « 12:34 », « 1:02:03 » : le temps écoulé, à la seconde.
func formatClock(_ seconds: Double) -> String {
    let total = Int(max(0, seconds.isFinite ? seconds : 0))
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let rest = total % 60
    return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
}

// MARK: - Pupitre

@MainActor
final class RecordingHUDModel: ObservableObject {
    /// Durée enregistrée, pauses déduites.
    @Published var elapsed = 0.0
    @Published var isPaused = false
    /// Niveau du micro, de 0 à 1 (nil : pas de micro).
    @Published var microphoneLevel: Float?
    @Published var recordsSystemAudio = false
}

private struct RecordingHUDView: View {
    @ObservedObject var model: RecordingHUDModel
    /// Raccourcis en vigueur, rappelés dans les bulles d'aide (« ⌃⇧6 »).
    let pauseShortcut: String?
    let stopShortcut: String?
    let onTogglePause: () -> Void
    let onStop: () -> Void
    let onRestart: () -> Void
    let onDiscard: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Circle()
                    .fill(model.isPaused ? Color.orange : Color.red)
                    .frame(width: 9, height: 9)
                Text(model.isPaused ? "En pause" : formatClock(model.elapsed))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .frame(minWidth: 58, alignment: .leading)
            }
            .help(model.isPaused ? "En pause à \(formatClock(model.elapsed)) : rien n'est enregistré" : "Durée enregistrée")
            if let level = model.microphoneLevel {
                MicrophoneMeter(level: model.isPaused ? 0 : level)
                    .help("Niveau du micro : la barre doit bouger quand tu parles")
            }
            if model.recordsSystemAudio {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .help("Le son du Mac est enregistré")
            }
            Divider().frame(height: 20)
            Button(action: onTogglePause) {
                Image(systemName: model.isPaused ? "record.circle" : "pause.fill")
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .help((model.isPaused ? "Reprendre l'enregistrement" : "Mettre en pause : ce qui se passe ensuite n'est pas enregistré")
                  + (pauseShortcut.map { " (\($0))" } ?? ""))
            Button(action: onStop) {
                HStack(spacing: 5) {
                    Image(systemName: "stop.fill")
                    Text("Arrêter")
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Capsule().fill(Color.red))
            }
            .help("Arrêter et ouvrir la vidéo dans l'éditeur" + (stopShortcut.map { " (\($0))" } ?? ""))
            Divider().frame(height: 20)
            Button(action: onRestart) {
                Image(systemName: "arrow.counterclockwise")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .help("Recommencer : supprime cette prise et relance le compte à rebours")
            Button(action: onDiscard) {
                Image(systemName: "trash")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .help("Supprimer cet enregistrement")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .fixedSize()
        .focusEffectDisabled()
    }
}

/// Petite barre qui suit le niveau du micro.
private struct MicrophoneMeter: View {
    let level: Float

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "mic.fill")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.15))
                Capsule()
                    .fill(level > 0.92 ? Color.orange : Color.green)
                    .frame(width: max(3, 34 * CGFloat(min(max(level, 0), 1))))
            }
            .frame(width: 34, height: 5)
            .animation(.linear(duration: 0.1), value: level)
        }
    }
}

/// Le pupitre flottant affiché pendant un enregistrement. On peut le déplacer à la souris.
@MainActor
final class RecordingHUD {
    let model = RecordingHUDModel()
    private let panel: RecordingKeyPanel

    /// - Parameters:
    ///   - showsMicrophone: le micro est enregistré (le pupitre montre son niveau).
    ///   - showsSystemAudio: le son du Mac est enregistré.
    init(on screen: NSScreen, showsMicrophone: Bool = false, showsSystemAudio: Bool = false,
         pauseShortcut: String? = nil, stopShortcut: String? = nil,
         onTogglePause: @escaping () -> Void, onStop: @escaping () -> Void,
         onRestart: @escaping () -> Void, onDiscard: @escaping () -> Void) {
        // Avant de mesurer le pupitre : sa largeur dépend de ce qu'il montre.
        model.microphoneLevel = showsMicrophone ? 0 : nil
        model.recordsSystemAudio = showsSystemAudio
        let root = RecordingHUDView(model: model, pauseShortcut: pauseShortcut, stopShortcut: stopShortcut,
                                    onTogglePause: onTogglePause, onStop: onStop,
                                    onRestart: onRestart, onDiscard: onDiscard)
        let hosting = FirstMouseHostingView(rootView: root)
        var content = hosting.fittingSize
        if content.width < 1 || content.height < 1 { content = NSSize(width: 360, height: 42) }
        // Un peu de marge : la largeur change selon ce qui est affiché (niveau du micro, « En pause »).
        content = NSSize(width: (content.width + 46).rounded(.up), height: content.height.rounded(.up))
        // À gauche, une poignée pour déplacer le pupitre.
        let grip = Self.gripWidth
        let size = NSSize(width: content.width + grip, height: content.height)

        // En bas de l'écran, au milieu, au-dessus du Dock. Repère Cocoa : y part du bas.
        let area = screen.visibleFrame
        let frame = NSRect(x: (area.midX - size.width / 2).rounded(), y: (area.minY + 24).rounded(),
                           width: size.width, height: size.height)
        let panel = RecordingKeyPanel.make(frame: frame, level: .statusBar)
        panel.hasShadow = true
        panel.isMovable = true
        panel.isMovableByWindowBackground = true
        // Le pupitre n'apparaît dans aucune capture, quelle que soit la façon d'enregistrer.
        panel.sharingType = .none
        // Cliquer sur un bouton ne doit pas prendre le clavier à l'app qu'on est en train de filmer.
        panel.becomesKeyOnlyIfNeeded = true

        let backdrop = RecordingChrome.backdrop(cornerRadius: 14)
        backdrop.frame = NSRect(origin: .zero, size: size)
        let handle = DragGripView(frame: NSRect(x: 0, y: 0, width: grip, height: size.height))
        handle.autoresizingMask = [.height]
        handle.toolTip = "Glisse pour déplacer"
        backdrop.addSubview(handle)
        hosting.frame = NSRect(x: grip, y: 0, width: content.width, height: size.height)
        hosting.autoresizingMask = [.width, .height]
        backdrop.addSubview(hosting)
        panel.contentView = backdrop
        self.panel = panel
    }

    private static let gripWidth: CGFloat = 22

    func show() {
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }

    func close() {
        panel.orderOut(nil)
        panel.close()
    }
}

/// Poignée du pupitre : six petits points ; on y attrape la fenêtre pour la déplacer.
private final class DragGripView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.secondaryLabelColor.withAlphaComponent(0.7).setFill()
        let spacing: CGFloat = 5
        for column in 0..<2 {
            for row in 0..<3 {
                let x = bounds.midX + 2 + (CGFloat(column) - 0.5) * spacing - 1
                let y = bounds.midY + (CGFloat(row) - 1) * spacing - 1
                NSBezierPath(ovalIn: NSRect(x: x, y: y, width: 2, height: 2)).fill()
            }
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }
}

// MARK: - Pastille de la caméra

/// Pastille ronde qui montre l'image de la caméra, pour se voir pendant l'enregistrement. Elle se déplace
/// à la souris. Elle n'apparaît pas dans la vidéo : la webcam y est posée au montage, là où on veut.
@MainActor
final class CameraBubble {
    static let side: CGFloat = 176

    private let panel: NSPanel

    init(session: AVCaptureSession, on screen: NSScreen) {
        // En bas à gauche de l'écran. Repère Cocoa : y part du bas.
        let area = screen.visibleFrame
        let frame = NSRect(x: area.minX + 28, y: area.minY + 28, width: Self.side, height: Self.side)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isMovableByWindowBackground = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.sharingType = .none
        panel.contentView = CameraBubbleView(frame: NSRect(origin: .zero, size: frame.size), session: session)
        panel.setFrame(frame, display: false)
        self.panel = panel
    }

    func show() {
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }

    func close() {
        panel.orderOut(nil)
        panel.close()
    }
}

private final class CameraBubbleView: NSView {
    private let previewLayer: AVCaptureVideoPreviewLayer

    init(frame: NSRect, session: AVCaptureSession) {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerRadius = min(frame.width, frame.height) / 2
        layer?.masksToBounds = true
        layer?.borderWidth = 2
        layer?.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.frame = bounds
        // Comme dans un miroir : c'est ainsi qu'on a l'habitude de se voir.
        if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        layer?.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var mouseDownCanMoveWindow: Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        layer?.cornerRadius = min(bounds.width, bounds.height) / 2
        CATransaction.commit()
    }
}
