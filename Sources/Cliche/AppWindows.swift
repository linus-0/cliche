import AppKit
import SwiftUI

/// Fenêtres uniques de l'app (Réglages, accueil, bibliothèque, aide) : une seule de chaque,
/// remise au premier plan si elle est déjà ouverte.
final class AppWindows: NSObject, NSWindowDelegate {
    enum Kind: String {
        case settings, welcome, library, shortcuts
    }

    private var windows: [Kind: NSWindow] = [:]
    /// Appelé quand une fenêtre s'ouvre ou se ferme (l'app montre son icône dans le Dock tant qu'il y en a une).
    var onChange: (() -> Void)?

    var isEmpty: Bool { windows.isEmpty }

    func isOpen(_ kind: Kind) -> Bool {
        windows[kind] != nil
    }

    func show<Content: View>(_ kind: Kind, title: String, size: NSSize, resizable: Bool = false,
                             @ViewBuilder content: () -> Content) {
        if let window = windows[kind] {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if resizable { style.insert(.resizable) }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style,
                              backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(kind.rawValue)
        let hosting = NSHostingView(rootView: content())
        window.contentView = hosting
        if resizable {
            // Fenêtre redimensionnable : SwiftUI n'impose que la taille minimale du contenu.
            hosting.sizingOptions = [.minSize]
            window.setContentSize(size)
        } else {
            // Fenêtre fixe : elle prend la taille du contenu, et la suit s'il change de hauteur.
            let fitting = hosting.fittingSize
            window.setContentSize(fitting.width > 10 && fitting.height > 10 ? fitting : size)
        }
        window.center()
        window.delegate = self
        windows[kind] = window
        onChange?()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close(_ kind: Kind) {
        windows[kind]?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let kind = window.identifier.flatMap({ Kind(rawValue: $0.rawValue) }) else { return }
        windows[kind] = nil
        // Différé : on est encore dans la fermeture de la fenêtre.
        DispatchQueue.main.async { self.onChange?() }
    }
}
