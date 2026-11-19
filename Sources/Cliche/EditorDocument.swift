import AppKit
import Combine
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct CanvasLayout {
    /// Taille de l'image finale, en pixels.
    var size: CGSize
    /// Position de la capture dans l'image finale, en pixels.
    var imageRect: CGRect
}

/// Message bref affiché en bas de l'éditeur.
struct ToastMessage: Equatable {
    enum Kind {
        /// Action réussie (copié, enregistré…).
        case success
        /// Simple information (rien à faire, export annulé…).
        case info
        case warning
    }

    var text: String
    var kind: Kind = .success

    var symbol: String {
        switch kind {
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        }
    }
}

/// Tout ce qu'une annulation doit pouvoir remettre en place.
struct DocumentSnapshot: Equatable {
    /// Dans le repère de l'image d'origine (avant recadrage) : un recadrage fait entre-temps
    /// ne décale donc pas les annotations qu'on restaure.
    var annotations: [Annotation]
    var crop: CropInsets
    var style: FrameStyle
    /// Montage d'un enregistrement d'écran (nil pour une image ou une vidéo importée).
    var edit: RecordingEdit?
}

/// État d'une fenêtre d'édition : la capture, ses annotations et le style du cadre.
/// Toutes les coordonnées d'annotation sont en pixels de la capture, origine en haut à gauche.
final class EditorDocument: ObservableObject {
    private enum Keys {
        static let background = "style.background"
        static let backgroundImage = "style.backgroundImage"
        static let padding = "style.padding"
        static let radius = "style.radius"
        static let shadow = "style.shadow"
        static let aspect = "style.aspect"
        static let color = "annotation.color"
        static let size = "annotation.size"
        static let filled = "annotation.filled"
        static let tool = "annotation.tool"
    }

    /// Image d'origine complète (pour une vidéo : l'image affichée à l'instant courant).
    @Published private(set) var sourceImage: CGImage
    /// Image après recadrage : c'est elle qui est mise en forme et annotée.
    @Published private(set) var image: CGImage
    @Published private(set) var cropInsets = CropInsets.zero
    /// Pixels par point (2 pour une capture Retina). Sert à dimensionner traits, textes et marges.
    let pixelScale: CGFloat
    var imageSize: CGSize { CGSize(width: image.width, height: image.height) }
    var sourceSize: CGSize { CGSize(width: sourceImage.width, height: sourceImage.height) }

    /// Rectangle conservé dans l'image d'origine (origine en haut à gauche).
    var cropRect: CGRect {
        CGRect(x: cropInsets.left,
               y: cropInsets.top,
               width: sourceImage.width - cropInsets.left - cropInsets.right,
               height: sourceImage.height - cropInsets.top - cropInsets.bottom)
    }

    // Vidéo (nil pour une image)
    let video: VideoSource?
    @Published private(set) var currentTime: Double = 0
    @Published var trimStart: Double = 0
    @Published var trimEnd: Double = 0
    @Published var muted = false
    /// Progression d'un export vidéo en cours (nil sinon).
    @Published var exportProgress: Double?
    private var frameTask: Task<Void, Never>?
    private var pendingTime: Double?

    // Enregistrement d'écran (nil pour une image ou une vidéo importée)
    /// Montage : passages gardés, zooms, réglages du curseur, tête de lecture.
    let recording: RecordingEditorState?
    let recordingInfo: RecordingInfo?
    /// Dossier de l'enregistrement : le montage y est sauvegardé au fil de l'eau.
    let recordingFolder: URL?
    /// Images des curseurs vus pendant l'enregistrement, préparées une fois.
    let cursorImages: [Int: CursorImage]
    /// Vignettes de la vidéo, pour la ligne de temps d'un enregistrement.
    let filmstrip: Filmstrip?
    private var recordingObservers = Set<AnyCancellable>()

    // Annotations
    @Published var annotations: [Annotation] = []
    @Published var selectedID: UUID? {
        didSet { syncStyleFromSelection() }
    }
    @Published var tool: Tool = .rectangle {
        didSet {
            UserDefaults.standard.set(tool.rawValue, forKey: Keys.tool)
            if tool != oldValue { selectedID = nil }
        }
    }
    @Published private(set) var color: RGBA
    @Published private(set) var sizeLevel: Int
    @Published private(set) var filled: Bool
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published var toast: ToastMessage?

