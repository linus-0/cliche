import AppKit
import AVFoundation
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

    init(document: EditorDocument) {
        self.doc = document
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered,
                              defer: false)
        super.init(window: window)

        window.title = "Cliché"
        if let info = document.recordingInfo, let video = document.video {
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
        window.contentMinSize = NSSize(width: 980, height: 620)

        if let state = document.recording {
            player = RecordingPlayerController(doc: document, state: state)
            installKeyMonitor(state: state)
        }
        let root = EditorView(doc: document,
                              onCopy: { [weak self] in self?.copyImage() },
                              onSave: { [weak self] in self?.saveAs() },
                              onPreview: { [weak self] in self?.showPreview() },
                              onCancelExport: { [weak self] in self?.cancelExport() },
                              player: player)
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        window.contentView = hosting
        window.setContentSize(Self.idealContentSize(for: document))
        window.center()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func idealContentSize(for doc: EditorDocument) -> NSSize {
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let layout = doc.layout()
        let width = layout.size.width / doc.pixelScale + 54 + 268 + 64
        let bar: CGFloat = doc.recording != nil ? EditorView.recordingTimelineHeight : (doc.video == nil ? 0 : 60)
        let height = layout.size.height / doc.pixelScale + 48 + 64 + bar
        return NSSize(width: min(max(width, 980), screen.width * 0.92),
                      height: min(max(height, 620), screen.height * 0.92))
    }

    func windowWillClose(_ notification: Notification) {
        cancelExport() // sinon l'export continuerait sans fenêtre pour l'arrêter
        player?.stop()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        doc.saveRecordingEdit()
        onClose?(self)
    }

    /// Raccourcis de l'éditeur d'enregistrement : Espace (lecture), C (couper), Suppr, flèches (image par image).
    private func installKeyMonitor(state: RecordingEditorState) {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak state] event in
            guard let self, let state, let window = self.window, event.window === window,
                  window.attachedSheet == nil, self.doc.exportProgress == nil,
                  !(window.firstResponder is NSText),
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            let step = event.modifierFlags.contains(.shift) ? 1.0 : 1.0 / 30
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

    // MARK: - Actions (menu Édition / Fichier)

    @objc func copy(_ sender: Any?) {
        copyImage()
    }

    @objc func clicheSave(_ sender: Any?) {
        saveAs()
    }

    @objc func clicheUndo(_ sender: Any?) {
        if let recording = doc.recording { recording.undo() } else { doc.undo() }
    }

    @objc func clicheRedo(_ sender: Any?) {
        if let recording = doc.recording { recording.redo() } else { doc.redo() }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(clicheUndo(_:)): return doc.recording?.canUndo ?? doc.canUndo
        case #selector(clicheRedo(_:)): return doc.recording?.canRedo ?? doc.canRedo
        default: return true
        }
    }

    // MARK: - Export

    func copyImage() {
        if doc.video != nil {
            copyVideo()
            return
        }
        guard let image = doc.renderComposite(opaque: false),
              let png = ImageExport.data(for: image, type: .png, pixelScale: doc.pixelScale) else {
            NSSound.beep()
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareTypes([.png, .tiff], owner: nil)
        pasteboard.setData(png, forType: .png)
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = NSSize(width: CGFloat(image.width) / doc.pixelScale, height: CGFloat(image.height) / doc.pixelScale)
        if let tiff = rep.tiffRepresentation {
            pasteboard.setData(tiff, forType: .tiff)
        }

        if doc.closeAfterCopy {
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
        let choices = isVideo ? ExportChoice.video : ExportChoice.image
        let panel = NSSavePanel()
        let accessory = FormatAccessory(panel: panel,
                                        choices: choices,
                                        defaultsKey: isVideo ? "export.videoFormat" : "export.format")
        let first = accessory.choice
        panel.allowedContentTypes = [first.type]
        panel.nameFieldStringValue = "\(Self.defaultFileName()).\(first.fileExtension)"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.accessoryView = accessory.view
        panel.beginSheetModal(for: window) { [weak self] response in
            let chosen = accessory.choice // garde l'accessoire en vie jusqu'ici
            guard response == .OK, let url = panel.url, let self else { return }
            if isVideo, chosen.type == .gif {
                self.exportGIF(to: url)
            } else if isVideo {
                self.exportVideo(to: url, codec: chosen.codec ?? .h264) { error in
                    if let error {
                        self.reportExportFailure(error)
                    } else {
                        self.doc.showToast("Enregistré : \(url.lastPathComponent)")
                    }
                }
            } else {
                self.write(to: url, type: chosen.type)
            }
        }
    }

    private func write(to url: URL, type: UTType) {
        guard let image = doc.renderComposite(opaque: type == .jpeg),
              let data = ImageExport.data(for: image, type: type, pixelScale: doc.pixelScale) else {
            NSSound.beep()
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            doc.showToast("Enregistré : \(url.lastPathComponent)")
        } catch {
            showError(error)
        }
    }

    // MARK: - Vidéo

    private func exportVideo(to url: URL, codec: VideoCodec, completion: @escaping (Error?) -> Void) {
        guard doc.exportProgress == nil else { return }
        player?.stop()
        doc.exportProgress = 0
        let session = VideoRenderer.export(doc, to: url, codec: codec, progress: { [weak self] value in
            self?.doc.exportProgress = value
        }, completion: { [weak self] error in
            self?.cancelCurrentExport = nil
            self?.doc.exportProgress = nil
            completion(error)
        })
        cancelCurrentExport = session.map { session in { session.cancelExport() } }
    }

    private func exportGIF(to url: URL) {
        guard doc.exportProgress == nil else { return }
        player?.stop()
        doc.exportProgress = 0
        let exporter = GIFExporter.export(doc, to: url, progress: { [weak self] value in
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
            doc.showToast("Export annulé")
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
        exportVideo(to: url, codec: .h264) { [weak self] error in
            guard let self else { return }
            if let error {
                self.reportExportFailure(error)
                return
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([url as NSURL])
            if self.doc.closeAfterCopy {
                NSSound(named: NSSound.Name("Pop"))?.play()
                self.window?.close()
            } else {
                self.doc.showToast("Vidéo copiée : colle-la où tu veux")
            }
        }
    }

    func showPreview() {
        VideoPreviewController.show(doc)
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
    let title: String
    let type: UTType
    let fileExtension: String
    let codec: VideoCodec?

    static let image = [
        ExportChoice(title: "PNG — qualité maximale, transparence", type: .png, fileExtension: "png", codec: nil),
        ExportChoice(title: "JPEG — fichier plus léger", type: .jpeg, fileExtension: "jpg", codec: nil)
    ]

    static let video = [
        ExportChoice(title: "MP4 (H.264) — compatible partout", type: .mpeg4Movie, fileExtension: "mp4", codec: .h264),
        ExportChoice(title: "MP4 (HEVC) — fichier plus léger", type: .mpeg4Movie, fileExtension: "mp4", codec: .hevc),
        ExportChoice(title: "GIF animé — pour les séquences courtes", type: .gif, fileExtension: "gif", codec: nil)
    ]
}

enum ImageExport {
    /// Encode l'image avec la bonne résolution (144 dpi pour du Retina) afin qu'elle
    /// s'affiche à la bonne taille une fois collée ou ouverte.
    static func data(for image: CGImage, type: UTType, pixelScale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil) else {
            return nil
        }
        var properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72 * pixelScale,
            kCGImagePropertyDPIHeight: 72 * pixelScale
        ]
        if type == .jpeg {
            properties[kCGImageDestinationLossyCompressionQuality] = 0.92
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

/// Menu « Format » ajouté au panneau Enregistrer.
@MainActor
final class FormatAccessory: NSObject {
    let view: NSView
    private let popup: NSPopUpButton
    private let choices: [ExportChoice]
    private let defaultsKey: String
    private weak var panel: NSSavePanel?

    var choice: ExportChoice {
        choices[max(0, min(choices.count - 1, popup.indexOfSelectedItem))]
    }

    init(panel: NSSavePanel, choices: [ExportChoice], defaultsKey: String) {
        let button = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26), pullsDown: false)
        button.addItems(withTitles: choices.map { $0.title })
        let stored = UserDefaults.standard.integer(forKey: defaultsKey)
        button.selectItem(at: choices.indices.contains(stored) ? stored : 0)

        let label = NSTextField(labelWithString: "Format :")
        label.sizeToFit()
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 48))
        label.frame.origin = NSPoint(x: 24, y: 16)
        button.frame.origin = NSPoint(x: label.frame.maxX + 8, y: 11)
        container.addSubview(label)
        container.addSubview(button)

        self.panel = panel
        self.popup = button
        self.view = container
        self.choices = choices
        self.defaultsKey = defaultsKey
        super.init()
        button.target = self
        button.action = #selector(formatChanged(_:))
    }

    @objc private func formatChanged(_ sender: Any?) {
        UserDefaults.standard.set(popup.indexOfSelectedItem, forKey: defaultsKey)
        guard let panel else { return }
        let chosen = choice
        panel.allowedContentTypes = [chosen.type]
        let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(base).\(chosen.fileExtension)"
    }
}
