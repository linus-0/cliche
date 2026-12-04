import AppKit
import Carbon
import Combine
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var editors: [EditorWindowController] = []
    /// Réglages, accueil, enregistrements, aide.
    private let windows = AppWindows()
    private let library = RecordingLibrary()
    private let libraryTab = LibraryTabSelection()
    /// Onglet affiché dans la fenêtre Réglages : « Raccourcis… » l'ouvre directement sur le sien.
    private let settingsNavigation = SettingsNavigation()
    private var settingsObserver: AnyCancellable?
    private var isCapturing = false
    /// Raccourcis globaux que macOS a refusé d'enregistrer (ex. « ⌃⇧2 »).
    private var unavailableHotKeys: [String] = []

    // Enregistrement d'écran
    /// Tout le déroulé d'un enregistrement (choix du mode, micro, caméra, pupitre) : voir `RecordingController`.
    private lazy var recording: RecordingController = MainActor.assumeIsolated { RecordingController(host: self) }
    /// Vrai tant qu'un enregistrement est en cours : l'icône de la barre des menus sert alors à l'arrêter.
    private var isRecording = false
    private var statusMenu: NSMenu?
    /// Coin haut gauche du prochain éditeur ouvert en cascade.
    private var cascadePoint = NSPoint.zero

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
        NSApp.mainMenu = MainMenu.build().showingItemImages()
        TemporaryFiles.purge()
        windows.onChange = { [weak self] in self?.updateActivationPolicy() }
        setupStatusItem()
        applyShortcuts()
        // Raccourcis modifiés dans les Réglages : on les réenregistre et on met les menus à jour.
        settingsObserver = AppSettings.shared.$shortcuts.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.applyShortcuts() }
        }
        DispatchQueue.main.async { self.showWelcomeIfNeeded() }
        recoverInterruptedRecordings()
        UpdateChecker.checkAtLaunchIfNeeded()
    }

    /// Avant de quitter : les captures ouvertes sont gardées dans l'historique telles qu'elles sont.
    func applicationWillTerminate(_ notification: Notification) {
        for editor in editors {
            editor.saveToHistory(withThumbnail: true)
            // Quitter ne ferme pas les fenêtres une à une : le montage en cours est gardé ici.
            editor.doc.saveRecordingEdit()
        }
        CaptureHistory.shared.flush()
    }

    /// Quitter pendant un enregistrement : on termine d'abord le fichier, sinon la vidéo serait perdue.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard MainActor.assumeIsolated({ recording.hasUnfinishedRecording }) else { return .terminateNow }
        Task { @MainActor in
            await self.recording.finishBeforeQuitting()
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
            // Nettoyage automatique choisi dans les Réglages : les vieux enregistrements partent à la corbeille.
            RecordingStore.trashRecordings(olderThan: AppSettings.shared.retentionDays,
                                           keeping: Set(recovered.map(\.lastPathComponent)))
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
                dernières secondes près. Tu les retrouves dans le menu de l'icône › « Récents… ».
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
        statusItem = item
        rebuildStatusMenu()
    }

    /// (Re)construit le menu de l'icône : il affiche les raccourcis en vigueur.
    private func rebuildStatusMenu() {
        let menu = NSMenu()
        if !unavailableHotKeys.isEmpty {
            let plural = unavailableHotKeys.count > 1
            let warning = NSMenuItem(title: "Raccourci\(plural ? "s" : "") indisponible\(plural ? "s" : "") : "
                                        + unavailableHotKeys.joined(separator: ", "),
                                     action: nil, keyEquivalent: "")
            warning.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            warning.toolTip = "macOS a refusé ce raccourci, sans doute déjà pris par une autre app. Choisis-en un autre dans les Réglages ; le menu, lui, fonctionne."
            menu.addItem(warning)
            menu.addItem(.separator())
        }
        // Photo et vidéo, même construction : l'action la plus courante, directe, puis un sous-menu pour le reste.
        let copy = actionItem(.copyArea, #selector(copyArea(_:)))
        copy.toolTip = "Trace une zone : l'image part dans le presse-papiers, sans ouvrir l'éditeur."
        menu.addItem(copy)
        let capture = NSMenuItem(title: "Capturer", action: nil, keyEquivalent: "")
        capture.image = NSImage(systemSymbolName: "camera", accessibilityDescription: nil)
        let captureMenu = NSMenu()
        captureMenu.addItem(actionItem(.captureArea, #selector(captureArea(_:))))
        captureMenu.addItem(actionItem(.captureWindow, #selector(captureWindow(_:))))
        captureMenu.addItem(actionItem(.captureScreen, #selector(captureScreen(_:))))
        captureMenu.addItem(actionItem(.captureWebPage, #selector(captureWebPage(_:))))
        capture.submenu = captureMenu
        menu.addItem(capture)
        menu.addItem(.separator())
        menu.addItem(recordItem(.area))
        let record = NSMenuItem(title: "Enregistrer", action: nil, keyEquivalent: "")
        record.image = NSImage(systemSymbolName: "video", accessibilityDescription: nil)
        let recordMenu = NSMenu()
        recordMenu.addItem(recordItem(.display))
        recordMenu.addItem(recordItem(.window))
        recordMenu.addItem(recordItem(.webPage))
        recordMenu.addItem(.separator())
        let picker = actionItem(.record, #selector(recordScreen(_:)), title: "Choisir avec la barre…")
        picker.toolTip = "La barre d'enregistrement : le mode, le micro, le son du Mac et la caméra."
        recordMenu.addItem(picker)
        record.submenu = recordMenu
        menu.addItem(record)
        menu.addItem(.separator())
        let recents = menuItem("Récents…", #selector(showRecents(_:)), symbol: "clock.arrow.circlepath")
        recents.toolTip = "Les dernières captures et les enregistrements, à rouvrir dans l'éditeur."
        menu.addItem(recents)
        menu.addItem(.separator())
        menu.addItem(menuItem("Réglages…", #selector(showSettings(_:)), key: ",", modifiers: [.command], symbol: "gearshape"))
        menu.addItem(menuItem("Raccourcis…", #selector(showShortcutSettings(_:)), symbol: "keyboard"))
        if UpdateChecker.isConfigured {
            menu.addItem(menuItem("Rechercher une mise à jour…", #selector(checkForUpdates(_:))))
        }
        menu.addItem(.separator())
        // Ce qui sert plus rarement : rangé dans un sous-menu, pour garder le menu court.
        let advanced = NSMenuItem(title: "Avancés", action: nil, keyEquivalent: "")
        advanced.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
        let advancedMenu = NSMenu()
        let timer = NSMenuItem(title: "Retardateur", action: nil, keyEquivalent: "")
        timer.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        timer.toolTip = "Pour capturer un menu ouvert ou un survol : prépare l'écran pendant le compte à rebours, puis recadre dans l'éditeur."
        let timerMenu = NSMenu()
        for seconds in [3, 5, 10] {
            let item = NSMenuItem(title: "Écran entier dans \(seconds) secondes", action: #selector(captureScreenDelayed(_:)), keyEquivalent: "")
            item.target = self
            item.tag = seconds
            timerMenu.addItem(item)
        }
        timer.submenu = timerMenu
        advancedMenu.addItem(timer)
        advancedMenu.addItem(menuItem("Ouvrir une image ou une vidéo…", #selector(openImage(_:)), symbol: "photo.on.rectangle"))
        advancedMenu.addItem(menuItem("Image du presse-papiers", #selector(pasteFromClipboard(_:)), symbol: "doc.on.clipboard"))
        advanced.submenu = advancedMenu
        menu.addItem(advanced)
        menu.addItem(menuItem("À propos de Cliché", #selector(showAbout(_:))))
        menu.addItem(.separator())
        menu.addItem(menuItem("Quitter Cliché", #selector(quit(_:)), key: "q", modifiers: [.command]))
        menu.showItemImages()
        statusMenu = menu
        // Pendant un enregistrement, l'icône est un bouton d'arrêt : elle retrouvera son menu à la fin.
        if !isRecording { statusItem?.menu = menu }
    }

    /// Élément de menu d'une action à raccourci global, avec le raccourci en vigueur.
    private func actionItem(_ action: ShortcutAction, _ selector: Selector, title: String? = nil) -> NSMenuItem {
        let shortcut = AppSettings.shared.shortcut(for: action)
        var text = title ?? action.title
        // Une touche sans caractère simple (F5, flèche…) ne s'affiche pas toute seule dans un menu.
        if let shortcut, shortcut.menuKey == nil { text += "   (\(shortcut.display))" }
        return menuItem(text, selector, key: shortcut?.menuKey ?? "", modifiers: shortcut?.modifierFlags ?? [],
                        symbol: action.symbol)
    }

    /// Lancement direct d'un enregistrement, sans la barre qui demande le mode.
    private func recordItem(_ mode: RecordingMode) -> NSMenuItem {
        let item = menuItem(mode.menuTitle, Self.recordSelector(mode),
                            symbol: mode == .area ? "rectangle.dashed.badge.record" : mode.symbol)
        item.toolTip = "Avec le micro, le son du Mac et la caméra choisis la dernière fois dans la barre."
        return item
    }

    static func recordSelector(_ mode: RecordingMode) -> Selector {
        switch mode {
        case .area: return #selector(AppDelegate.recordArea(_:))
        case .window: return #selector(AppDelegate.recordWindow(_:))
        case .display: return #selector(AppDelegate.recordDisplay(_:))
        case .webPage: return #selector(AppDelegate.recordWebPage(_:))
        }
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

    // MARK: - Raccourcis globaux (⌃⇧1 à ⌃⇧7 par défaut, modifiables dans les Réglages)

    /// Enregistre les raccourcis des réglages auprès de macOS, puis met les menus à jour.
    private func applyShortcuts() {
        HotKeyCenter.shared.unregisterAll()
        unavailableHotKeys = []
        // Le raccourci de la pause n'est réservé que pendant un enregistrement.
        for action in ShortcutAction.allCases where !action.onlyWhileRecording || isRecording {
            guard let shortcut = AppSettings.shared.shortcut(for: action) else { continue }
            let registered = HotKeyCenter.shared.register(keyCode: Int(shortcut.keyCode), modifiers: Int(shortcut.modifiers)) { [weak self] in
                self?.perform(action)
            }
            if !registered { unavailableHotKeys.append(shortcut.display) }
        }
        rebuildStatusMenu()
        NSApp.mainMenu = MainMenu.build().showingItemImages()
    }

    private func perform(_ action: ShortcutAction) {
        switch action {
        case .copyArea: startCapture(.area, after: action.afterCapture)
        case .captureArea: startCapture(.area)
        case .captureWindow: startCapture(.window)
        case .captureScreen: startCapture(.screen)
        case .captureWebPage: startWebPageCapture()
        case .record: toggleRecording()
        case .pauseRecording: MainActor.assumeIsolated { recording.togglePause() }
        }
    }

    // MARK: - Capture

    @objc func copyArea(_ sender: Any?) { startCapture(.area, after: ShortcutAction.copyArea.afterCapture) }
    @objc func captureArea(_ sender: Any?) { startCapture(.area) }
    @objc func captureWindow(_ sender: Any?) { startCapture(.window) }
    @objc func captureScreen(_ sender: Any?) { startCapture(.screen) }
    @objc func captureWebPage(_ sender: Any?) { startWebPageCapture() }

    @objc func captureScreenDelayed(_ sender: NSMenuItem) {
        startCapture(.screen, countdown: sender.tag)
    }

    /// - Parameters:
    ///   - countdown: retardateur, en secondes : le temps d'ouvrir un menu ou de survoler un bouton.
    ///   - after: ce qui suit la capture, à la place du réglage « Après une capture » (« Copier une zone »).
    func startCapture(_ mode: CaptureMode, countdown: Int = 0, after: AfterCapture? = nil) {
        // Pendant le compte à rebours d'un enregistrement, une capture retardée l'annulerait (même décompte).
        guard !isCapturing, !MainActor.assumeIsolated({ recording.isPreparing }) else { return }
        guard ensureScreenRecordingPermission() else { return }
        isCapturing = true
        let capture = {
            ScreenCapture.run(mode) { loaded in
                self.isCapturing = false
                if let loaded { self.deliver(loaded, after: after) }
            }
        }
        if countdown > 0 {
            // Retardateur : le compte à rebours s'affiche sur l'écran où se trouve la souris.
            let started: Bool = MainActor.assumeIsolated {
                guard let screen = RecordingScreenSpace.screenUnderMouse() else { return false }
                RecordingCountdown.run(on: screen, seconds: countdown) { finished in
                    if finished {
                        capture()
                    } else {
                        self.isCapturing = false // annulé avec Échap
                    }
                }
                return true
            }
            if started { return }
        }
        // Petit délai pour laisser le menu se refermer avant la capture.
        let delay: TimeInterval = mode == .screen ? 0.3 : 0.05
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: capture)
    }

    /// Suite d'une capture réussie : l'éditeur, ou la copie immédiate (capture express).
    /// - Parameter after: impose l'un ou l'autre ; nil : le réglage « Après une capture ».
    private func deliver(_ loaded: LoadedImage, after: AfterCapture? = nil) {
        guard (after ?? AppSettings.shared.afterCapture) == .copy else {
            openEditor(with: loaded)
            return
        }
        let document = newDocument(for: loaded)
        guard let rendered = document.renderExport(opaque: false, size: AppSettings.shared.copyImageSize),
              ImageExport.copy(rendered.image, pixelScale: rendered.pixelScale) else {
            openEditor(document: document)
            return
        }
        NSSound(named: NSSound.Name("Pop"))?.play()
        MainActor.assumeIsolated {
            CaptureHUD.show(image: rendered.image) { [weak self] in
                self?.openEditor(document: document)
            }
        }
    }

    /// Document d'une nouvelle capture, inscrite dans l'historique.
    private func newDocument(for loaded: LoadedImage) -> EditorDocument {
        let document = EditorDocument(image: loaded.image, pixelScale: loaded.pixelScale)
        document.historyID = CaptureHistory.shared.add(image: loaded.image, pixelScale: document.pixelScale,
                                                       style: document.style, limit: AppSettings.shared.historyLimit)
        return document
    }

    /// Rouvre une capture de l'historique, avec ses annotations.
    func openCapture(_ id: String) {
        if let existing = editors.first(where: { $0.doc.historyID == id }) {
            NSApp.activate(ignoringOtherApps: true)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        guard let stored = CaptureHistory.shared.load(id) else {
            showMessage("Cette capture n'est plus disponible", detail: "Elle a été retirée de l'historique.")
            return
        }
        let document = EditorDocument(image: stored.image, pixelScale: CGFloat(stored.state.pixelScale))
        document.apply(stored.state)
        document.historyID = id
        openEditor(document: document)
    }

    /// Capture la page de la fenêtre de navigateur la plus en avant, sans onglets ni barre d'adresse.
    func startWebPageCapture() {
        guard !isCapturing else { return }
        guard ensureScreenRecordingPermission(), ensureAccessibilityPermission() else { return }
        isCapturing = true
        WebPageCapture.run { result in
            self.isCapturing = false
            switch result {
            case .success(let loaded): self.deliver(loaded)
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
        alert.addButton(withTitle: "Continuer quand même")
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
    @objc func recordArea(_ sender: Any?) { startRecording(.area) }
    @objc func recordWindow(_ sender: Any?) { startRecording(.window) }
    @objc func recordDisplay(_ sender: Any?) { startRecording(.display) }
    @objc func recordWebPage(_ sender: Any?) { startRecording(.webPage) }

    /// Lance directement un mode, sans la barre (menu Enregistrer ▸). Rien pendant un enregistrement.
    func startRecording(_ mode: RecordingMode) {
        MainActor.assumeIsolated { recording.start(mode) }
    }

    /// ⌃⇧5 : ouvre le choix du mode, ou arrête l'enregistrement en cours.
    /// Comme le reste de cette classe, tout se passe sur le fil principal.
    func toggleRecording() {
        MainActor.assumeIsolated { recording.toggle() }
    }

    @objc func stopRecording() {
        MainActor.assumeIsolated { recording.stop() }
    }

    /// Pendant un enregistrement, l'icône de la barre des menus devient un bouton d'arrêt, avec le temps écoulé.
    private func showRecordingStatus(_ status: RecordingStatus?) {
        let wasRecording = isRecording
        isRecording = status != nil
        // Début ou fin d'un enregistrement : le raccourci de la pause est réservé, ou rendu aux autres apps.
        if wasRecording != isRecording { applyShortcuts() }
        guard let statusItem, let button = statusItem.button else { return }
        if let status {
            statusItem.menu = nil
            let symbol = status.isPaused ? "pause.circle.fill" : "stop.circle.fill"
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Arrêter l'enregistrement")
            image?.isTemplate = false
            button.image = image?.withSymbolConfiguration(.init(paletteColors: [status.isPaused ? .systemOrange : .systemRed]))
            button.imagePosition = .imageLeading
            button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            button.title = " " + status.clock
            let shortcut = AppSettings.shared.shortcut(for: .record).map { " (\($0.display))" } ?? ""
            button.toolTip = (status.isPaused ? "En pause — clique pour arrêter l'enregistrement" : "Arrêter l'enregistrement") + shortcut
            button.target = self
            button.action = #selector(stopRecording)
        } else {
            let image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Cliché")
            image?.isTemplate = true
            button.image = image
            button.title = ""
            button.imagePosition = .imageOnly
            button.toolTip = "Cliché — captures d'écran"
            button.action = nil
            statusItem.menu = statusMenu
        }
    }

    /// Éditeur déjà ouvert sur cet enregistrement, s'il y en a un.
    private func editor(forRecording folder: URL) -> EditorWindowController? {
        let path = folder.standardizedFileURL.path
        return editors.first { $0.doc.recordingFolder?.standardizedFileURL.path == path }
    }

    /// Ouvre un enregistrement (qui vient d'être fait, ou un ancien) dans l'éditeur.
    func openRecording(folder: URL) {
        // Déjà ouvert : on ramène sa fenêtre devant. Deux éditeurs sur le même enregistrement
        // écraseraient chacun le montage de l'autre.
        if let existing = editor(forRecording: folder) {
            NSApp.activate(ignoringOtherApps: true)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        Task { @MainActor in
            do {
                self.openEditor(document: try await EditorDocument.recording(in: folder))
            } catch {
                self.showMessage("Impossible d'ouvrir « \(folder.lastPathComponent) »", detail: error.localizedDescription)
            }
        }
    }

    // MARK: - Éditeurs

    func openEditor(with loaded: LoadedImage) {
        openEditor(document: newDocument(for: loaded))
    }

    func openEditor(document: EditorDocument) {
        let controller = EditorWindowController(document: document)
        controller.onOpenFiles = { [weak self] urls in
            for url in urls { self?.openFile(url) }
        }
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
        updateActivationPolicy()
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func editorDidClose(_ controller: EditorWindowController) {
        editors.removeAll { $0 === controller }
        if editors.isEmpty { cascadePoint = .zero }
        updateActivationPolicy()
    }

    /// L'app montre son icône dans le Dock (et sa barre des menus) tant qu'une de ses fenêtres est ouverte.
    private func updateActivationPolicy() {
        let wanted: NSApplication.ActivationPolicy = editors.isEmpty && windows.isEmpty ? .accessory : .regular
        if NSApp.activationPolicy() != wanted { NSApp.setActivationPolicy(wanted) }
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

    // MARK: - Fenêtres de l'app

    @objc func showSettings(_ sender: Any?) {
        windows.show(.settings, title: "Réglages de Cliché", size: NSSize(width: 560, height: 480)) {
            SettingsView(settings: .shared, navigation: settingsNavigation)
        }
    }

    /// Les Réglages, directement sur l'onglet Raccourcis (aussi quand la fenêtre est déjà ouverte).
    @objc func showShortcutSettings(_ sender: Any?) {
        settingsNavigation.tab = .shortcuts
        showSettings(sender)
    }

    @objc func showWelcome(_ sender: Any?) {
        windows.show(.welcome, title: "Prise en main", size: NSSize(width: 560, height: 540)) {
            WelcomeView(settings: .shared,
                        onOpenSettings: { [weak self] in self?.showShortcutSettings(nil) },
                        onDone: { [weak self] in self?.windows.close(.welcome) })
        }
    }

    @objc func showShortcuts(_ sender: Any?) {
        windows.show(.shortcuts, title: "Raccourcis clavier", size: NSSize(width: 560, height: 600), resizable: true) {
            ShortcutsHelpView(settings: .shared)
        }
    }

    @objc func showLibrary(_ sender: Any?) {
        showLibrary(tab: .recordings)
    }

    @objc func showCaptures(_ sender: Any?) {
        showLibrary(tab: .captures)
    }

    /// « Récents… » : la même fenêtre, sur l'onglet utilisé la dernière fois.
    @objc func showRecents(_ sender: Any?) {
        showLibrary(tab: nil)
    }

    /// - Parameter tab: onglet à afficher ; `nil` garde celui utilisé la dernière fois.
    private func showLibrary(tab: LibraryTab?) {
        if let tab { libraryTab.selection = tab }
        windows.show(.library, title: "Captures et enregistrements", size: NSSize(width: 840, height: 580), resizable: true) {
            LibraryView(library: library,
                        history: .shared,
                        settings: .shared,
                        tab: libraryTab,
                        onOpen: { [weak self] folder in self?.openRecording(folder: folder) },
                        onOpenCapture: { [weak self] id in self?.openCapture(id) },
                        isOpen: { [weak self] folder in self?.editor(forRecording: folder) != nil },
                        isCaptureOpen: { [weak self] id in self?.editors.contains { $0.doc.historyID == id } ?? false },
                        onOpenSettings: { [weak self] in self?.showSettings(nil) })
        }
        library.reload()
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        UpdateChecker.check(userInitiated: true)
    }

    /// Lance une deuxième copie de l'app en mode auto-test : elle écrit son rapport puis quitte.
    @objc func runDiagnostic(_ sender: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Créer un rapport de diagnostic ?"
        alert.informativeText = """
        Cliché va se tester pendant une quarantaine de secondes : autorisations, capture de chaque écran, \
        éditeur, page web, enregistrement vidéo, pause, son. Des fenêtres d'essai vont s'ouvrir un instant ; \
        si tu as autorisé le micro et la caméra, ils s'allument quelques secondes.

        Le rapport est un fichier texte (des mesures, aucune image). Il sera rangé sur le Bureau et montré \
        dans le Finder : c'est ce fichier qu'il faut envoyer si quelque chose ne marche pas.
        """
        alert.addButton(withTitle: "Lancer le diagnostic")
        alert.addButton(withTitle: "Annuler")
        guard alert.runModal() == .alertFirstButtonReturn, let executable = Bundle.main.executableURL else { return }

        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        let report = desktop.appendingPathComponent("Diagnostic \(EditorWindowController.defaultFileName()).txt")
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--diagnostic", report.path]
        process.terminationHandler = { _ in
            DispatchQueue.main.async {
                if FileManager.default.fileExists(atPath: report.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([report])
                }
            }
        }
        do {
            try process.run()
        } catch {
            showMessage("Le diagnostic n'a pas pu démarrer", detail: error.localizedDescription)
        }
    }

    // MARK: - Divers

    @objc func openPrivacySettings(_ sender: Any?) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Fenêtre « À propos » : la même depuis le menu de l'icône et depuis le menu principal.
    @objc func showAbout(_ sender: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        let credits = NSAttributedString(string: "Captures d'écran embellies : fonds, cadres et annotations.")
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Cliché",
            .credits: credits,
            .init(rawValue: "Copyright"): "© 2026 Sunil Vyas"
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

    /// Au tout premier lancement : l'écran de prise en main, avec l'état des autorisations.
    private func showWelcomeIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Keys.welcomeShown) else { return }
        defaults.set(true, forKey: Keys.welcomeShown)
        showWelcome(nil)
    }
}

// MARK: - Menu principal (visible quand une fenêtre d'édition est ouverte)

enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        add(appMenu, "À propos de Cliché", #selector(AppDelegate.showAbout(_:)), "")
        appMenu.addItem(.separator())
        add(appMenu, "Réglages…", #selector(AppDelegate.showSettings(_:)), ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Masquer Cliché", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quitter Cliché", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        attach(appMenu, to: main, title: "Cliché")

        // Comme le menu de l'icône : l'action directe, puis un sous-menu pour le reste.
        let fileMenu = NSMenu(title: "Fichier")
        addAction(fileMenu, .copyArea, #selector(AppDelegate.copyArea(_:)))
        let captureMenu = NSMenu(title: "Capturer")
        addAction(captureMenu, .captureArea, #selector(AppDelegate.captureArea(_:)))
        addAction(captureMenu, .captureWindow, #selector(AppDelegate.captureWindow(_:)))
        addAction(captureMenu, .captureScreen, #selector(AppDelegate.captureScreen(_:)))
        addAction(captureMenu, .captureWebPage, #selector(AppDelegate.captureWebPage(_:)))
        attach(captureMenu, to: fileMenu, title: "Capturer")
        fileMenu.addItem(.separator())
        add(fileMenu, RecordingMode.area.menuTitle, AppDelegate.recordSelector(.area), "")
        let recordMenu = NSMenu(title: "Enregistrer")
        for mode in [RecordingMode.display, .window, .webPage] {
            add(recordMenu, mode.menuTitle, AppDelegate.recordSelector(mode), "")
        }
        recordMenu.addItem(.separator())
        addAction(recordMenu, .record, #selector(AppDelegate.recordScreen(_:)), title: "Choisir avec la barre…")
        attach(recordMenu, to: fileMenu, title: "Enregistrer")
        add(fileMenu, "Tous les enregistrements…", #selector(AppDelegate.showLibrary(_:)), "")
        fileMenu.addItem(.separator())
        add(fileMenu, "Ouvrir une image ou une vidéo…", #selector(AppDelegate.openImage(_:)), "o")
        add(fileMenu, "Nouvelle depuis le presse-papiers", #selector(AppDelegate.pasteFromClipboard(_:)), "n")
        fileMenu.addItem(.separator())
        add(fileMenu, "Toutes les captures…", #selector(AppDelegate.showCaptures(_:)), "")
        fileMenu.addItem(.separator())
        add(fileMenu, "Enregistrer sous…", #selector(EditorWindowController.clicheSave(_:)), "s")
        add(fileMenu, "Partager…", #selector(EditorWindowController.clicheShare(_:)), "")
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
        add(editMenu, "Copier le texte de la capture", #selector(EditorWindowController.clicheCopyText(_:)), "c", [.command, .shift])
        editMenu.addItem(.separator())
        add(editMenu, "Dupliquer l'annotation", #selector(EditorWindowController.clicheDuplicate(_:)), "d")
        // Flèches haut et bas : elles marchent sur tous les claviers (les crochets demandent ⌥ en AZERTY).
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let arrange = NSMenu(title: "Disposition")
        add(arrange, "Avancer d'un plan", #selector(EditorWindowController.clicheBringForward(_:)), up, [.command, .option])
        add(arrange, "Reculer d'un plan", #selector(EditorWindowController.clicheSendBackward(_:)), down, [.command, .option])
        add(arrange, "Premier plan", #selector(EditorWindowController.clicheBringToFront(_:)), up, [.command, .option, .shift])
        add(arrange, "Arrière-plan", #selector(EditorWindowController.clicheSendToBack(_:)), down, [.command, .option, .shift])
        let arrangeItem = NSMenuItem(title: "Disposition", action: nil, keyEquivalent: "")
        arrangeItem.submenu = arrange
        editMenu.addItem(arrangeItem)
        add(editMenu, "Effacer toutes les annotations", #selector(EditorWindowController.clicheClearAnnotations(_:)), "")
        attach(editMenu, to: main, title: "Édition")

        // Les touches des outils (une lettre, sans ⌘) sont rappelées dans le titre : en faire de vrais
        // raccourcis de menu les déclencherait pendant qu'on tape le texte d'une annotation.
        let toolsMenu = NSMenu(title: "Outils")
        for tool in Tool.allCases {
            let item = NSMenuItem(title: "\(tool.label)   (\(tool.key.uppercased()))",
                                  action: #selector(EditorWindowController.clicheSelectTool(_:)), keyEquivalent: "")
            item.representedObject = tool.rawValue
            item.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: nil)
            toolsMenu.addItem(item)
            if tool == .select || tool == .text || tool == .pixelate { toolsMenu.addItem(.separator()) }
        }
        toolsMenu.addItem(.separator())
        let crop = NSMenuItem(title: "Recadrer à la souris   (K)", action: #selector(EditorWindowController.clicheCrop(_:)), keyEquivalent: "")
        crop.image = NSImage(systemSymbolName: "crop", accessibilityDescription: nil)
        toolsMenu.addItem(crop)
        attach(toolsMenu, to: main, title: "Outils")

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

        let helpMenu = NSMenu(title: "Aide")
        add(helpMenu, "Raccourcis clavier", #selector(AppDelegate.showShortcuts(_:)), "/")
        add(helpMenu, "Prise en main et autorisations…", #selector(AppDelegate.showWelcome(_:)), "")
        add(helpMenu, "Créer un rapport de diagnostic…", #selector(AppDelegate.runDiagnostic(_:)), "")
        attach(helpMenu, to: main, title: "Aide")
        NSApp.helpMenu = helpMenu

        return main
    }

    /// Élément d'une action à raccourci global : il affiche le raccourci choisi dans les Réglages.
    private static func addAction(_ menu: NSMenu, _ action: ShortcutAction, _ selector: Selector, title: String? = nil) {
        let shortcut = AppSettings.shared.shortcut(for: action)
        let item = NSMenuItem(title: title ?? action.title, action: selector, keyEquivalent: shortcut?.menuKey ?? "")
        item.keyEquivalentModifierMask = shortcut?.modifierFlags ?? []
        menu.addItem(item)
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

// MARK: - Ce que l'enregistrement d'écran demande au reste de l'app

extension AppDelegate: RecordingHost {
    func recordingMayStart() -> Bool {
        !isCapturing && ensureScreenRecordingPermission()
    }

    func recordingMayUseAccessibility() -> Bool {
        ensureAccessibilityPermission()
    }

    func recordingFinished(folder: URL) {
        openRecording(folder: folder)
    }

    func recordingMessage(_ title: String, detail: String) {
        showMessage(title, detail: detail)
    }

    func recordingStatusChanged(_ status: RecordingStatus?) {
        showRecordingStatus(status)
    }
}

// MARK: - Icônes des menus sous macOS 27

extension NSMenu {
    /// macOS 27 masque par défaut les icônes (symboles SF) des éléments de menu, même quand l'app en donne une.
    /// On les réaffiche, dans ce menu et tous ses sous-menus. Avant macOS 27, la propriété n'existe pas : rien ne change.
    func showItemImages() {
        // `preferredImageVisibility` n'existe que dans le SDK de macOS 27 : on y accède par son nom, pour que le
        // projet compile aussi avec les outils plus anciens. 1 = `.visible`.
        let setter = NSSelectorFromString("setPreferredImageVisibility:")
        for item in items {
            if item.image != nil, item.responds(to: setter) {
                item.setValue(1, forKey: "preferredImageVisibility")
            }
            item.submenu?.showItemImages()
        }
    }

    func showingItemImages() -> NSMenu {
        showItemImages()
        return self
    }
}