    // Cadre
    @Published var background: Background {
        didSet { UserDefaults.standard.set(background.storageString, forKey: Keys.background) }
    }
    /// Image de fond perso en cours, et son identifiant dans `BackgroundLibrary`.
    @Published var backgroundImage: CGImage?
    @Published private(set) var backgroundImageID: String? {
        didSet { UserDefaults.standard.set(backgroundImageID, forKey: Keys.backgroundImage) }
    }
    @Published var padding: Double {
        didSet { UserDefaults.standard.set(padding, forKey: Keys.padding) }
    }
    @Published var cornerRadius: Double {
        didSet { UserDefaults.standard.set(cornerRadius, forKey: Keys.radius) }
    }
    @Published var shadow: Double {
        didSet { UserDefaults.standard.set(shadow, forKey: Keys.shadow) }
    }
    @Published var aspect: AspectPreset {
        didSet { UserDefaults.standard.set(aspect.rawValue, forKey: Keys.aspect) }
    }

    private var undoStack: [DocumentSnapshot] = [] {
        didSet { undoAvailabilityChanged() }
    }
    private var redoStack: [DocumentSnapshot] = [] {
        didSet { undoAvailabilityChanged() }
    }
    /// Réglage en cours de modification continue (curseur qu'on glisse) : voir `pushUndo(grouping:)`.
    private var undoGroupKey: String?
    private var undoGroupDate = Date.distantPast
    /// Capture floutée / pixellisée, calculée une fois par force (S, M, L, XL).
    private var blurCache: [Int: CGImage] = [:]
    private var pixelCache: [Int: CGImage] = [:]
    private var toastToken = 0
    private static let ciContext = CIContext(options: nil)

    convenience init(video: VideoSource, firstFrame: CGImage) {
        self.init(image: firstFrame, pixelScale: video.guessedPixelScale, video: video)
        self.trimEnd = video.duration
    }

    /// Enregistrement d'écran fait par Cliché. `edit` : montage sauvegardé lors d'une ouverture précédente.
    convenience init(video: VideoSource, firstFrame: CGImage, info: RecordingInfo, track: CursorTrack,
                     folder: URL?, edit: RecordingEdit? = nil) {
        var initial = edit ?? RecordingEdit(zoom: RecordingStore.defaultZoom, cursor: RecordingStore.defaultCursor)
        if edit == nil {
            // Premier montage : un zoom sur chaque groupe de clics.
            initial.segments = AutoZoom.segments(clicks: track.clicks, duration: video.duration, settings: initial.zoom)
        }
        let state = RecordingEditorState(duration: video.duration, track: track, edit: initial)
        state.autoZoomProvider = { settings in
            AutoZoom.segments(clicks: track.clicks, duration: video.duration, settings: settings)
        }
        self.init(image: firstFrame, pixelScale: CGFloat(info.scale), video: video,
                  recording: state, recordingInfo: info, recordingFolder: folder)
        self.trimEnd = video.duration
        observeRecording(state)
    }

