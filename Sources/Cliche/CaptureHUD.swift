import AppKit
import SwiftUI

/// Capture express : la capture vient d'être mise en forme et copiée sans ouvrir l'éditeur.
/// Une petite fenêtre le dit, en bas à droite de l'écran, et permet de l'ouvrir quand même pour l'annoter.
@MainActor
enum CaptureHUD {
    private static var panel: RecordingKeyPanel?
    /// Change à chaque affichage : la fermeture programmée d'une fenêtre précédente ne ferme pas la nouvelle.
    private static var generation = 0
    static let duration = 5.0

    static func show(image: CGImage, onEdit: @escaping () -> Void) {
        close()
        guard let screen = RecordingScreenSpace.screenUnderMouse() else { return }
        let root = CaptureHUDView(image: image,
                                  onEdit: {
                                      close()
                                      onEdit()
                                  },
                                  onClose: { close() })
        let hosting = FirstMouseHostingView(rootView: root)
        var size = hosting.fittingSize
        if size.width < 10 || size.height < 10 { size = NSSize(width: 320, height: 88) }
        size = NSSize(width: size.width.rounded(.up), height: size.height.rounded(.up))

        // En bas à droite, au-dessus du Dock. Repère Cocoa : y part du bas.
        let area = screen.visibleFrame
        let frame = NSRect(x: (area.maxX - size.width - 20).rounded(), y: (area.minY + 20).rounded(),
                           width: size.width, height: size.height)
        let panel = RecordingKeyPanel.make(frame: frame, level: .statusBar)
        panel.hasShadow = true
        let backdrop = RecordingChrome.backdrop(cornerRadius: 14)
        backdrop.frame = NSRect(origin: .zero, size: size)
        hosting.frame = backdrop.bounds
        hosting.autoresizingMask = [.width, .height]
        backdrop.addSubview(hosting)
        panel.contentView = backdrop
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 1
        }
        self.panel = panel

        generation += 1
        let current = generation
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration))
            if generation == current { close() }
        }
    }

    static func close() {
        generation += 1
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }
}

private struct CaptureHUDView: View {
    let image: CGImage
    let onEdit: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFit()
                .frame(width: 92, height: 60)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                Label("Copiée dans le presse-papiers", systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Button("Modifier", action: onEdit)
                        .help("Ouvrir cette capture dans l'éditeur pour l'annoter")
                    Button("Fermer", action: onClose)
                        .buttonStyle(.borderless)
                }
            }
        }
        .padding(12)
        .fixedSize()
    }
}
