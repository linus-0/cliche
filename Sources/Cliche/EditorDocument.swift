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

/// Clés sous lesquelles le cadre par défaut (fond, image de fond, marge, coins, ombre, format) est retenu.
/// Les images gardent les clés d'origine (la capture express les lit) ; les vidéos ont les leurs.
struct FrameDefaultsKeys {
    let background: String
    let backgroundImage: String
    let padding: String
    let radius: String
    let shadow: String
    let aspect: String

    init(prefix: String) {
        background = prefix + "background"
        backgroundImage = prefix + "backgroundImage"
        padding = prefix + "padding"
        radius = prefix + "radius"
        shadow = prefix + "shadow"
        aspect = prefix + "aspect"
    }

    var all: [String] { [background, backgroundImage, padding, radius, shadow, aspect] }

    static let image = FrameDefaultsKeys(prefix: "style.")
    static let video = FrameDefaultsKeys(prefix: "video.style.")
    /// Posé une fois que les réglages des vidéos existent : ils ne suivent plus ceux des images.
    static let videoPreparedKey = "video.style.prepared"

    /// À la première vidéo ouverte, son cadre part de celui des images (copie unique), pour que la mise à
    /// jour ne change pas l'aspect des vidéos. Ensuite, chacun vit sa vie.
    static func prepareVideoDefaults(in defaults: UserDefaults) {
        guard !defaults.bool(forKey: videoPreparedKey) else { return }
        if !video.all.contains(where: { defaults.object(forKey: $0) != nil }) {
            for (from, to) in zip(image.all, video.all) {
                if let value = defaults.object(forKey: from) { defaults.set(value, forKey: to) }
            }
        }
        defaults.set(true, forKey: videoPreparedKey)
    }
}

extension StyleKind {
    var frameKeys: FrameDefaultsKeys { self == .image ? .image : .video }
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
    /// Style des annotations : commun aux images et aux vidéos (ce sont des habitudes de dessin).
    private enum Keys {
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
    /// Éditeur vidéo : aperçu du résultat, ou annotation de l'image arrêtée.
    @Published var videoMode = VideoMode.preview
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
    /// Vidéo de la webcam filmée pendant l'enregistrement (nil : pas de caméra).
    let camera: VideoSource?
    /// Bandes son : celles enregistrées avec l'écran (son du Mac, micro), ou celles de la vidéo importée.
    let soundtracks: [Soundtrack]
    private var recordingObservers = Set<AnyCancellable>()

