import AppKit

/// Point d'entrée : l'app démarre en mode « barre des menus » (pas d'icône dans le Dock).
/// Elle passe en mode classique tant qu'une fenêtre d'édition est ouverte.
@main
enum ClicheApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
