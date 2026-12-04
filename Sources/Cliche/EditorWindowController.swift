import AppKit
import AVFoundation
import Combine
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

final class EditorWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let doc: EditorDocument
    var onClose: ((EditorWindowController) -> Void)?
    /// Annule l'export en cours (MP4 ou GIF).
    private var cancelCurrentExport: (() -> Void)?
    /// Lecture dans l'éditeur, pour un enregistrement d'écran.
    private var player: RecordingPlayerController?
    private var keyMonitor: Any?
    private var scrollMonitor: Any?
    private var historyObserver: AnyCancellable?
    private var modeObserver: AnyCancellable?
    /// Fichiers déposés sur la fenêtre : ils s'ouvrent chacun dans un nouvel éditeur.
    var onOpenFiles: (([URL]) -> Void)?

    init(document: EditorDocument) {
        self.doc = document
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered,
                              defer: false)
        super.init(window: window)

        window.title = "Cliché"
        if let info = document.recordingInfo, !info.isImported, let video = document.video {
            window.title = "Cliché — \(document.recordingFolder?.lastPathComponent ?? "Enregistrement")"
            window.subtitle = "\(info.pixelWidth) × \(info.pixelHeight) px · \(formatTime(video.duration))"
        } else if let video = document.video {
            window.title = "Cliché — \(video.displayName)"
            window.subtitle = "Vidéo · \(document.sourceImage.width) × \(document.sourceImage.height) px · \(formatTime(video.duration))"
        } else {
            window.subtitle = "\(document.image.width) × \(document.image.height) px"
        }
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = Self.minimumContentSize

        if let state = document.recording {
            player = RecordingPlayerController(doc: document, state: state)
            installKeyMonitor(state: state)
            installTimelineScrollMonitor(state: state)
            // Mode « Annoter » : la lecture s'arrête, et l'image à annoter est celle de la tête de lecture.
            modeObserver = document.$videoMode.combineLatest(state.$currentTime)
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak state] mode, time in
                    guard let self, let state, mode == .annotate else { return }
                    if state.isPlaying { state.togglePlay() }
                    let source = state.timeline.sourceTime(output: time)
                    if abs(self.doc.currentTime - source) > 0.0005 { self.doc.seek(to: source) }
                }
        }
        // Une capture gardée dans l'historique y est mise à jour peu après chaque changement.
        if document.historyID != nil, document.video == nil {
            historyObserver = document.objectWillChange
                .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in self?.saveToHistory(withThumbnail: false) }
        }
        var root = EditorView(doc: document,
                              onCopy: { [weak self] in self?.copyImage() },
                              onSave: { [weak self] in self?.saveAs() },
                              onCancelExport: { [weak self] in self?.cancelExport() },
                              player: player)
        root.onCopyText = { [weak self] in self?.clicheCopyText(nil) }
        root.onShare = { [weak self] in self?.clicheShare(nil) }
        root.dragFile = { [weak self] in self?.temporaryImageFile() }
        root.onOpenFiles = { [weak self] urls in self?.onOpenFiles?(urls) }
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        // Vue SwiftUI posée dans une vue ordinaire : vue de contenu de la fenêtre, NSHostingView remettait
        // à zéro sa taille minimale à chaque mise à jour, et la fenêtre se laissait réduire à rien.
        let container = NSView(frame: NSRect(origin: .zero, size: window.contentLayoutRect.size))
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        window.contentView = container
        window.contentMinSize = Self.minimumContentSize
        window.setContentSize(Self.idealContentSize(for: document))
        if let screen = Self.targetScreen {
            // Un peu au-dessus du milieu de l'écran, comme le fait `center()`.
            let visible = screen.visibleFrame
            let frame = window.frame
            window.setFrameOrigin(NSPoint(x: (visible.midX - frame.width / 2).rounded(),
                                          y: (visible.minY + (visible.height - frame.height) * 0.6).rounded()))
        } else {
            window.center()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Écran où ouvrir l'éditeur : celui où se trouve la souris, donc celui où la capture vient d'être faite.
    private static var targetScreen: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    /// Taille minimale du contenu de la fenêtre : la ligne de temps, l'inspecteur, la barre d'outils et
    /// au moins 300 points d'image en mode « Annoter » (voir `EditorLayout`).
    static let minimumContentSize = NSSize(width: 980, height: 620)

    static func idealContentSize(for doc: EditorDocument) -> NSSize {
        let screen = targetScreen?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let layout = doc.layout()
        let picture = CGSize(width: layout.size.width / doc.pixelScale, height: layout.size.height / doc.pixelScale)
        return EditorLayout.idealContentSize(picture: picture, isVideo: doc.recording != nil,
                                             timelineHeight: EditorView.timelineHeight(for: doc), screen: screen)
    }

    /// Filet de sécurité : la taille minimale tient même si quelqu'un la remet à zéro.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let minimum = sender.frameRect(forContentRect: NSRect(origin: .zero, size: Self.minimumContentSize)).size
        return NSSize(width: max(frameSize.width, minimum.width), height: max(frameSize.height, minimum.height))
    }

    func windowWillClose(_ notification: Notification) {
        cancelExport() // sinon l'export continuerait sans fenêtre pour l'arrêter
        player?.stop()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        historyObserver = nil
        modeObserver = nil
        saveToHistory(withThumbnail: true)
        doc.saveRecordingEdit()
        onClose?(self)
    }

    /// Garde la capture dans l'historique telle qu'elle est (annotations, recadrage, cadre).
    /// `withThumbnail` : refait aussi la vignette, à partir de l'image finale.
    func saveToHistory(withThumbnail: Bool) {
        guard let id = doc.historyID, doc.video == nil else { return }
        let thumbnail = withThumbnail ? doc.renderComposite(opaque: false) : nil
        CaptureHistory.shared.save(doc.captureState(), thumbnail: thumbnail, for: id)
    }

    /// Raccourcis de l'éditeur vidéo, en mode « Aperçu » : Espace (lecture), C (couper), Suppr, flèches
    /// (image par image). En mode « Annoter », le clavier est aux outils de dessin.
    private func installKeyMonitor(state: RecordingEditorState) {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak state] event in
            guard let self, let state, let window = self.window, event.window === window,
                  window.attachedSheet == nil, self.doc.exportProgress == nil, !self.doc.isCropping,
                  self.doc.videoMode == .preview,
                  !(window.firstResponder is NSText),
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            // Flèche : une image de l'enregistrement (1/30 ou 1/60 s) ; avec Maj : une seconde.
            let frame = 1.0 / Double(max(self.doc.recordingInfo?.fps ?? 30, 1))
            let step = event.modifierFlags.contains(.shift) ? 1.0 : frame
            if event.charactersIgnoringModifiers?.lowercased() == "c" {
                // C : coupe le passage et le zoom à la tête de lecture.
                if state.cut(atOutput: state.currentTime) {
                    state.selectedSegmentID = nil
                } else {
                    NSSound.beep()
                }
                return nil
            }
            switch event.keyCode {
            case 49: // espace
                state.togglePlay()
            case 51, 117: // retour arrière, suppr
                if let id = state.selectedSegmentID {
                    state.removeZoom(id)
                } else if let id = state.selectedClipID, !state.removeClip(id) {
                    NSSound.beep()
                }
            case 123: // flèche gauche
                state.seek(toOutput: state.currentTime - step)
            case 124: // flèche droite
                state.seek(toOutput: state.currentTime + step)
            default:
                return event
            }
            return nil
        }
    }

    /// Au-dessus de la ligne de temps : pincer ou ⌘ + défilement l'agrandit, le défilement la fait défiler.
    private func installTimelineScrollMonitor(state: RecordingEditorState) {
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self, weak state] event in
            guard let self, let state, let window = self.window, event.window === window,
                  window.attachedSheet == nil, self.doc.exportProgress == nil, !self.doc.isCropping else { return event }
            // La ligne de temps occupe le bas de la fenêtre, à gauche du panneau de réglages.
            let location = event.locationInWindow
            let side: CGFloat = 14
            // En mode « Annoter », la barre d'outils occupe la gauche de la fenêtre.
            let left: CGFloat = self.doc.videoMode == .annotate ? EditorView.toolStripWidth + 1 : 0
            let width = window.frame.width - EditorView.inspectorWidth - left - side * 2
            guard width > 1, location.y >= 0, location.y <= EditorView.timelineHeight(for: self.doc),
                  location.x >= left, location.x <= window.frame.width - EditorView.inspectorWidth else { return event }
            // Instant sous la souris, en fraction de la largeur visible : c'est lui qui reste fixe quand on zoome.
            let anchor = Double(min(max((location.x - left - side) / width, 0), 1))

            if event.type == .magnify {
                state.setTimelineZoom(state.timelineZoom * (1 + Double(event.magnification)), anchor: anchor)
                return nil
            }
            if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
                let step = Double(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)
                state.setTimelineZoom(state.timelineZoom * exp(step), anchor: anchor)
                return nil
            }
            guard state.timelineZoom > 1 else { return event }
            // Geste horizontal du pavé tactile, ou molette (verticale) d'une souris.
            let raw = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
            let points = Double(raw) * (event.hasPreciseScrollingDeltas ? 1 : 10)
            state.setTimelineScroll(state.timelineScroll - points / (Double(width) * state.timelineZoom))
            return nil
        }
    }

    // MARK: - Actions (menu Édition / Fichier)

    @objc func copy(_ sender: Any?) {
        copyImage()
    }

    @objc func clicheSave(_ sender: Any?) {
        saveAs()
    }

    @objc func clicheUndo(_ sender: Any?) {
        doc.undo()
    }

    @objc func clicheRedo(_ sender: Any?) {
        doc.redo()
    }

    @objc func clicheClearAnnotations(_ sender: Any?) {
        doc.clearAll()
    }

    /// Menu Outils : l'outil est porté par l'élément de menu.
    @objc func clicheSelectTool(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let tool = Tool(rawValue: name) else { return }
        // Sur une vidéo, prendre un outil de dessin fait passer en mode « Annoter ».
        if doc.recording != nil, doc.videoMode != .annotate { doc.videoMode = .annotate }
        doc.tool = tool
    }

    @objc func clicheCrop(_ sender: Any?) {
        guard !doc.isCropping else { return }
        if let recording = doc.recording {
            if recording.isPlaying { recording.togglePlay() }
            doc.seek(to: recording.timeline.sourceTime(output: recording.currentTime))
        }
        doc.beginCropping()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(clicheUndo(_:)): return doc.canUndo
        case #selector(clicheRedo(_:)): return doc.canRedo
        case #selector(clicheClearAnnotations(_:)): return !doc.annotations.isEmpty
        case #selector(clicheSelectTool(_:)):
            // Sur une vidéo, l'outil en main ne compte qu'en mode « Annoter ».
            let drawing = doc.recording == nil || doc.videoMode == .annotate
            let current = (menuItem.representedObject as? String) == doc.tool.rawValue
            menuItem.state = current && drawing ? .on : .off
            return !doc.isCropping && doc.exportProgress == nil
        case #selector(clicheCrop(_:)): return !doc.isCropping && doc.exportProgress == nil
        case #selector(clicheCopyText(_:)): return doc.exportProgress == nil
        case #selector(clicheShare(_:)): return doc.exportProgress == nil && !doc.isCropping
        case #selector(clicheDuplicate(_:)), #selector(clicheBringForward(_:)), #selector(clicheSendBackward(_:)),
             #selector(clicheBringToFront(_:)), #selector(clicheSendToBack(_:)):
            return doc.selected != nil && !doc.isCropping
        default: return true
        }
    }

    // MARK: - Export

    func copyImage() {
        if doc.video != nil {
            copyVideo()
            return
        }
        guard let rendered = doc.renderExport(opaque: false, size: AppSettings.shared.copyImageSize),
              ImageExport.copy(rendered.image, pixelScale: rendered.pixelScale) else {
            NSSound.beep()
            return
        }
        if AppSettings.shared.closeAfterCopy {
            NSSound(named: NSSound.Name("Pop"))?.play()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.window?.close()
            }
        } else {
            doc.showToast("Copié dans le presse-papiers")
        }
    }

    func saveAs() {
        guard let window, doc.exportProgress == nil else { return }
        let isVideo = doc.video != nil
        var choices = isVideo ? ExportChoice.video : ExportChoice.image
        if isVideo, exportDuration > GIFExporter.maximumDuration {
            for index in choices.indices where choices[index].type == .gif {
                choices[index].unavailable = "vidéo de plus de \(Int(GIFExporter.maximumDuration)) secondes"
            }
        }
        let panel = NSSavePanel()
        let accessory = FormatAccessory(panel: panel,
                                        choices: choices,
                                        defaultsKey: isVideo ? "export.videoFormat" : "export.format",
                                        sizes: isVideo ? VideoExportSize.allCases.map(\.title) : ImageExportSize.allCases.map(\.title),
                                        sizeDefaultsKey: isVideo ? "export.videoSize" : "export.imageSize")
        let first = accessory.choice
        panel.allowedContentTypes = [first.type]
        panel.nameFieldStringValue = "\(Self.defaultFileName()).\(first.fileExtension)"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.accessoryView = accessory.view
        panel.beginSheetModal(for: window) { [weak self] response in
            let chosen = accessory.choice // garde l'accessoire en vie jusqu'ici
            let sizeIndex = accessory.sizeIndex
            guard response == .OK, let url = panel.url, let self else { return }
            if isVideo, chosen.type == .gif {
                let quality = chosen.gifQuality ?? .net
                self.confirmLongGIF(quality: quality) { self.exportGIF(to: url, quality: quality) }
            } else if isVideo {
                let size = VideoExportSize.allCases.indices.contains(sizeIndex) ? VideoExportSize.allCases[sizeIndex] : .maximum
                self.exportVideo(to: url, codec: chosen.codec ?? .h264, size: size) { error in
                    if let error {
                        self.reportExportFailure(error)
                    } else {
                        self.doc.showToast("Enregistré : \(url.lastPathComponent)\(ImageExport.sizeSuffix(of: url))")
                    }
                }
            } else {
                let size = ImageExportSize.allCases.indices.contains(sizeIndex) ? ImageExportSize.allCases[sizeIndex] : .full
                self.write(to: url, type: chosen.type, size: size)
            }
        }
    }

    private func write(to url: URL, type: UTType, size: ImageExportSize) {
        guard let rendered = doc.renderExport(opaque: type == .jpeg, size: size),
              let data = ImageExport.data(for: rendered.image, type: type, pixelScale: rendered.pixelScale) else {
            NSSound.beep()
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            doc.showToast("Enregistré : \(url.lastPathComponent)\(ImageExport.sizeSuffix(of: url))")
        } catch {
            showError(error)
        }
    }

    // MARK: - Texte, partage, glisser-déposer

    /// Copie le texte lu dans la capture (reconnaissance de texte de macOS).
    @objc func clicheCopyText(_ sender: Any?) {
        let image = doc.image
        doc.showToast("Lecture du texte…", kind: .info)
        Task { @MainActor [weak self] in
            do {
                let text = try await TextRecognition.text(in: image)
                guard let self else { return }
                guard !text.isEmpty else {
                    self.doc.showToast("Aucun texte trouvé dans la capture", kind: .info)
                    return
                }
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
                let lines = text.split(separator: "\n").count
                self.doc.showToast(lines == 1 ? "Texte copié (1 ligne)" : "Texte copié (\(lines) lignes)")
            } catch {
                self?.doc.showToast("La lecture du texte a échoué", kind: .warning)
            }
        }
    }

    /// Image finale écrite dans un fichier temporaire, pour la partager ou la glisser vers une autre app.
    func temporaryImageFile() -> URL? {
        guard doc.video == nil,
              let rendered = doc.renderExport(opaque: false, size: AppSettings.shared.copyImageSize),
              let data = ImageExport.data(for: rendered.image, type: .png, pixelScale: rendered.pixelScale) else { return nil }
        let folder = TemporaryFiles.clipboard
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(Self.defaultFileName()).png")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    /// Menu Partager de macOS (AirDrop, Mail, Messages…), pour l'image ou la vidéo finale.
    @objc func clicheShare(_ sender: Any?) {
        guard doc.exportProgress == nil else { return }
        if doc.video == nil {
            guard let url = temporaryImageFile() else {
                NSSound.beep()
                return
            }
            showSharePicker(for: url)
            return
        }
        // Une vidéo doit d'abord être exportée.
        let folder = TemporaryFiles.clipboard
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(Self.defaultFileName()).mp4")
        exportVideo(to: url, codec: .h264, size: AppSettings.shared.copyVideoSize) { [weak self] error in
            if let error {
                self?.reportExportFailure(error)
            } else {
                self?.showSharePicker(for: url)
            }
        }
    }

    private func showSharePicker(for url: URL) {
        guard let content = window?.contentView else { return }
        // Ancré en haut à droite de la fenêtre, là où se trouvent les boutons d'export.
        let top = content.isFlipped ? content.bounds.minY + 44 : content.bounds.maxY - 44
        let anchor = NSRect(x: content.bounds.maxX - 180, y: top, width: 1, height: 1)
        NSSharingServicePicker(items: [url]).show(relativeTo: anchor, of: content, preferredEdge: .minY)
    }

    // MARK: - Annotations (menu Édition)

    @objc func clicheDuplicate(_ sender: Any?) {
        doc.duplicateSelected()
    }

    @objc func clicheBringForward(_ sender: Any?) { doc.moveSelected(.forward) }
    @objc func clicheSendBackward(_ sender: Any?) { doc.moveSelected(.backward) }
    @objc func clicheBringToFront(_ sender: Any?) { doc.moveSelected(.front) }
    @objc func clicheSendToBack(_ sender: Any?) { doc.moveSelected(.back) }

    // MARK: - Vidéo

    private func exportVideo(to url: URL, codec: VideoCodec, size: VideoExportSize,
                             completion: @escaping (Error?) -> Void) {
        guard doc.exportProgress == nil else { return }
        player?.stop()
        doc.exportProgress = 0
        let finish: (Error?) -> Void = { [weak self] error in
            self?.cancelCurrentExport = nil
            self?.doc.exportProgress = nil
            completion(error)
        }
        let progress: (Double) -> Void = { [weak self] value in
            // Après la fin (ou une annulation), plus rien ne doit rallumer la barre d'avancement.
            guard let self, self.doc.exportProgress != nil else { return }
            self.doc.exportProgress = value
        }
        // Encodage au débit choisi dans Réglages › Export.
        let task = VideoExporter.export(doc, to: url, codec: codec, size: size, quality: AppSettings.shared.videoQuality,
                                        progress: progress, completion: { [weak self] error in
            guard let self, let error, !Self.isCancellation(error) else {
                finish(error)
                return
            }
            // L'encodage réglé a échoué : plutôt que de laisser sans fichier, on laisse macOS encoder à sa
            // façon (fichier plus lourd). La raison de l'échec reste visible dans le rapport de diagnostic.
            NSLog("Cliché : export au débit choisi en échec (%@) ; nouvel essai avec l'export de macOS", error.localizedDescription)
            self.doc.exportProgress = 0
            let session = VideoRenderer.export(self.doc, to: url, codec: codec, size: size,
                                               progress: progress, completion: finish)
            self.cancelCurrentExport = session.map { session in { session.cancelExport() } }
        })
        if doc.exportProgress != nil, cancelCurrentExport == nil {
            cancelCurrentExport = task.map { task in { task.cancel() } }
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if case VideoError.cancelled = error { return true }
        return false
    }

    /// Durée de la vidéo qui serait exportée, en secondes.
    private var exportDuration: Double {
        doc.recording?.outputDuration ?? max(0, doc.trimEnd - doc.trimStart)
    }

    /// Un GIF long pèse très lourd : au-delà de 30 secondes, on demande confirmation.
    private func confirmLongGIF(quality: GIFQuality, _ proceed: @escaping () -> Void) {
        let duration = exportDuration
        guard duration > GIFExporter.comfortableDuration, let window else {
            proceed()
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Ce GIF risque d'être lourd"
        alert.informativeText = """
        La vidéo dure \(formatTime(duration)), soit \(Int(duration * quality.framesPerSecond)) images. \
        Un GIF aussi long peut dépasser 10 Mo, surtout avec des zooms. Pour une vidéo de cette durée, le MP4 est \
        beaucoup plus léger et de meilleure qualité.
        """
        alert.addButton(withTitle: "Exporter quand même")
        alert.addButton(withTitle: "Annuler")
        // Différé : le panneau d'enregistrement est encore en train de se refermer.
        DispatchQueue.main.async {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { proceed() }
            }
        }
    }

    private func exportGIF(to url: URL, quality: GIFQuality) {
        guard doc.exportProgress == nil else { return }
        player?.stop()
        doc.exportProgress = 0
        let exporter = GIFExporter.export(doc, to: url, quality: quality, progress: { [weak self] value in
            self?.doc.exportProgress = value
        }, completion: { [weak self] error in
            guard let self else { return }
            self.cancelCurrentExport = nil
            self.doc.exportProgress = nil
            if let error {
                self.reportExportFailure(error)
            } else {
                self.doc.showToast("Enregistré : \(url.lastPathComponent)")
            }
        })
        cancelCurrentExport = exporter.map { exporter in { exporter.cancel() } }
    }

    func cancelExport() {
        cancelCurrentExport?()
    }

    private func reportExportFailure(_ error: Error) {
        if case VideoError.cancelled = error {
            doc.showToast("Export annulé", kind: .info)
        } else {
            showError(error)
        }
    }

    /// Copie la vidéo finale comme fichier : elle se colle telle quelle dans Slack, Mail, le Finder…
    private func copyVideo() {
        let folder = TemporaryFiles.clipboard
        // Une seule vidéo tient dans le presse-papiers : les précédentes ne servent plus.
        // (On épargne les fichiers récents : un autre éditeur est peut-être en train d'exporter.)
        TemporaryFiles.removeFiles(in: folder, olderThan: 60)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(Self.defaultFileName()).mp4")
        exportVideo(to: url, codec: .h264, size: AppSettings.shared.copyVideoSize) { [weak self] error in
            guard let self else { return }
            if let error {
                self.reportExportFailure(error)
                return
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([url as NSURL])
            if AppSettings.shared.closeAfterCopy {
                NSSound(named: NSSound.Name("Pop"))?.play()
                self.window?.close()
            } else {
                self.doc.showToast("Vidéo copiée\(ImageExport.sizeSuffix(of: url)) : colle-la où tu veux")
            }
        }
    }

    private func showError(_ error: Error) {
        if let window {
            NSAlert(error: error).beginSheetModal(for: window)
        } else {
            NSAlert(error: error).runModal()
        }
    }

    static func defaultFileName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "yyyy-MM-dd 'à' HH.mm.ss"
        return "Cliché \(formatter.string(from: Date()))"
    }
}

// MARK: - Encodage

struct ExportChoice {
    /// Identifiant stable, mémorisé d'une fois sur l'autre (ne jamais le changer).
    let id: String
    let title: String
    let type: UTType
    let fileExtension: String
    var codec: VideoCodec? = nil
    var gifQuality: GIFQuality? = nil
    /// Raison pour laquelle ce format ne peut pas être choisi cette fois-ci (nil : il est disponible).
    var unavailable: String?

    /// Les versions précédentes mémorisaient le rang du format dans ces listes : les premières entrées
    /// gardent donc leur place, et une nouvelle entrée s'ajoute à la fin.
    static let image = [
        ExportChoice(id: "png", title: "PNG — qualité maximale, transparence", type: .png, fileExtension: "png"),
        ExportChoice(id: "jpeg", title: "JPEG — fichier plus léger", type: .jpeg, fileExtension: "jpg")
    ]

    static let video = [
        ExportChoice(id: "mp4-h264", title: "MP4 (H.264) — compatible partout", type: .mpeg4Movie,
                     fileExtension: "mp4", codec: .h264),
        ExportChoice(id: "mp4-hevc", title: "MP4 (HEVC) — fichier plus léger", type: .mpeg4Movie,
                     fileExtension: "mp4", codec: .hevc),
        ExportChoice(id: "gif", title: "GIF animé — net, 15 images/s", type: .gif, fileExtension: "gif",
                     gifQuality: .net),
        ExportChoice(id: "gif-leger", title: "GIF animé — léger, 10 images/s", type: .gif, fileExtension: "gif",
                     gifQuality: .léger)
    ]

    /// Rang dans `choices` du format mémorisé sous `key` : un identifiant, ou (versions précédentes)
    /// directement un rang. nil si rien de reconnu n'est mémorisé.
    static func storedIndex(in choices: [ExportChoice], key: String, defaults: UserDefaults = .standard) -> Int? {
        switch defaults.object(forKey: key) {
        case let id as String:
            return choices.firstIndex { $0.id == id }
        case let number as NSNumber:
            return choices.indices.contains(number.intValue) ? number.intValue : nil
        default:
            return nil
        }
    }
}

enum ImageExport {
    /// Encode l'image avec la bonne résolution (144 dpi pour du Retina) afin qu'elle
    /// s'affiche à la bonne taille une fois collée ou ouverte.
    static func data(for image: CGImage, type: UTType, pixelScale: CGFloat,
                     jpegQuality: Double = AppSettings.shared.jpegQuality) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil) else {
            return nil
        }
        var properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72 * pixelScale,
            kCGImagePropertyDPIHeight: 72 * pixelScale
        ]
        if type == .jpeg {
            properties[kCGImageDestinationLossyCompressionQuality] = min(max(jpegQuality, 0.1), 1)
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// Met l'image dans le presse-papiers (PNG, et TIFF pour les apps qui ne lisent que lui).
    @discardableResult
    static func copy(_ image: CGImage, pixelScale: CGFloat, to pasteboard: NSPasteboard = .general) -> Bool {
        guard let png = data(for: image, type: .png, pixelScale: pixelScale) else { return false }
        pasteboard.clearContents()
        pasteboard.declareTypes([.png, .tiff], owner: nil)
        pasteboard.setData(png, forType: .png)
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = NSSize(width: CGFloat(image.width) / pixelScale, height: CGFloat(image.height) / pixelScale)
        if let tiff = rep.tiffRepresentation {
            pasteboard.setData(tiff, forType: .tiff)
        }
        return true
    }

    /// « 840 Ko », « 12,4 Mo ».
    static func sizeText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    /// « (12,4 Mo) » précédé d'une espace, pour compléter une notification ; vide si le fichier est illisible.
    static func sizeSuffix(of url: URL) -> String {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0 else { return "" }
        return " (\(sizeText(Int64(size))))"
    }
}