    init(image: CGImage, pixelScale: CGFloat, video: VideoSource? = nil,
         recording: RecordingEditorState? = nil, recordingInfo: RecordingInfo? = nil, recordingFolder: URL? = nil) {
        self.sourceImage = image
        self.image = image
        self.pixelScale = max(1, pixelScale)
        self.video = video
        self.recording = recording
        self.recordingInfo = recordingInfo
        self.recordingFolder = recordingFolder
        self.cursorImages = recording.map { CursorImageLibrary.images(for: $0.track) } ?? [:]
        if recording != nil, let video {
            self.filmstrip = Filmstrip(video: video)
        } else {
            self.filmstrip = nil
        }

        let defaults = UserDefaults.standard
        self.color = RGBA(hexString: defaults.string(forKey: Keys.color) ?? "") ?? RGBA.annotationPalette[0]
        self.sizeLevel = defaults.object(forKey: Keys.size) as? Int ?? 1
        self.filled = defaults.bool(forKey: Keys.filled)
        var storedBackground = Background(storage: defaults.string(forKey: Keys.background) ?? "gradient:0")
        // L'image de fond perso de la dernière fois, si elle est toujours dans la bibliothèque.
        var storedPicture: (image: CGImage, id: String)?
        if storedBackground == .image {
            if let id = defaults.string(forKey: Keys.backgroundImage), let picture = BackgroundLibrary.shared.image(id) {
                storedPicture = (picture, id)
            } else {
                storedBackground = .gradient(0)
            }
        }
        self.background = storedBackground
        self.padding = defaults.object(forKey: Keys.padding) as? Double ?? 64
        self.cornerRadius = defaults.object(forKey: Keys.radius) as? Double ?? 12
        self.shadow = defaults.object(forKey: Keys.shadow) as? Double ?? 0.5
        self.aspect = AspectPreset(rawValue: defaults.string(forKey: Keys.aspect) ?? "") ?? .auto
        self.tool = Tool(rawValue: defaults.string(forKey: Keys.tool) ?? "") ?? .rectangle
        if let storedPicture {
            self.backgroundImage = storedPicture.image
            self.backgroundImageID = storedPicture.id
        }

        // Une seule pile d'annulation pour le montage, le cadre, le recadrage et les annotations.
        recording?.undoHooks = RecordingEditorState.UndoHooks(
            register: { [weak self] in self?.pushUndo() },
            undo: { [weak self] in self?.undo() },
            redo: { [weak self] in self?.redo() }
        )
    }

    /// Sauvegarde le montage peu après chaque changement, et retient les réglages pour la prochaine fois.
    private func observeRecording(_ state: RecordingEditorState) {
        state.$edit
            .dropFirst()
            .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
            .sink { [weak self] edit in
                RecordingStore.defaultZoom = edit.zoom
                RecordingStore.defaultCursor = edit.cursor
                if let folder = self?.recordingFolder { RecordingStore.save(edit, in: folder) }
            }
            .store(in: &recordingObservers)
    }

    /// Sauvegarde immédiate (à la fermeture de la fenêtre).
    func saveRecordingEdit() {
        guard let recording, let recordingFolder else { return }
        RecordingStore.save(recording.edit, in: recordingFolder)
    }

    // MARK: - Recadrage

    func setCrop(_ requested: CropInsets) {
        let w = sourceImage.width
        let h = sourceImage.height
        let minimum = 16
        var c = requested
        c.left = max(0, min(c.left, w - minimum))
        c.right = max(0, min(c.right, w - minimum - c.left))
        c.top = max(0, min(c.top, h - minimum))
        c.bottom = max(0, min(c.bottom, h - minimum - c.top))
        guard c != cropInsets else { return }
        pushUndo(grouping: "recadrage")
        // Les annotations restent collées au contenu quand on rogne le bord gauche ou haut.
        let dx = CGFloat(cropInsets.left - c.left)
        let dy = CGFloat(cropInsets.top - c.top)
        if dx != 0 || dy != 0 {
            for i in annotations.indices { annotations[i].translate(dx: dx, dy: dy) }
        }
        cropInsets = c
        refreshImage()
    }

    /// Retire automatiquement les bandes noires / bordures unies.
    func autoCrop() {
        if let video {
            Task { @MainActor [weak self] in
                let frames = await video.sampleFrames(count: 6)
                guard let self else { return }
                self.applyDetected(BorderDetector.detect(frames))
            }
        } else {
            applyDetected(BorderDetector.detect([sourceImage]))
        }
    }

    private func applyDetected(_ insets: CropInsets) {
        if insets.isZero {
            showToast("Aucune bordure détectée", kind: .info)
        } else {
            setCrop(insets)
            showToast("Bordures retirées")
        }
    }

