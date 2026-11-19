import AppKit
import Carbon
import ServiceManagement
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var editors: [EditorWindowController] = []
    private weak var launchAtLoginItem: NSMenuItem?
    private var isCapturing = false
    /// Raccourcis globaux que macOS a refusé d'enregistrer (ex. « ⌃⇧2 »).
    private var unavailableHotKeys: [String] = []

    // Enregistrement d'écran
    private var recorder: ScreenRecorder?
    /// Vrai entre le choix du mode et le vrai début de l'enregistrement (compte à rebours compris).
    private var isPreparingRecording = false
    private var recordingOverlay: RecordingFrameOverlay?
    private var statusMenu: NSMenu?
    private weak var recentRecordingsItem: NSMenuItem?
    /// Coin haut gauche du prochain éditeur ouvert en cascade.
    private var cascadePoint = NSPoint.zero
    static let recordingCountdown = 3

    private enum Keys {
        static let welcomeShown = "app.welcomeShown"
        static let askedScreenPermission = "app.askedScreenPermission"
        static let askedAccessibilityPermission = "app.askedAccessibilityPermission"
    }

    // MARK: - Cycle de vie

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let report = Diagnostic.outputURL {
            // Mode auto-diagnostic : ni menu, ni raccourcis, on écrit le rapport et on quitte.
            Task { @MainActor in
                await Diagnostic.run(to: report)
                NSApp.terminate(nil)
            }
            return
        }
        NSApp.mainMenu = MainMenu.build()
        TemporaryFiles.purge()
        registerHotKeys()
        setupStatusItem()
        DispatchQueue.main.async { self.showWelcomeIfNeeded() }
        recoverInterruptedRecordings()
    }

    /// Quitter pendant un enregistrement : on termine d'abord le fichier, sinon la vidéo serait perdue.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let recorder else { return .terminateNow }
        self.recorder = nil
        recordingOverlay?.close()
        recordingOverlay = nil
        Task { @MainActor in
            _ = try? await recorder.stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Au lancement : retire les dossiers laissés vides par un enregistrement raté, puis remet en état
    /// les enregistrements interrompus par un plantage ou une coupure de courant.
    private func recoverInterruptedRecordings() {
        Task { @MainActor in
            RecordingStore.removeEmptyFolders()
            let recovered = await RecordingRecovery.recoverInterrupted()
            guard let folder = recovered.last else { return }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            if recovered.count == 1 {
                alert.messageText = "Un enregistrement interrompu a été récupéré"
                alert.informativeText = """
                Cliché s'était arrêté pendant « \(folder.lastPathComponent) ». La vidéo a été récupérée, \
                aux toutes dernières secondes près.
                """
            } else {
                alert.messageText = "\(recovered.count) enregistrements interrompus ont été récupérés"
                alert.informativeText = """
                Cliché s'était arrêté pendant ces enregistrements. Les vidéos ont été récupérées, aux toutes \
                dernières secondes près. Tu les retrouves dans « Enregistrements récents ».
                """
            }
            alert.addButton(withTitle: recovered.count == 1 ? "Ouvrir" : "Ouvrir le dernier")
            alert.addButton(withTitle: "Plus tard")
            if alert.runModal() == .alertFirstButtonReturn {
                self.openRecording(folder: folder)
            }
        }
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
        if !unavailableHotKeys.isEmpty {
            let plural = unavailableHotKeys.count > 1
            let warning = NSMenuItem(title: "Raccourci\(plural ? "s" : "") indisponible\(plural ? "s" : "") : "
                                        + unavailableHotKeys.joined(separator: ", "),
                                     action: nil, keyEquivalent: "")
            warning.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            warning.toolTip = "macOS a refusé ce raccourci, sans doute déjà pris par une autre app. Le menu, lui, fonctionne."
            menu.addItem(warning)
            menu.addItem(.separator())
        }
        menu.addItem(menuItem("Capturer une zone", #selector(captureArea(_:)), key: "1", symbol: "rectangle.dashed"))
        menu.addItem(menuItem("Capturer une fenêtre", #selector(captureWindow(_:)), key: "2", symbol: "macwindow"))
        menu.addItem(menuItem("Capturer l'écran entier", #selector(captureScreen(_:)), key: "3", symbol: "display"))
        menu.addItem(menuItem("Capturer la page web", #selector(captureWebPage(_:)), key: "4", symbol: "globe"))
        menu.addItem(.separator())
        menu.addItem(menuItem("Enregistrer une vidéo de l'écran…", #selector(recordScreen(_:)), key: "5", symbol: "record.circle"))
        let recent = NSMenuItem(title: "Enregistrements récents", action: nil, keyEquivalent: "")
        recent.image = NSImage(systemSymbolName: "film.stack", accessibilityDescription: nil)
        recent.submenu = NSMenu()
        menu.addItem(recent)
        recentRecordingsItem = recent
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
        statusMenu = menu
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
        rebuildRecentRecordingsMenu()
    }

    private func rebuildRecentRecordingsMenu() {
        guard let submenu = recentRecordingsItem?.submenu else { return }
        submenu.removeAllItems()
        let folders = RecordingStore.recent()
        for folder in folders {
            let item = NSMenuItem(title: folder.lastPathComponent, action: #selector(openRecentRecording(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = folder
            submenu.addItem(item)
        }
        if folders.isEmpty {
            submenu.addItem(NSMenuItem(title: "Aucun enregistrement", action: nil, keyEquivalent: ""))
        }
        submenu.addItem(.separator())
        let reveal = NSMenuItem(title: "Ouvrir le dossier des enregistrements", action: #selector(revealRecordings(_:)), keyEquivalent: "")
        reveal.target = self
        submenu.addItem(reveal)
    }

    // MARK: - Raccourcis globaux (⌃⇧1 à ⌃⇧5)

    private func registerHotKeys() {
        let modifiers = controlKey | shiftKey
        let shortcuts: [(keyCode: Int, label: String, action: () -> Void)] = [
            (kVK_ANSI_1, "⌃⇧1", { [weak self] in self?.startCapture(.area) }),
            (kVK_ANSI_2, "⌃⇧2", { [weak self] in self?.startCapture(.window) }),
            (kVK_ANSI_3, "⌃⇧3", { [weak self] in self?.startCapture(.screen) }),
            (kVK_ANSI_4, "⌃⇧4", { [weak self] in self?.startWebPageCapture() }),
            (kVK_ANSI_5, "⌃⇧5", { [weak self] in self?.toggleRecording() })
        ]
        for shortcut in shortcuts
        where !HotKeyCenter.shared.register(keyCode: shortcut.keyCode, modifiers: modifiers, handler: shortcut.action) {
            unavailableHotKeys.append(shortcut.label)
        }
    }

    // MARK: - Capture

    @objc func captureArea(_ sender: Any?) { startCapture(.area) }
    @objc func captureWindow(_ sender: Any?) { startCapture(.window) }
    @objc func captureScreen(_ sender: Any?) { startCapture(.screen) }
    @objc func captureWebPage(_ sender: Any?) { startWebPageCapture() }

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

    /// Capture la page de la fenêtre de navigateur la plus en avant, sans onglets ni barre d'adresse.
    func startWebPageCapture() {
        guard !isCapturing else { return }
        guard ensureScreenRecordingPermission(), ensureAccessibilityPermission() else { return }
        isCapturing = true
        WebPageCapture.run { result in
            self.isCapturing = false
            switch result {
            case .success(let loaded): self.openEditor(with: loaded)
            case .failure(let error): self.showMessage(error.title, detail: error.detail)
            }
        }
    }

    /// L'accessibilité sert uniquement à mesurer où se trouve la page dans la fenêtre du navigateur.
    private func ensureAccessibilityPermission() -> Bool {
        if AXIsProcessTrusted() { return true }

        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: Keys.askedAccessibilityPermission) {
            // Première fois : macOS affiche sa propre demande et ajoute Cliché à la liste.
            defaults.set(true, forKey: Keys.askedAccessibilityPermission)
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            return false
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Autorisation « Accessibilité » nécessaire"
        alert.informativeText = """
        Pour repérer la page dans la fenêtre du navigateur (sans les onglets ni la barre d'adresse), active Cliché \
        dans Réglages Système › Confidentialité et sécurité › Accessibilité, puis relance la capture.
        """
        alert.addButton(withTitle: "Ouvrir les Réglages")
        alert.addButton(withTitle: "Annuler")
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        return false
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

    // MARK: - Enregistrement vidéo de l'écran

    @objc func recordScreen(_ sender: Any?) { toggleRecording() }

    /// ⌃⇧5 : ouvre le choix du mode, ou arrête l'enregistrement en cours.
    /// Comme le reste de cette classe, tout se passe sur le fil principal.
    func toggleRecording() {
        MainActor.assumeIsolated { toggleRecordingOnMain() }
    }

    @MainActor
    private func toggleRecordingOnMain() {
        if recorder != nil {
            stopRecording()
            return
        }
        if RecordingPicker.isPresented {
            RecordingPicker.dismiss()
            return
        }
        guard !isPreparingRecording, !isCapturing, ensureScreenRecordingPermission() else { return }
        isPreparingRecording = true
        RecordingPicker.present { [weak self] choice in
            guard let self else { return }
            switch choice {
            case .none:
                self.isPreparingRecording = false
            case .display(let screen):
                self.countdownThenRecord(.display(screen.displayID), on: screen)
            case .area(let screen, let rect):
                self.countdownThenRecord(.area(displayID: screen.displayID, rect: rect), on: screen)
            case .webPage:
                self.locatePageThenRecord()
            }
        }
    }

    private func locatePageThenRecord() {
        guard ensureAccessibilityPermission() else {
            isPreparingRecording = false
            return
        }
        WebPageCapture.locate { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let page):
                let center = CGPoint(x: page.viewport.midX, y: page.viewport.midY)
                let screen = NSScreen.screens.first { $0.globalFrame.contains(center) } ?? NSScreen.screens[0]
                self.countdownThenRecord(.window(windowID: page.windowID, frame: page.windowFrame, crop: page.viewport),
                                         on: screen)
            case .failure(let error):
                self.isPreparingRecording = false
                self.showMessage(error.title, detail: error.detail)
            }
        }
    }

    private func countdownThenRecord(_ target: RecordingTarget, on screen: NSScreen) {
        MainActor.assumeIsolated {
            RecordingCountdown.run(on: screen, seconds: Self.recordingCountdown) { [weak self] finished in
                guard let self else { return }
                guard finished else {
                    self.isPreparingRecording = false
                    return
                }
                self.beginRecording(target)
            }
        }
    }

    private func beginRecording(_ target: RecordingTarget) {
        let folder: URL
        do {
            folder = try RecordingStore.newFolder()
        } catch {
            isPreparingRecording = false
            showMessage("Impossible de créer le dossier de l'enregistrement", detail: error.localizedDescription)
            return
        }
        let recorder = ScreenRecorder(target: target, folder: folder)
        recorder.onInterruption = { [weak self] error in
            guard let self, self.recorder === recorder else { return }
            // Le flux s'est arrêté tout seul : on garde ce qui a été enregistré.
            self.stopRecording()
            self.showMessage("L'enregistrement s'est interrompu", detail: error.localizedDescription)
        }
        Task { @MainActor in
            do {
                try await recorder.start()
                self.recorder = recorder
                self.isPreparingRecording = false
                if case .display = target {} else {
                    let overlay = RecordingFrameOverlay(region: target.regionRect)
                    overlay.show()
                    self.recordingOverlay = overlay
                }
                self.showRecordingStatus(true)
            } catch {
                self.isPreparingRecording = false
                try? FileManager.default.removeItem(at: folder)
                self.showMessage("L'enregistrement n'a pas pu démarrer", detail: error.localizedDescription)
            }
        }
    }

    @objc func stopRecording() {
        guard let recorder else { return }
        self.recorder = nil
        MainActor.assumeIsolated { recordingOverlay?.close() }
        recordingOverlay = nil
        showRecordingStatus(false)
        Task { @MainActor in
            do {
                let result = try await recorder.stop()
                self.openRecording(folder: result.folder)
            } catch {
                RecordingStore.removeIfEmpty(recorder.folder)
                self.showMessage("L'enregistrement n'a pas pu être terminé", detail: error.localizedDescription)
            }
        }
    }

    /// Pendant un enregistrement, l'icône de la barre des menus devient un bouton d'arrêt.
    private func showRecordingStatus(_ recording: Bool) {
        guard let statusItem, let button = statusItem.button else { return }
        if recording {
            statusItem.menu = nil
            let image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Arrêter l'enregistrement")
            image?.isTemplate = false
            button.image = image?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))
            button.toolTip = "Arrêter l'enregistrement (⌃⇧5)"
            button.target = self
            button.action = #selector(stopRecording)
        } else {
            let image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Cliché")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Cliché — captures d'écran"
            button.action = nil
            statusItem.menu = statusMenu
        }
    }

    /// Ouvre un enregistrement (qui vient d'être fait, ou un ancien) dans l'éditeur.
    func openRecording(folder: URL) {
        Task { @MainActor in
            do {
                let contents = try RecordingStore.load(folder: folder)
                let (video, firstFrame) = try await VideoSource.load(url: contents.videoURL)
                video.displayName = folder.lastPathComponent
                self.openEditor(document: EditorDocument(video: video, firstFrame: firstFrame, info: contents.info,
                                                         track: contents.track, folder: folder, edit: contents.edit))
            } catch {
                self.showMessage("Impossible d'ouvrir « \(folder.lastPathComponent) »", detail: error.localizedDescription)
            }
        }
    }

    @objc private func openRecentRecording(_ sender: NSMenuItem) {
        guard let folder = sender.representedObject as? URL else { return }
        openRecording(folder: folder)
    }

    @objc private func revealRecordings(_ sender: Any?) {
        let folder = RecordingStore.baseFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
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
        if let window = controller.window {
            // Le premier éditeur est centré ; les suivants s'ouvrent en cascade, sans recouvrir
            // exactement le précédent.
            cascadePoint = window.cascadeTopLeft(from: editors.count > 1 ? cascadePoint : .zero)
        }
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
            cascadePoint = .zero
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
        if let folder = RecordingStore.recordingFolder(containing: url) {
            // Vidéo d'un enregistrement fait par Cliché : on retrouve aussi ses zooms et son curseur.
            openRecording(folder: folder)
            return
        }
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
        ⌃⇧4   Capturer la page web du navigateur, sans onglets ni barre d'adresse
        ⌃⇧5   Enregistrer une vidéo de l'écran (zooms automatiques sur les clics)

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
        add(fileMenu, "Capturer la page web", #selector(AppDelegate.captureWebPage(_:)), "4", [.control, .shift])
        add(fileMenu, "Enregistrer une vidéo de l'écran…", #selector(AppDelegate.recordScreen(_:)), "5", [.control, .shift])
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
        editMenu.addItem(.separator())
        add(editMenu, "Effacer toutes les annotations", #selector(EditorWindowController.clicheClearAnnotations(_:)), "")
        attach(editMenu, to: main, title: "Édition")

        let viewMenu = NSMenu(title: "Présentation")
        add(viewMenu, "Agrandir", #selector(CanvasView.clicheZoomIn(_:)), "+")
        add(viewMenu, "Réduire", #selector(CanvasView.clicheZoomOut(_:)), "-")
        viewMenu.addItem(.separator())
        add(viewMenu, "Image entière", #selector(CanvasView.clicheZoomToFit(_:)), "0")
        add(viewMenu, "Taille réelle", #selector(CanvasView.clicheZoomActualSize(_:)), "1")
        attach(viewMenu, to: main, title: "Présentation")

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