/// Menus « Format » et « Taille » ajoutés au panneau Enregistrer.
@MainActor
final class FormatAccessory: NSObject {
    let view: NSView
    private let popup: NSPopUpButton
    private let sizePopup: NSPopUpButton
    private let choices: [ExportChoice]
    private let defaultsKey: String
    private let sizeDefaultsKey: String
    private weak var panel: NSSavePanel?

    var choice: ExportChoice {
        choices[max(0, min(choices.count - 1, popup.indexOfSelectedItem))]
    }

    /// Rang de la taille choisie dans la liste `sizes`.
    var sizeIndex: Int {
        max(0, sizePopup.indexOfSelectedItem)
    }

    /// - Parameters:
    ///   - sizes: titres des tailles proposées (images : pleine définition, 1×, web ; vidéos : maximale, 1080p, 720p).
    init(panel: NSSavePanel, choices: [ExportChoice], defaultsKey: String, sizes: [String], sizeDefaultsKey: String) {
        let button = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 340, height: 26), pullsDown: false)
        button.autoenablesItems = false
        button.addItems(withTitles: choices.map { choice in
            choice.unavailable.map { "\(choice.title) (indisponible : \($0))" } ?? choice.title
        })
        for (index, choice) in choices.enumerated() where choice.unavailable != nil {
            button.item(at: index)?.isEnabled = false
        }
        // Le format choisi la dernière fois, sauf s'il est indisponible cette fois-ci.
        let stored = ExportChoice.storedIndex(in: choices, key: defaultsKey)
        let available = choices.indices.first { choices[$0].unavailable == nil } ?? 0
        if let stored, choices[stored].unavailable == nil {
            button.selectItem(at: stored)
        } else {
            button.selectItem(at: available)
        }

        let sizeButton = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 340, height: 26), pullsDown: false)
        sizeButton.addItems(withTitles: sizes)
        let storedSize = UserDefaults.standard.integer(forKey: sizeDefaultsKey)
        sizeButton.selectItem(at: sizes.indices.contains(storedSize) ? storedSize : 0)

        let label = NSTextField(labelWithString: "Format :")
        label.sizeToFit()
        let sizeLabel = NSTextField(labelWithString: "Taille :")
        sizeLabel.sizeToFit()
        let column = max(label.frame.width, sizeLabel.frame.width)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 82))
        label.frame.origin = NSPoint(x: 24 + column - label.frame.width, y: 50)
        button.frame.origin = NSPoint(x: 24 + column + 8, y: 45)
        sizeLabel.frame.origin = NSPoint(x: 24 + column - sizeLabel.frame.width, y: 16)
        sizeButton.frame.origin = NSPoint(x: 24 + column + 8, y: 11)
        container.addSubview(label)
        container.addSubview(button)
        container.addSubview(sizeLabel)
        container.addSubview(sizeButton)

        self.panel = panel
        self.popup = button
        self.sizePopup = sizeButton
        self.view = container
        self.choices = choices
        self.defaultsKey = defaultsKey
        self.sizeDefaultsKey = sizeDefaultsKey
        super.init()
        button.target = self
        button.action = #selector(formatChanged(_:))
        sizeButton.target = self
        sizeButton.action = #selector(sizeChanged(_:))
        // Un GIF a sa propre taille (1000 px au plus) : le menu Taille ne s'y applique pas.
        sizeButton.isEnabled = choice.type != .gif
    }

    @objc private func sizeChanged(_ sender: Any?) {
        UserDefaults.standard.set(sizePopup.indexOfSelectedItem, forKey: sizeDefaultsKey)
    }

    @objc private func formatChanged(_ sender: Any?) {
        UserDefaults.standard.set(choice.id, forKey: defaultsKey)
        guard let panel else { return }
        let chosen = choice
        panel.allowedContentTypes = [chosen.type]
        let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(base).\(chosen.fileExtension)"
        sizePopup.isEnabled = chosen.type != .gif
    }
}