    private func refreshImage() {
        let rect = cropRect
        if rect == CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height) {
            image = sourceImage
        } else {
            image = sourceImage.cropping(to: rect) ?? sourceImage
        }
        blurCache = [:]
        pixelCache = [:]
    }

    // MARK: - Recadrage à la souris

    /// Recadrage en cours de réglage à la souris : rectangle gardé, en pixels de l'image d'origine
    /// (origine en haut à gauche). nil hors de ce mode.
    @Published var cropDraft: CGRect?

    var isCropping: Bool { cropDraft != nil }

    func beginCropping() {
        selectedID = nil
        cropDraft = cropRect
    }

    func applyCropDraft() {
        guard let draft = cropDraft else { return }
        cropDraft = nil
        setCrop(CropMath.insets(for: draft, in: sourceSize))
    }

    func cancelCropping() {
        cropDraft = nil
    }

    // MARK: - Vidéo

    /// Affiche l'image de la vidéo à l'instant `seconds` (les demandes rapprochées sont regroupées).
    func seek(to seconds: Double) {
        guard let video else { return }
        currentTime = max(0, min(seconds, video.duration))
        pendingTime = currentTime
        guard frameTask == nil else { return }
        frameTask = Task { @MainActor [weak self] in
            while let self = self, let time = self.pendingTime {
                self.pendingTime = nil
                if let frame = await video.frame(at: time) {
                    self.replaceSourceFrame(frame)
                }
            }
            self?.frameTask = nil
        }
    }

    private func replaceSourceFrame(_ frame: CGImage) {
        let sameSize = frame.width == sourceImage.width && frame.height == sourceImage.height
        sourceImage = frame
        if !sameSize { cropInsets = .zero }
        refreshImage()
    }

    func setTrimStartHere() {
        trimStart = min(currentTime, max(0, trimEnd - 0.1))
    }

    func setTrimEndHere() {
        trimEnd = max(currentTime, trimStart + 0.1)
    }

    func resetTrim() {
        trimStart = 0
        trimEnd = video?.duration ?? 0
    }

    // MARK: - Style des annotations

    func setColor(_ newColor: RGBA) {
        color = newColor
        UserDefaults.standard.set(newColor.hexString, forKey: Keys.color)
        modifySelected(ifKind: \.usesColor) { $0.color = newColor }
    }

    func setSize(_ level: Int) {
        sizeLevel = level
        UserDefaults.standard.set(level, forKey: Keys.size)
        modifySelected(ifKind: \.usesSize) { $0.size = level }
    }

    func setFilled(_ value: Bool) {
        filled = value
        UserDefaults.standard.set(value, forKey: Keys.filled)
        modifySelected(ifKind: \.usesFill) { $0.filled = value }
    }

    /// Applique le réglage à l'annotation sélectionnée, si son genre s'en sert.
    private func modifySelected(ifKind capability: KeyPath<Tool, Bool>, _ change: (inout Annotation) -> Void) {
        guard let id = selectedID, let position = index(of: id),
              annotations[position].kind[keyPath: capability] else { return }
        var updated = annotations[position]
        change(&updated)
        guard updated != annotations[position] else { return }
        pushUndo()
        annotations[position] = updated
    }

    /// La barre du haut reprend le style de l'annotation sélectionnée.
    private func syncStyleFromSelection() {
        guard let a = selected else { return }
        if a.kind.usesColor { color = a.color }
        if a.kind.usesSize { sizeLevel = a.size }
        if a.kind.usesFill { filled = a.filled }
    }

    // MARK: - Annotations

    var selected: Annotation? {
        guard let id = selectedID else { return nil }
        return annotation(id)
    }

    func index(of id: UUID) -> Int? {
        annotations.firstIndex { $0.id == id }
    }

    func annotation(_ id: UUID) -> Annotation? {
        annotations.first { $0.id == id }
    }

    func newAnnotation(kind: Tool) -> Annotation {
        // Une couleur perso qui sert vraiment rejoint les pastilles de la barre du haut.
        if kind.usesColor { AppSettings.shared.rememberColor(color) }
        return Annotation(kind: kind, color: color, size: sizeLevel, filled: filled)
    }

    func add(_ annotation: Annotation) {
        annotations.append(annotation)
    }

    func update(_ id: UUID, _ change: (inout Annotation) -> Void) {
        guard let position = index(of: id) else { return }
        change(&annotations[position])
    }

    func remove(_ id: UUID) {
        annotations.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
    }

    func deleteSelected() {
        guard let id = selectedID, index(of: id) != nil else { return }
        pushUndo()
        remove(id)
    }

    func clearAll() {
        guard !annotations.isEmpty else { return }
        pushUndo()
        annotations.removeAll()
        selectedID = nil
    }

    func nextStepNumber() -> Int {
        (annotations.filter { $0.kind == .step }.map { $0.number }.max() ?? 0) + 1
    }

    /// Annotation la plus haute sous le point (les zones focus/flou passent en dernier).
    func hitTest(_ point: CGPoint, tolerance: CGFloat) -> Annotation? {
        for a in annotations.reversed() where !a.kind.isRegion {
            if Renderer.hits(a, point, tolerance: tolerance, scale: pixelScale) { return a }
        }
        for a in annotations.reversed() where a.kind.isRegion {
            if Renderer.hits(a, point, tolerance: tolerance, scale: pixelScale) { return a }
        }
        return nil
    }

    // MARK: - Cadre

    /// Fond, marge, coins, ombre et format, lus et modifiés d'un bloc.
    var style: FrameStyle {
        get {
            FrameStyle(background: background, backgroundImageID: background == .image ? backgroundImageID : nil,
                       padding: padding, cornerRadius: cornerRadius, shadow: shadow, aspect: aspect)
        }
        set {
            // L'image d'abord : elle doit être en place quand le fond passe à « image ».
            if newValue.background == .image, let id = newValue.backgroundImageID, id != backgroundImageID,
               let picture = BackgroundLibrary.shared.image(id) {
                backgroundImage = picture
                backgroundImageID = id
            }
            if background != newValue.background { background = newValue.background }
            if padding != newValue.padding { padding = newValue.padding }
            if cornerRadius != newValue.cornerRadius { cornerRadius = newValue.cornerRadius }
            if shadow != newValue.shadow { shadow = newValue.shadow }
            if aspect != newValue.aspect { aspect = newValue.aspect }
        }
    }

    /// Prend pour fond une image de la bibliothèque.
    func setBackgroundImage(id: String) {
        updateStyle("fond") {
            $0.background = .image
            $0.backgroundImageID = id
        }
    }

    /// Applique un préréglage de style (et ses couleurs perso, s'il en a).
    func applyPreset(_ preset: StylePreset) {
        updateStyle("préréglage") { $0 = preset.style }
        if let palette = preset.palette { AppSettings.shared.setCustomColors(palette) }
    }

    /// Modifie le cadre depuis l'interface, de façon annulable. `key` nomme le réglage : des changements
    /// rapprochés du même réglage (un curseur qu'on glisse) ne font qu'une seule annulation.
    func updateStyle(_ key: String, _ change: (inout FrameStyle) -> Void) {
        var next = style
        change(&next)
        guard next != style else { return }
        pushUndo(grouping: "cadre." + key)
        style = next
    }

    // MARK: - Annuler / Rétablir

    func pushUndo() {
        undoStack.append(snapshot())
        if undoStack.count > 150 { undoStack.removeFirst() }
        redoStack.removeAll()
        undoGroupKey = nil
    }

    /// Pour un réglage continu : n'enregistre un point d'annulation qu'au premier changement d'une série
    /// (même réglage, moins d'une seconde d'écart, et rien d'autre modifié entre-temps).
    func pushUndo(grouping key: String) {
        let now = Date()
        if undoGroupKey == key, now.timeIntervalSince(undoGroupDate) < 1 {
            undoGroupDate = now
            return
        }
        pushUndo()
        undoGroupKey = key
        undoGroupDate = now
    }

    private func snapshot() -> DocumentSnapshot {
        DocumentSnapshot(annotations: shifted(annotations, dx: CGFloat(cropInsets.left), dy: CGFloat(cropInsets.top)),
                         crop: cropInsets,
                         style: style,
                         edit: recording?.edit)
    }

    private func restore(_ snapshot: DocumentSnapshot) {
        if style != snapshot.style { style = snapshot.style }
        if cropInsets != snapshot.crop {
            cropInsets = snapshot.crop
            refreshImage()
        }
        annotations = shifted(snapshot.annotations, dx: -CGFloat(cropInsets.left), dy: -CGFloat(cropInsets.top))
        if let edit = snapshot.edit, let recording, recording.edit != edit {
            recording.restoreEdit(edit)
        }
        validateSelection()
    }

    private func shifted(_ list: [Annotation], dx: CGFloat, dy: CGFloat) -> [Annotation] {
        guard dx != 0 || dy != 0 else { return list }
        return list.map { annotation in
            var moved = annotation
            moved.translate(dx: dx, dy: dy)
            return moved
        }
    }

    func discardLastUndo() {
        if !undoStack.isEmpty { undoStack.removeLast() }
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(snapshot())
        restore(previous)
        undoGroupKey = nil
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(snapshot())
        restore(next)
        undoGroupKey = nil
    }

    private func undoAvailabilityChanged() {
        let undoable = !undoStack.isEmpty
        let redoable = !redoStack.isEmpty
        if canUndo != undoable { canUndo = undoable }
        if canRedo != redoable { canRedo = redoable }
        recording?.setUndoAvailability(canUndo: undoable, canRedo: redoable)
    }

    private func validateSelection() {
        if let id = selectedID, index(of: id) == nil { selectedID = nil }
    }

    // MARK: - Mise en page

    func layout() -> CanvasLayout {
        let imageW = CGFloat(image.width)
        let imageH = CGFloat(image.height)
        let pad = CGFloat(padding) * pixelScale
        var width = imageW + pad * 2
        var height = imageH + pad * 2
        if let ratio = aspect.ratio {
            if width / height < ratio {
                width = height * ratio
            } else {
                height = width / ratio
            }
        }
        width = width.rounded()
        height = height.rounded()
        let rect = CGRect(x: ((width - imageW) / 2).rounded(),
                          y: ((height - imageH) / 2).rounded(),
                          width: imageW,
                          height: imageH)
        return CanvasLayout(size: CGSize(width: width, height: height), imageRect: rect)
    }

    // MARK: - Flou / pixellisation (calculés une seule fois par force)

    /// La capture entière floutée, à la force `level` (0 = S … 3 = XL).
    func blurredImage(level: Int) -> CGImage? {
        let level = Metrics.level(level)
        if let cached = blurCache[level] { return cached }
        let input = CIImage(cgImage: image)
        let filter = CIFilter.gaussianBlur()
        filter.inputImage = input.clampedToExtent()
        filter.radius = Float(Metrics.blurRadius(level) * pixelScale)
        guard let output = filter.outputImage?.cropped(to: input.extent),
              let result = Self.ciContext.createCGImage(output, from: input.extent) else { return nil }
        blurCache[level] = result
        return result
    }

    /// La capture entière pixellisée, à la force `level` (0 = S … 3 = XL).
    func pixelatedImage(level: Int) -> CGImage? {
        let level = Metrics.level(level)
        if let cached = pixelCache[level] { return cached }
        let input = CIImage(cgImage: image)
        let filter = CIFilter.pixellate()
        filter.inputImage = input.clampedToExtent()
        filter.scale = Float(Metrics.pixelSize(level) * pixelScale)
        filter.center = .zero
        guard let output = filter.outputImage?.cropped(to: input.extent),
              let result = Self.ciContext.createCGImage(output, from: input.extent) else { return nil }
        pixelCache[level] = result
        return result
    }

    // MARK: - Export

    /// Image finale en pleine résolution. `opaque` ajoute un fond blanc (utile pour le JPEG).
    func renderComposite(opaque: Bool) -> CGImage? {
        let canvas = self.layout()
        let width = Int(canvas.size.width)
        let height = Int(canvas.size.height)
        guard width > 0, height > 0 else { return nil }

        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        var space = srgb
        if let imageSpace = image.colorSpace, imageSpace.model == .rgb { space = imageSpace }
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: bitmapInfo)
            ?? CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: srgb, bitmapInfo: bitmapInfo)
        guard let ctx = context else { return nil }

        if opaque {
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        // Même repère que l'écran : origine en haut à gauche, y vers le bas.
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        Renderer.draw(self, layout: canvas, in: ctx)
        NSGraphicsContext.restoreGraphicsState()

        return ctx.makeImage()
    }

    // MARK: - Notification éphémère

    func showToast(_ message: String, kind: ToastMessage.Kind = .success) {
        toastToken += 1
        let token = toastToken
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            toast = ToastMessage(text: message, kind: kind)
        }
        // Un avertissement reste un peu plus longtemps : il demande à être lu.
        let delay = kind == .warning ? 3.2 : 1.8
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.toastToken == token else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self.toast = nil
            }
        }
    }
}
