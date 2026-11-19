import AppKit
import Carbon
import Combine
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var editors: [EditorWindowController] = []
    /// Réglages, accueil, enregistrements, aide.
    private let windows = AppWindows()
    private let library = RecordingLibrary()
    private let libraryTab = LibraryTabSelection()
    private var settingsObserver: AnyCancellable?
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
    private weak var recentCapturesItem: NSMenuItem?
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
        NSApp.mainMenu = MainMenu.build()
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
        for editor in editors { editor.saveToHistory(withThumbnail: true) }
        CaptureHistory.shared.flush()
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
        statusItem = item
        rebuildStatusMenu()
    }

    /// (Re)construit le menu de l'icône : il affiche les raccourcis en vigueur.
    private func rebuildStatusMenu() {
        let menu = NSMenu()
        menu.delegate = self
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
        menu.addItem(actionItem(.captureArea, #selector(captureArea(_:))))
        menu.addItem(actionItem(.captureWindow, #selector(captureWindow(_:))))
        menu.addItem(actionItem(.captureScreen, #selector(captureScreen(_:))))
        menu.addItem(actionItem(.captureWebPage, #selector(captureWebPage(_:))))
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
        menu.addItem(timer)
        let captures = NSMenuItem(title: "Captures récentes", action: nil, keyEquivalent: "")
        captures.image = NSImage(systemSymbolName: "photo.stack", accessibilityDescription: nil)
        captures.submenu = NSMenu()
        menu.addItem(captures)
        recentCapturesItem = captures
        menu.addItem(.separator())
        menu.addItem(actionItem(.record, #selector(recordScreen(_:)), title: "Enregistrer une vidéo de l'écran…"))
        let recent = NSMenuItem(title: "Enregistrements récents", action: nil, keyEquivalent: "")
        recent.image = NSImage(systemSymbolName: "film.stack", accessibilityDescription: nil)
        recent.submenu = NSMenu()
        menu.addItem(recent)
        recentRecordingsItem = recent
        menu.addItem(.separator())
        menu.addItem(menuItem("Ouvrir une image ou une vidéo…", #selector(openImage(_:)), symbol: "photo.on.rectangle"))
        menu.addItem(menuItem("Image du presse-papiers", #selector(pasteFromClipboard(_:)), symbol: "doc.on.clipboard"))
        menu.addItem(.separator())
        menu.addItem(menuItem("Réglages…", #selector(showSettings(_:)), key: ",", modifiers: [.command], symbol: "gearshape"))
        menu.addItem(menuItem("Prise en main et autorisations…", #selector(showWelcome(_:)), symbol: "hand.wave"))
        menu.addItem(menuItem("Raccourcis clavier", #selector(showShortcuts(_:)), symbol: "keyboard"))
        menu.addItem(.separator())
        if UpdateChecker.isConfigured {
            menu.addItem(menuItem("Rechercher une mise à jour…", #selector(checkForUpdates(_:))))
        }
        menu.addItem(menuItem("Créer un rapport de diagnostic…", #selector(runDiagnostic(_:))))
        menu.addItem(menuItem("À propos de Cliché", #selector(showAbout(_:))))
        menu.addItem(.separator())
        menu.addItem(menuItem("Quitter Cliché", #selector(quit(_:)), key: "q", modifiers: [.command]))
        statusMenu = menu
        // Pendant un enregistrement, l'icône est un bouton d'arrêt : elle retrouvera son menu à la fin.
        if recorder == nil { statusItem?.menu = menu }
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
        rebuildRecentRecordingsMenu()
        rebuildRecentCapturesMenu()
    }

    private func rebuildRecentCapturesMenu() {
        guard let submenu = recentCapturesItem?.submenu else { return }
        submenu.removeAllItems()
        let history = CaptureHistory.shared
        for entry in history.entries.prefix(8) {
            let item = NSMenuItem(title: HistoryFormat.date(entry.createdAt), action: #selector(openRecentCapture(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.id
            if let thumbnail = history.thumbnail(entry.id) {
                // Vignette de 28 points de haut, aux proportions de la capture.
                let height: CGFloat = 28
                let width = min(64, height * CGFloat(thumbnail.width) / CGFloat(max(thumbnail.height, 1)))
                item.image = NSImage(cgImage: thumbnail, size: NSSize(width: width, height: height))
            }
            submenu.addItem(item)
        }
        if history.entries.isEmpty {
            let empty = AppSettings.shared.historyLimit == 0 ? "L'historique est désactivé (Réglages › Général)" : "Aucune capture"
            submenu.addItem(NSMenuItem(title: empty, action: nil, keyEquivalent: ""))
        }
        submenu.addItem(.separator())
        let all = NSMenuItem(title: "Toutes les captures…", action: #selector(showCaptures(_:)), keyEquivalent: "")
        all.target = self
        submenu.addItem(all)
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
        let all = NSMenuItem(title: "Tous les enregistrements…", action: #selector(showLibrary(_:)), keyEquivalent: "")
        all.target = self
        submenu.addItem(all)
        let reveal = NSMenuItem(title: "Ouvrir le dossier des enregistrements", action: #selector(revealRecordings(_:)), keyEquivalent: "")
        reveal.target = self
        submenu.addItem(reveal)
    }

    // MARK: - Raccourcis globaux (⌃⇧1 à ⌃⇧5 par défaut, modifiables dans les Réglages)

    /// Enregistre les raccourcis des réglages auprès de macOS, puis met les menus à jour.
    private func applyShortcuts() {
        HotKeyCenter.shared.unregisterAll()
        unavailableHotKeys = []
        for action in ShortcutAction.allCases {
            guard let shortcut = AppSettings.shared.shortcut(for: action) else { continue }
            let registered = HotKeyCenter.shared.register(keyCode: Int(shortcut.keyCode), modifiers: Int(shortcut.modifiers)) { [weak self] in
                self?.perform(action)
            }
            if !registered { unavailableHotKeys.append(shortcut.display) }
        }
        rebuildStatusMenu()
        NSApp.mainMenu = MainMenu.build()
    }

    private func perform(_ action: ShortcutAction) {
        switch action {
        case .captureArea: startCapture(.area)
        case .captureWindow: startCapture(.window)
        case .captureScreen: startCapture(.screen)
        case .captureWebPage: startWebPageCapture()
        case .record: toggleRecording()
        }
    }

    // MARK: - Capture

    @objc func captureArea(_ sender: Any?) { startCapture(.area) }
    @objc func captureWindow(_ sender: Any?) { startCapture(.window) }
    @objc func captureScreen(_ sender: Any?) { startCapture(.screen) }
    @objc func captureWebPage(_ sender: Any?) { startWebPageCapture() }

    @objc func captureScreenDelayed(_ sender: NSMenuItem) {
        startCapture(.screen, countdown: sender.tag)
    }

    /// - Parameter countdown: retardateur, en secondes : le temps d'ouvrir un menu ou de survoler un bouton.
    func startCapture(_ mode: CaptureMode, countdown: Int = 0) {
        guard !isCapturing else { return }
        guard ensureScreenRecordingPermission() else { return }
        isCapturing = true
        let capture = {
            ScreenCapture.run(mode) { loaded in
                self.isCapturing = false
                if let loaded { self.deliver(loaded) }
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
    private func deliver(_ loaded: LoadedImage) {
        guard AppSettings.shared.afterCapture == .copy else {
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

    @objc private func openRecentCapture(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        openCapture(id)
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
            RecordingCountdown.run(on: screen, seconds: AppSettings.shared.countdown) { [weak self] finished in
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
        let recorder = ScreenRecorder(target: target, folder: folder, fps: AppSettings.shared.framesPerSecond)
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
        windows.show(.settings, title: "Réglages de Cliché", size: NSSize(width: 560, height: 430)) {
            SettingsView(settings: .shared)
        }
    }

    @objc func showWelcome(_ sender: Any?) {
        windows.show(.welcome, title: "Prise en main", size: NSSize(width: 560, height: 540)) {
            WelcomeView(settings: .shared,
                        onOpenSettings: { [weak self] in self?.showSettings(nil) },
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

    private func showLibrary(tab: LibraryTab) {
        libraryTab.selection = tab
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
    @objc private func runDiagnostic(_ sender: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Créer un rapport de diagnostic ?"
        alert.informativeText = """
        Cliché va se tester pendant une trentaine de secondes : autorisations, capture de chaque écran, \
        éditeur, page web, enregistrement vidéo. Des fenêtres d'essai vont s'ouvrir un instant.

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
        appMenu.addItem(withTitle: "À propos de Cliché", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        add(appMenu, "Réglages…", #selector(AppDelegate.showSettings(_:)), ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Masquer Cliché", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quitter Cliché", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        attach(appMenu, to: main, title: "Cliché")

        let fileMenu = NSMenu(title: "Fichier")
        addAction(fileMenu, .captureArea, #selector(AppDelegate.captureArea(_:)))
        addAction(fileMenu, .captureWindow, #selector(AppDelegate.captureWindow(_:)))
        addAction(fileMenu, .captureScreen, #selector(AppDelegate.captureScreen(_:)))
        addAction(fileMenu, .captureWebPage, #selector(AppDelegate.captureWebPage(_:)))
        addAction(fileMenu, .record, #selector(AppDelegate.recordScreen(_:)), title: "Enregistrer une vidéo de l'écran…")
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