    // Annotations
    @Published var annotations: [Annotation] = []
    @Published var selectedID: UUID? {
        didSet { syncStyleFromSelection() }
    }
    @Published var tool: Tool = .rectangle {
        didSet {
            defaults.set(tool.rawValue, forKey: Keys.tool)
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
    // Le cadre choisi est retenu pour la capture suivante (sauf quand on rouvre une ancienne capture :
    // son cadre d'alors ne doit pas devenir celui des prochaines). Les images et les vidéos ont chacune
    // le leur : régler la marge d'une capture ne change pas celle de la prochaine vidéo.
    @Published var background: Background {
        didSet { remember(background.storageString, frameKeys.background) }
    }
    /// Image de fond perso en cours, et son identifiant dans `BackgroundLibrary`.
    @Published var backgroundImage: CGImage?
    @Published private(set) var backgroundImageID: String? {
        didSet { remember(backgroundImageID, frameKeys.backgroundImage) }
    }
    @Published var padding: Double {
        didSet { remember(padding, frameKeys.padding) }
    }
    @Published var cornerRadius: Double {
        didSet { remember(cornerRadius, frameKeys.radius) }
    }
    @Published var shadow: Double {
        didSet { remember(shadow, frameKeys.shadow) }
    }
    @Published var aspect: AspectPreset {
        didSet { remember(aspect.rawValue, frameKeys.aspect) }
    }
    private var remembersStyle = true
    private let defaults: UserDefaults
    /// Image ou vidéo : dit quel cadre par défaut et quels préréglages servent à ce document.
    let styleKind: StyleKind
    private var frameKeys: FrameDefaultsKeys { styleKind.frameKeys }

    private func remember(_ value: Any?, _ key: String) {
        if remembersStyle { defaults.set(value, forKey: key) }
    }

    // Historique des captures
    /// Identifiant de cette capture dans l'historique (nil : elle n'y est pas gardée).
    var historyID: String?
    var historyCreatedAt = Date()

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

    /// Vidéo ouverte ou déposée. Elle se monte comme un enregistrement (coupes, vitesses, zooms posés
    /// à la main, annotations) ; il lui manque seulement la souris, donc les zooms automatiques.
    convenience init(video: VideoSource, firstFrame: CGImage, defaults: UserDefaults = .standard) {
        let scale = Double(video.guessedPixelScale)
        let rate = video.frameRate > 0 ? Double(video.frameRate.rounded()) : 30
        let info = RecordingInfo(pixelWidth: Int(video.orientedSize.width), pixelHeight: Int(video.orientedSize.height),
                                 pointWidth: Double(video.orientedSize.width) / scale,
                                 pointHeight: Double(video.orientedSize.height) / scale,
                                 duration: video.duration, fps: Int(min(max(rate, 1), 120)),
                                 kind: RecordingInfo.importedKind, createdAt: Date())
        self.init(video: video, firstFrame: firstFrame, info: info, track: .empty, folder: nil,
                  edit: RecordingStore.Defaults(store: defaults).newEdit,
                  defaults: defaults)
    }

    /// Enregistrement d'écran fait par Cliché. `edit` : montage sauvegardé lors d'une ouverture précédente.
    convenience init(video: VideoSource, firstFrame: CGImage, info: RecordingInfo, track: CursorTrack,
                     folder: URL?, edit: RecordingEdit? = nil, camera: VideoSource? = nil,
                     soundtracks: [Soundtrack] = [], defaults: UserDefaults = .standard) {
        // Un montage déjà fait garde ses réglages ; un enregistrement neuf reprend ceux de la dernière fois.
        var initial = edit ?? RecordingStore.Defaults(store: defaults).newEdit
        if edit == nil {
            // Premier montage : un zoom sur chaque groupe de clics.
            initial.segments = AutoZoom.segments(clicks: track.clicks, duration: video.duration, settings: initial.zoom)
        }
        let state = RecordingEditorState(duration: video.duration, track: track, edit: initial)
        state.autoZoomProvider = { settings in
            AutoZoom.segments(clicks: track.clicks, duration: video.duration, settings: settings)
        }
        self.init(image: firstFrame, pixelScale: CGFloat(info.scale), video: video,
                  recording: state, recordingInfo: info, recordingFolder: folder, camera: camera,
                  soundtracks: soundtracks, defaults: defaults)
        self.trimEnd = video.duration
        observeRecording(state)
    }

    /// Ouvre un enregistrement rangé dans son dossier : la vidéo de l'écran, la souris, le montage déjà
    /// fait, et ce qui a été enregistré à côté (webcam, son du Mac, micro). Un fichier annexe illisible
    /// est laissé de côté : l'enregistrement s'ouvre sans lui.
    static func recording(in folder: URL, defaults: UserDefaults = .standard) async throws -> EditorDocument {
        let contents = try RecordingStore.load(folder: folder)
        let (video, firstFrame) = try await VideoSource.load(url: contents.videoURL)
        video.displayName = folder.lastPathComponent
        var camera: VideoSource?
        if let url = contents.cameraURL {
            camera = try? await VideoSource.load(url: url).0
        }
        var soundtracks: [Soundtrack] = []
        for file in contents.audio {
            if let soundtrack = await Soundtrack.load(url: folder.appendingPathComponent(file.file), kind: file.kind,
                                                      offset: file.offset) {
                soundtracks.append(soundtrack)
            }
        }
        let doc = EditorDocument(video: video, firstFrame: firstFrame, info: contents.info, track: contents.track,
                                 folder: folder, edit: contents.edit, camera: camera, soundtracks: soundtracks,
                                 defaults: defaults)
        // Annotations, recadrage et cadre tels qu'on les avait laissés.
        if let frame = RecordingStore.loadFrame(in: folder) {
            doc.apply(frame)
            doc.savedFrame = frame
        }
        return doc
    }

    /// - Parameter defaults: où retenir le cadre et le style d'annotation pour la capture suivante
    ///   (le cadre sous les clés des images, ou sous celles des vidéos si `video` est donné).
    init(image: CGImage, pixelScale: CGFloat, video: VideoSource? = nil,
         recording: RecordingEditorState? = nil, recordingInfo: RecordingInfo? = nil, recordingFolder: URL? = nil,
         camera: VideoSource? = nil, soundtracks: [Soundtrack] = [], defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let kind: StyleKind = video == nil ? .image : .video
        self.styleKind = kind
        if kind == .video { FrameDefaultsKeys.prepareVideoDefaults(in: defaults) }
        let frameKeys = kind.frameKeys
        self.camera = camera
        // Le son de la vidéo elle-même (vidéo importée), puis ce qui a été enregistré à côté.
        self.soundtracks = (video.map { Soundtrack.embedded(in: $0) } ?? []) + soundtracks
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

        self.color = RGBA(hexString: defaults.string(forKey: Keys.color) ?? "") ?? RGBA.annotationPalette[0]
        self.sizeLevel = defaults.object(forKey: Keys.size) as? Int ?? 1
        self.filled = defaults.bool(forKey: Keys.filled)
        var storedBackground = Background(storage: defaults.string(forKey: frameKeys.background) ?? "gradient:0")
        // L'image de fond perso de la dernière fois, si elle est toujours dans la bibliothèque.
        var storedPicture: (image: CGImage, id: String)?
        if storedBackground == .image {
            if let id = defaults.string(forKey: frameKeys.backgroundImage), let picture = BackgroundLibrary.shared.image(id) {
                storedPicture = (picture, id)
            } else {
                storedBackground = .gradient(0)
            }
        }
        self.background = storedBackground
        self.padding = defaults.object(forKey: frameKeys.padding) as? Double ?? 64
        self.cornerRadius = defaults.object(forKey: frameKeys.radius) as? Double ?? 12
        self.shadow = defaults.object(forKey: frameKeys.shadow) as? Double ?? 0.5
        self.aspect = AspectPreset(rawValue: defaults.string(forKey: frameKeys.aspect) ?? "") ?? .auto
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

    // MARK: - Éditeur vidéo

    /// Dans l'éditeur d'une vidéo : on regarde le résultat, ou on dessine sur l'image arrêtée.
    enum VideoMode: Hashable {
        /// Lecture de la vidéo montée, telle qu'elle sera exportée.
        case preview
        /// Outils d'annotation sur l'image où se trouve la tête de lecture.
        case annotate
    }

    /// Instant de la vidéo montée (celui qu'affiche la ligne de temps) pour un instant de la vidéo d'origine.
    func displayTime(forSource time: Double) -> Double {
        recording?.timeline.nearestOutputTime(source: time) ?? max(0, time - trimStart)
    }

    /// Dernier état (annotations, recadrage, cadre) écrit dans le dossier de l'enregistrement.
    fileprivate var savedFrame: CaptureState?

    /// Garde avec l'enregistrement ses annotations, son recadrage et son cadre, s'ils ont changé.
    private func saveFrameIfNeeded() {
        guard let recordingFolder else { return }
        let frame = captureState()
        guard frame != savedFrame else { return }
        // Rien à garder tant que rien n'a été annoté, recadré, ni habillé autrement qu'à l'ouverture.
        if savedFrame == nil, frame.annotations.isEmpty, frame.crop == .zero, frame.style == openingStyle { return }
        savedFrame = frame
        RecordingStore.save(frame, in: recordingFolder)
    }

    /// Cadre qu'avait la vidéo à l'ouverture de l'éditeur (celui des réglages par défaut du moment).
    private var openingStyle: FrameStyle?

    /// Sauvegarde le montage peu après chaque changement, et retient les réglages changés pour la prochaine fois.
    private func observeRecording(_ state: RecordingEditorState) {
        if recordingFolder != nil {
            openingStyle = style
            objectWillChange
                .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in self?.saveFrameIfNeeded() }
                .store(in: &recordingObservers)
        }
        rememberedEdit = state.edit
        state.$edit
            .dropFirst()
            .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
            .sink { [weak self] edit in
                guard let self else { return }
                self.rememberRecordingSettings(edit)
                if let folder = self.recordingFolder { RecordingStore.save(edit, in: folder) }
            }
            .store(in: &recordingObservers)
    }

    /// Dernier montage dont les réglages ont été comparés à ceux retenus pour la prochaine fois.
    private var rememberedEdit: RecordingEdit?

    /// Les réglages qu'on vient de changer (zooms, curseur, pastille de la webcam, volumes) sont repris
    /// pour le prochain enregistrement. Ceux qu'on n'a pas touchés ne le sont pas : un ancien
    /// enregistrement rouvert n'impose pas les siens.
    private func rememberRecordingSettings(_ edit: RecordingEdit) {
        guard let previous = rememberedEdit, previous != edit else { return }
        rememberedEdit = edit
        RecordingStore.Defaults(store: defaults).remember(from: previous, to: edit)
    }

    /// Volume d'une bande son, tel que réglé au montage (son du Mac, micro, ou son de la vidéo importée).
    func audioVolume(for soundtrack: Soundtrack) -> Double {
        guard let recording else { return 1 }
        return max(0, recording.edit.audio.volume(for: soundtrack.kind))
    }

    /// Vrai si le montage a une bande son de ce genre (`AudioTrackKind`).
    func hasSoundtrack(_ kind: String) -> Bool {
        soundtracks.contains { $0.kind == kind }
    }

    /// Sauvegarde immédiate (à la fermeture de la fenêtre).
    func saveRecordingEdit() {
        guard let recording else { return }
        // Un réglage changé juste avant de fermer est retenu lui aussi.
        rememberRecordingSettings(recording.edit)
        guard let recordingFolder else { return }
        RecordingStore.save(recording.edit, in: recordingFolder)
        saveFrameIfNeeded()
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
        // Une annotation qui n'est pas visible à cet instant ne reste pas sélectionnée (ses poignées
        // flotteraient sur l'image sans elle).
        if let selected, !isShown(selected) { selectedID = nil }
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
        defaults.set(newColor.hexString, forKey: Keys.color)
        modifySelected(ifKind: \.usesColor) { $0.color = newColor }
    }

    func setSize(_ level: Int) {
        sizeLevel = level
        defaults.set(level, forKey: Keys.size)
        modifySelected(ifKind: \.usesSize) { $0.size = level }
    }

    func setFilled(_ value: Bool) {
        filled = value
        defaults.set(value, forKey: Keys.filled)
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
        guard let id = selectedID, let position = index(of: id) else { return }
        pushUndo()
        let removed = annotations[position]
        remove(id)
        if removed.kind == .step {
            // Les étapes suivantes reculent d'un numéro : la suite reste 1, 2, 3… sans trou.
            for index in annotations.indices
            where annotations[index].kind == .step && annotations[index].number > removed.number {
                annotations[index].number -= 1
            }
        }
    }

    /// Copie l'annotation sélectionnée et sélectionne la copie, posée juste au-dessus de l'original.
    /// `offset` : décalage en pixels de la capture (par défaut 12 points, pour que la copie se voie).
    @discardableResult
    func duplicateSelected(offset: CGFloat? = nil) -> UUID? {
        guard let original = selected, let position = index(of: original.id) else { return nil }
        pushUndo()
        var copy = original
        copy.id = UUID()
        let shift = offset ?? 12 * pixelScale
        copy.translate(dx: shift, dy: shift)
        if copy.kind == .step { copy.number = nextStepNumber() }
        annotations.insert(copy, at: position + 1)
        selectedID = copy.id
        return copy.id
    }

    enum StackMove {
        case forward, backward, front, back
    }

    /// Change l'ordre d'empilement de l'annotation sélectionnée (la dernière de la liste est dessinée par-dessus).
    func moveSelected(_ move: StackMove) {
        guard let id = selectedID, let position = index(of: id) else { return }
        let last = annotations.count - 1
        let target: Int
        switch move {
        case .forward: target = min(position + 1, last)
        case .backward: target = max(position - 1, 0)
        case .front: target = last
        case .back: target = 0
        }
        guard target != position else { return }
        pushUndo()
        let annotation = annotations.remove(at: position)
        annotations.insert(annotation, at: target)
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
    /// Sur une vidéo, seules comptent celles qui sont visibles à l'instant affiché.
    func hitTest(_ point: CGPoint, tolerance: CGFloat) -> Annotation? {
        for a in annotations.reversed() where !a.kind.isRegion && isShown(a) {
            if Renderer.hits(a, point, tolerance: tolerance, scale: pixelScale) { return a }
        }
        for a in annotations.reversed() where a.kind.isRegion && isShown(a) {
            if Renderer.hits(a, point, tolerance: tolerance, scale: pixelScale) { return a }
        }
        return nil
    }

    // MARK: - Annotations limitées à un passage de la vidéo

    /// Vrai si l'annotation se voit sur l'image affichée : toujours pour une image ; pour une vidéo,
    /// si l'instant affiché tombe dans le passage où elle est visible.
    func isShown(_ annotation: Annotation) -> Bool {
        video == nil || annotation.isVisible(at: currentTime)
    }

    /// Les annotations à dessiner sur l'image affichée.
    var shownAnnotations: [Annotation] {
        video == nil ? annotations : annotations.filter { $0.isVisible(at: currentTime) }
    }

    /// Limite l'annotation à un passage de la vidéo (instants de la vidéo d'origine) ; nil : pas de limite
    /// de ce côté. Le passage fait toujours au moins un dixième de seconde.
    /// `continuous` : réglage en cours de glissement, dont les étapes ne font qu'une seule annulation.
    func setTiming(of id: UUID, start: Double?, end: Double?, continuous: Bool = false) {
        guard let video, let position = index(of: id) else { return }
        var from = start.map { max(0, min($0, video.duration - Annotation.minimumDuration)) }
        var to = end.map { max(Annotation.minimumDuration, min($0, video.duration)) }
        // Tout au début ou tout à la fin : autant ne pas mettre de limite de ce côté.
        if let value = from, value <= 0.001 { from = nil }
        if let value = to, value >= video.duration - 0.001 { to = nil }
        if let first = from, let last = to, last - first < Annotation.minimumDuration {
            to = min(first + Annotation.minimumDuration, video.duration)
        }
        guard annotations[position].start != from || annotations[position].end != to else { return }
        if continuous {
            pushUndo(grouping: "passage-\(id.uuidString)")
        } else {
            pushUndo()
        }
        annotations[position].start = from
        annotations[position].end = to
    }

    /// L'annotation sélectionnée apparaît (ou disparaît) à l'instant affiché.
    /// Une image de marge de chaque côté : l'image affichée est toujours couverte, même si la tête de
    /// lecture tombe entre deux images (important pour un cache posé sur une information à ne pas montrer).
    func setSelectedStartHere() {
        guard let selected else { return }
        let start = currentTime - frameDuration
        setTiming(of: selected.id, start: start, end: selected.end.map { max($0, currentTime + Annotation.minimumDuration) })
    }

    func setSelectedEndHere() {
        guard let selected else { return }
        let end = currentTime + frameDuration
        setTiming(of: selected.id, start: selected.start.map { min($0, currentTime - Annotation.minimumDuration) }, end: end)
    }

    /// Durée d'une image de la vidéo, en secondes.
    var frameDuration: Double {
        if let fps = recordingInfo?.fps, fps > 0 { return 1 / Double(fps) }
        if let rate = video?.frameRate, rate > 0 { return 1 / Double(rate) }
        return 1.0 / 30
    }

    /// Ce dont dépend l'image de la vidéo montée : tant que rien de cela ne change, inutile de la recalculer.
    var renderState: DocumentSnapshot { snapshot() }

    /// L'annotation sélectionnée redevient visible pendant toute la vidéo.
    func clearSelectedTiming() {
        guard let selected else { return }
        setTiming(of: selected.id, start: nil, end: nil)
    }

    // MARK: - Historique

    /// Ce qu'il faut garder pour rouvrir la capture telle qu'elle est maintenant.
    func captureState() -> CaptureState {
        CaptureState(createdAt: historyCreatedAt,
                     pixelScale: Double(pixelScale),
                     annotations: shifted(annotations, dx: CGFloat(cropInsets.left), dy: CGFloat(cropInsets.top)),
                     crop: cropInsets,
                     style: style)
    }

    /// Remet la capture dans l'état gardé par l'historique. Rien n'est ajouté à l'annulation, et le cadre
    /// retrouvé ne devient pas celui des prochaines captures.
    func apply(_ state: CaptureState) {
        remembersStyle = false
        style = state.style
        remembersStyle = true
        historyCreatedAt = state.createdAt
        // `setCrop` borne les marges à la taille de l'image ; sans annotations, il n'y a rien à décaler.
        annotations = []
        let undoable = undoStack.count
        setCrop(state.crop)
        while undoStack.count > undoable { undoStack.removeLast() }
        undoGroupKey = nil
        annotations = shifted(state.annotations, dx: -CGFloat(cropInsets.left), dy: -CGFloat(cropInsets.top))
        selectedID = nil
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

    /// Image finale à la taille demandée, avec les pixels par point qui en résultent
    /// (pour que l'image s'affiche à la bonne taille une fois collée).
    func renderExport(opaque: Bool, size: ImageExportSize) -> (image: CGImage, pixelScale: CGFloat)? {
        guard let full = renderComposite(opaque: opaque) else { return nil }
        let factor = size.factor(pixelSize: CGSize(width: full.width, height: full.height), pixelScale: pixelScale)
        guard factor < 0.999 else { return (full, pixelScale) }
        let width = max(1, Int((CGFloat(full.width) * factor).rounded()))
        let height = max(1, Int((CGFloat(full.height) * factor).rounded()))
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: full.colorSpace ?? srgb, bitmapInfo: bitmapInfo)
            ?? CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: srgb, bitmapInfo: bitmapInfo)
        guard let ctx = context else { return (full, pixelScale) }
        ctx.interpolationQuality = .high
        ctx.draw(full, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = ctx.makeImage() else { return (full, pixelScale) }
        return (scaled, max(1, pixelScale * factor))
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
