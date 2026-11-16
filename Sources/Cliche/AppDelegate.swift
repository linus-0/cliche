import AppKit
import Carbon
import ServiceManagement
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var editors: [EditorWindowController] = []
    private weak var launchAtLoginItem: NSMenuItem?
    private var isCapturing = false

    private enum Keys {
        static let welcomeShown = "app.welcomeShown"
        static let askedScreenPermission = "app.askedScreenPermission"
    }

    // MARK: - Cycle de vie

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
        setupStatusItem()
        registerHotKeys()
        DispatchQueue.main.async { self.showWelcomeIfNeeded() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { statusItem?.button?.performClick(nil) }
        return true
    }

    /// Image glissée sur l'icône de l'app ou « Ouvrir avec… ».
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { openFile(url) }
    }

    // MARK: - Barre des menus

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Cliché")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Cliché — captures d'écran"
        }

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(menuItem("Capturer une zone", #selector(captureArea(_:)), key: "1", symbol: "rectangle.dashed"))
        menu.addItem(menuItem("Capturer une fenêtre", #selector(captureWindow(_:)), key: "2", symbol: "macwindow"))
        menu.addItem(menuItem("Capturer l'écran entier", #selector(captureScreen(_:)), key: "3", symbol: "display"))
        menu.addItem(.separator())
        menu.addItem(menuItem("Ouvrir une image ou une vidéo…", #selector(openImage(_:)), symbol: "photo.on.rectangle"))
        menu.addItem(menuItem("Image du presse-papiers", #selector(pasteFromClipboard(_:)), symbol: "doc.on.clipboard"))
        menu.addItem(.separator())
        let login = menuItem("Ouvrir à la connexion", #selector(toggleLaunchAtLogin(_:)))
        menu.addItem(login)
        launchAtLoginItem = login
        menu.addItem(menuItem("Autoriser l'enregistrement de l'écran…", #selector(openPrivacySettings(_:))))
        menu.addItem(.separator())
        menu.addItem(menuItem("À propos de Cliché", #selector(showAbout(_:))))
        menu.addItem(menuItem("Quitter Cliché", #selector(quit(_:)), key: "q", modifiers: [.command]))
        item.menu = menu
        statusItem = item
    }

    private func menuItem(_ title: String,
                          _ action: Selector,
                          key: String = "",
                          modifiers: NSEvent.ModifierFlags = [.control, .shift],
                          symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if !key.isEmpty { item.keyEquivalentModifierMask = modifiers }
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }

    func menuWillOpen(_ menu: NSMenu) {
        launchAtLoginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    // MARK: - Raccourcis globaux (⌃⇧1, ⌃⇧2, ⌃⇧3)

    private func registerHotKeys() {
        let modifiers = controlKey | shiftKey
        let center = HotKeyCenter.shared
        center.register(keyCode: kVK_ANSI_1, modifiers: modifiers) { [weak self] in self?.startCapture(.area) }
        center.register(keyCode: kVK_ANSI_2, modifiers: modifiers) { [weak self] in self?.startCapture(.window) }
        center.register(keyCode: kVK_ANSI_3, modifiers: modifiers) { [weak self] in self?.startCapture(.screen) }
    }

    // MARK: - Capture

    @objc func captureArea(_ sender: Any?) { startCapture(.area) }
    @objc func captureWindow(_ sender: Any?) { startCapture(.window) }
    @objc func captureScreen(_ sender: Any?) { startCapture(.screen) }

    func startCapture(_ mode: CaptureMode) {
        guard !isCapturing else { return }
        guard ensureScreenRecordingPermission() else { return }
        isCapturing = true
        // Petit délai pour laisser le menu se refermer avant la capture.
        let delay: TimeInterval = mode == .screen ? 0.3 : 0.05
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            ScreenCapture.run(mode) { loaded in
                self.isCapturing = false
                if let loaded { self.openEditor(with: loaded) }
            }
        }
    }

    private func ensureScreenRecordingPermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }

        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: Keys.askedScreenPermission) {
            // Première fois : macOS affiche sa propre demande d'autorisation.
            defaults.set(true, forKey: Keys.askedScreenPermission)
            CGRequestScreenCaptureAccess()
            return false
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Autorisation « Enregistrement de l'écran » nécessaire"
        alert.informativeText = """
        Pour capturer le contenu des fenêtres, active Cliché dans Réglages Système › Confidentialité et sécurité › \
        Enregistrement de l'écran et de l'audio système, puis quitte et relance Cliché.
        """
        alert.addButton(withTitle: "Ouvrir les Réglages")
        alert.addButton(withTitle: "Capturer quand même")
        alert.addButton(withTitle: "Annuler")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            openPrivacySettings(nil)
            return false
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    // MARK: - Éditeurs

    func openEditor(with loaded: LoadedImage) {
        openEditor(document: EditorDocument(image: loaded.image, pixelScale: loaded.pixelScale))
    }

    func openEditor(document: EditorDocument) {
        let controller = EditorWindowController(document: document)
        controller.onClose = { [weak self] closed in
            // Différé : on est encore dans la fermeture de la fenêtre.
            DispatchQueue.main.async { self?.editorDidClose(closed) }
        }
        editors.append(controller)
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func editorDidClose(_ controller: EditorWindowController) {
        editors.removeAll { $0 === controller }
        if editors.isEmpty {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    @objc func openImage(_ sender: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .movie]
            + VideoConverter.unsupportedExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.message = "Choisis une image ou une vidéo à embellir"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { openFile(url) }
    }

    /// Ouvre une image ou une vidéo dans un nouvel éditeur.
    func openFile(_ url: URL) {
        let type = UTType(filenameExtension: url.pathExtension)
        let isVideo = VideoConverter.needsConversion(url)
            || (type.map { $0.conforms(to: .movie) || $0.conforms(to: .audiovisualContent) } ?? false)
        if isVideo {
            Task { @MainActor in
                do {
                    let (video, firstFrame) = try await self.loadVideo(url)
                    self.openEditor(document: EditorDocument(video: video, firstFrame: firstFrame))
                } catch VideoError.unsupportedFormat(let ext) {
                    self.showFFmpegMissing(ext)
                } catch {
                    self.showMessage("Impossible d'ouvrir « \(url.lastPathComponent) »", detail: error.localizedDescription)
                }
            }
        } else if let loaded = ImageLoader.load(url: url) {
            openEditor(with: loaded)
        } else {
            showMessage("Impossible d'ouvrir « \(url.lastPathComponent) »", detail: "Le fichier n'est pas une image ou une vidéo lisible.")
        }
    }

    /// Ouvre la vidéo directement si macOS sait la lire, sinon la convertit en MP4 avec ffmpeg.
    private func loadVideo(_ url: URL) async throws -> (VideoSource, CGImage) {
        if VideoConverter.needsConversion(url) {
            return try await VideoConverter.convertAndLoad(url)
        }
        do {
            return try await VideoSource.load(url: url)
        } catch {
            // Extension connue mais codec illisible : on tente la conversion si ffmpeg est là.
            guard VideoConverter.ffmpegPath != nil else { throw error }
            return try await VideoConverter.convertAndLoad(url)
        }
    }

    private func showFFmpegMissing(_ ext: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Les fichiers .\(ext) ont besoin de ffmpeg"
        alert.informativeText = VideoError.unsupportedFormat(ext).localizedDescription
        alert.addButton(withTitle: "Copier la commande")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("brew install ffmpeg", forType: .string)
        }
    }

    @objc func pasteFromClipboard(_ sender: Any?) {
        guard let loaded = ImageLoader.fromPasteboard() else {
            showMessage("Aucune image dans le presse-papiers",
                        detail: "Copie d'abord une image (ou un fichier image dans le Finder), puis réessaie.")
            return
        }
        openEditor(with: loaded)
    }

    /// ⌘V hors d'un champ de texte : ouvre l'image du presse-papiers dans un nouvel éditeur.
    @objc func paste(_ sender: Any?) {
        pasteFromClipboard(sender)
    }

    // MARK: - Divers

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            showMessage("Impossible de modifier l'ouverture à la connexion",
                        detail: "\(error.localizedDescription)\n\nAstuce : place Cliché dans le dossier Applications, puis réessaie.")
        }
        sender.state = service.status == .enabled ? .on : .off
    }

    @objc func openPrivacySettings(_ sender: Any?) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func showAbout(_ sender: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        let credits = NSAttributedString(string: "Captures d'écran embellies : fonds, cadres et annotations.")
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Cliché",
            .credits: credits
        ])
    }

    @objc private func quit(_ sender: Any?) {
        NSApp.terminate(nil)
    }

    private func showMessage(_ title: String, detail: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    private func showWelcomeIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Keys.welcomeShown) else { return }
        defaults.set(true, forKey: Keys.welcomeShown)

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Cliché est prêt 📸"
        alert.informativeText = """
        L'app vit dans la barre des menus (icône viseur, en haut à droite).

        ⌃⇧1   Capturer une zone (Espace pour passer en mode fenêtre)
        ⌃⇧2   Capturer une fenêtre
        ⌃⇧3   Capturer l'écran entier

        macOS va te demander l'autorisation d'enregistrer l'écran : accepte-la, puis relance Cliché.
        """
        alert.addButton(withTitle: "Autoriser maintenant")
        alert.addButton(withTitle: "Plus tard")
        if alert.runModal() == .alertFirstButtonReturn, !CGPreflightScreenCaptureAccess() {
            defaults.set(true, forKey: Keys.askedScreenPermission)
            _ = CGRequestScreenCaptureAccess()
        }
    }
}

// MARK: - Menu principal (visible quand une fenêtre d'édition est ouverte)

enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "À propos de Cliché", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Masquer Cliché", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quitter Cliché", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        attach(appMenu, to: main, title: "Cliché")

        let fileMenu = NSMenu(title: "Fichier")
        add(fileMenu, "Capturer une zone", #selector(AppDelegate.captureArea(_:)), "1", [.control, .shift])
        add(fileMenu, "Capturer une fenêtre", #selector(AppDelegate.captureWindow(_:)), "2", [.control, .shift])
        add(fileMenu, "Capturer l'écran entier", #selector(AppDelegate.captureScreen(_:)), "3", [.control, .shift])
        fileMenu.addItem(.separator())
        add(fileMenu, "Ouvrir une image ou une vidéo…", #selector(AppDelegate.openImage(_:)), "o")
        add(fileMenu, "Nouvelle depuis le presse-papiers", #selector(AppDelegate.pasteFromClipboard(_:)), "n")
        fileMenu.addItem(.separator())
        add(fileMenu, "Enregistrer sous…", #selector(EditorWindowController.clicheSave(_:)), "s")
        add(fileMenu, "Fermer", #selector(NSWindow.performClose(_:)), "w")
        attach(fileMenu, to: main, title: "Fichier")

        let editMenu = NSMenu(title: "Édition")
        add(editMenu, "Annuler", #selector(EditorWindowController.clicheUndo(_:)), "z")
        add(editMenu, "Rétablir", #selector(EditorWindowController.clicheRedo(_:)), "z", [.command, .shift])
        editMenu.addItem(.separator())
        add(editMenu, "Couper", #selector(NSText.cut(_:)), "x")
        add(editMenu, "Copier", #selector(NSText.copy(_:)), "c")
        add(editMenu, "Coller", #selector(NSText.paste(_:)), "v")
        add(editMenu, "Tout sélectionner", #selector(NSText.selectAll(_:)), "a")
        attach(editMenu, to: main, title: "Édition")

        let windowMenu = NSMenu(title: "Fenêtre")
        add(windowMenu, "Placer dans le Dock", #selector(NSWindow.performMiniaturize(_:)), "m")
        attach(windowMenu, to: main, title: "Fenêtre")
        NSApp.windowsMenu = windowMenu

        return main
    }

    private static func add(_ menu: NSMenu,
                            _ title: String,
                            _ action: Selector,
                            _ key: String,
                            _ modifiers: NSEvent.ModifierFlags = [.command]) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        menu.addItem(item)
    }

    private static func attach(_ submenu: NSMenu, to main: NSMenu, title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        main.addItem(item)
    }
}
