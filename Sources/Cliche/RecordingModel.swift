import AppKit
import Combine
import CoreMedia

// Socle commun des enregistrements d'écran : données enregistrées, réglages de montage et état
// de l'éditeur. Conventions partagées par tout le code d'enregistrement :
//
// - Temps : en secondes. Le « temps source » part de la première image du fichier vidéo ;
//   le « temps de sortie » est celui de la vidéo montée (après coupes et changements de vitesse).
// - Positions normalisées : 0…1 dans la zone enregistrée, origine en haut à gauche, y vers le bas.
//   Une valeur hors de 0…1 signifie que la souris est sortie de la zone.
// - Coordonnées d'écran « globales » : en points, origine en haut à gauche de l'écran principal,
//   y vers le bas (celles de CGWindow et de CGDisplayBounds).

// MARK: - Ce qui est enregistré

struct CursorSample: Codable, Equatable {
    var t: Double
    var x: Double
    var y: Double
}

struct CursorClick: Codable, Equatable {
    var t: Double
    var x: Double
    var y: Double
    /// 0 = bouton gauche, 1 = bouton droit, 2 = autre.
    var button: Int = 0
}

/// Une forme de curseur (flèche, main, barre de texte…) vue pendant l'enregistrement.
struct CursorShape: Codable, Equatable {
    var id: Int
    var png: Data
    /// Taille de l'image, en points.
    var width: Double
    var height: Double
    /// Point actif, en points depuis le coin haut gauche de l'image.
    var hotspotX: Double
    var hotspotY: Double
}

struct CursorShapeChange: Codable, Equatable {
    var t: Double
    var shape: Int
}

struct CursorTrack: Codable, Equatable {
    /// Positions de la souris, triées par temps.
    var samples: [CursorSample] = []
    /// Instants où un bouton a été enfoncé, triés par temps.
    var clicks: [CursorClick] = []
    var shapes: [CursorShape] = []
    /// Forme en vigueur à partir de `t`, triées par temps.
    var shapeChanges: [CursorShapeChange] = []

    static let empty = CursorTrack()

    /// Position brute (non lissée) à l'instant `t`, interpolée entre deux mesures.
    func rawPosition(at t: Double) -> CGPoint? {
        guard let first = samples.first, let last = samples.last else { return nil }
        if t <= first.t { return CGPoint(x: first.x, y: first.y) }
        if t >= last.t { return CGPoint(x: last.x, y: last.y) }
        var low = 0
        var high = samples.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if samples[middle].t <= t { low = middle } else { high = middle }
        }
        let a = samples[low]
        let b = samples[high]
        let k = b.t > a.t ? (t - a.t) / (b.t - a.t) : 0
        return CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k)
    }
}

struct RecordingInfo: Codable, Equatable {
    var version = 1
    /// Taille de la vidéo, en pixels.
    var pixelWidth: Int
    var pixelHeight: Int
    /// Taille de la zone enregistrée, en points.
    var pointWidth: Double
    var pointHeight: Double
    var duration: Double
    var fps: Int
    /// "display", "area" ou "window".
    var kind: String
    var createdAt: Date
    /// Bandes son enregistrées en même temps que l'écran (son du Mac, micro), chacune dans son fichier.
    /// nil : enregistrement sans le son.
    var audio: [RecordingAudioFile]?
    /// Retard du début du fichier de la caméra sur celui de l'écran, en secondes (négatif si la caméra
    /// a démarré la première). nil : pas de caméra.
    var cameraOffset: Double?

    /// Pixels par point (2 sur un écran Retina).
    var scale: Double { pointWidth > 0 ? Double(pixelWidth) / pointWidth : 1 }

    /// `kind` d'une vidéo qui ne vient pas d'un enregistrement de Cliché (fichier ouvert ou déposé).
    static let importedKind = "import"
    var isImported: Bool { kind == Self.importedKind }
}

enum AudioTrackKind {
    /// Le son du Mac (ce qu'on entend dans les haut-parleurs).
    static let system = "system"
    static let microphone = "microphone"
    /// Le son d'une vidéo importée.
    static let video = "video"

    static func title(_ kind: String) -> String {
        switch kind {
        case system: return "Son du Mac"
        case microphone: return "Micro"
        default: return "Son de la vidéo"
        }
    }
}

/// Une bande son d'un enregistrement : un fichier à part, à côté de la vidéo de l'écran.
struct RecordingAudioFile: Codable, Equatable {
    /// `AudioTrackKind.system` ou `AudioTrackKind.microphone`.
    var kind: String
    /// Nom du fichier dans le dossier de l'enregistrement.
    var file: String
    /// Retard du début de ce fichier sur celui de la vidéo, en secondes (négatif s'il a commencé avant).
    var offset: Double
}

/// Ce qu'on enregistre en plus de l'écran.
struct RecordingOptions: Equatable {
    /// Le son du Mac.
    var systemAudio = false
    var microphone = false
    /// Identifiant du micro choisi (nil : celui du système).
    var microphoneID: String?
    var camera = false
    /// Identifiant de la caméra choisie (nil : celle du système).
    var cameraID: String?

    var wantsMedia: Bool { microphone || camera }
}

/// Noms des fichiers d'un enregistrement (un dossier par enregistrement).
enum RecordingFiles {
    static let video = "video.mov"
    /// Vidéo de la webcam, si elle était allumée.
    static let camera = "camera.mov"
    /// Bandes son, si elles étaient demandées.
    static let systemAudio = "son-du-mac.mov"
    static let microphone = "micro.mov"

    static func audio(_ kind: String) -> String {
        kind == AudioTrackKind.microphone ? microphone : systemAudio
    }

    /// Les fichiers enregistrés en plus de la vidéo de l'écran.
    static let sideFiles = [camera, systemAudio, microphone]
    static let cursor = "cursor.json"
    static let info = "info.json"
    static let edit = "edit.json"
    /// Témoin présent tant que l'enregistrement est en cours (voir `PendingRecording`).
    static let pending = "en-cours.json"
    /// Journal de la souris, écrit au fil de l'eau (voir `CursorJournal`).
    static let journal = "souris-en-cours.jsonl"
    /// Vignette affichée dans la fenêtre des enregistrements.
    static let thumbnail = "vignette.jpg"
    /// Annotations, recadrage et cadre (voir `CaptureState`), gardés avec l'enregistrement.
    static let frame = "cadre.json"
}

/// Écrit au début d'un enregistrement, retiré à la fin. S'il est encore là au lancement de l'app,
/// avec la vidéo mais sans `info.json`, c'est que l'enregistrement a été interrompu (plantage, coupure
/// de courant) : ce qu'il contient permet de le récupérer.
struct PendingRecording: Codable, Equatable {
    /// Taille de la zone enregistrée, en points.
    var pointWidth: Double
    var pointHeight: Double
    var fps: Int
    var kind: String
    var createdAt: Date
}

/// Une pause pendant l'enregistrement, en secondes sur l'horloge hôte. Ce qui s'y passe n'est pas enregistré.
struct RecordingPause: Codable, Equatable {
    var start: Double
    var end: Double

    var duration: Double { max(0, end - start) }
}

/// Les pauses d'un enregistrement. Sert à passer du temps de l'horloge hôte au « temps enregistré »
/// (le même, pauses retirées) : c'est lui qui date les images, le son et la souris dans les fichiers.
struct PauseTimeline: Equatable {
    /// Pauses terminées, dans l'ordre, sans chevauchement.
    private(set) var pauses: [RecordingPause] = []
    /// Début de la pause en cours (nil : on enregistre).
    private(set) var open: Double?
    /// Instant de l'arrêt : rien n'est gardé au-delà.
    private(set) var end: Double?

    init(pauses: [RecordingPause] = [], open: Double? = nil) {
        self.pauses = pauses.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        self.open = open
    }

    var isPaused: Bool { open != nil }
    var isStopped: Bool { end != nil }

    /// Met en pause à l'instant `time`. Renvoie faux si c'était déjà le cas, ou si c'est fini.
    @discardableResult
    mutating func pause(at time: Double) -> Bool {
        guard open == nil, end == nil else { return false }
        // Jamais avant la fin de la pause précédente.
        open = max(time, pauses.last?.end ?? -.infinity)
        return true
    }

    @discardableResult
    mutating func resume(at time: Double) -> Bool {
        guard let start = open, end == nil else { return false }
        open = nil
        if time > start { pauses.append(RecordingPause(start: start, end: time)) }
        return true
    }

    /// Arrête à l'instant `time`, ou au début de la pause en cours. Renvoie l'instant retenu.
    @discardableResult
    mutating func stop(at time: Double) -> Double {
        if let end { return end }
        let stopped = open.map { min($0, time) } ?? time
        end = stopped
        return stopped
    }

    /// Durée des pauses terminées avant `time`.
    func pausedDuration(before time: Double) -> Double {
        var total = 0.0
        for pause in pauses where pause.start < time {
            total += min(pause.end, time) - pause.start
        }
        return total
    }

    /// Vrai si ce qui se passe à l'instant `time` est enregistré : ni dans une pause, ni après l'arrêt.
    func isRecorded(_ time: Double) -> Bool {
        if let end, time >= end { return false }
        if let open, time >= open { return false }
        return !pauses.contains { time >= $0.start && time < $0.end }
    }

    /// De combien reculer un instant de l'horloge pour obtenir son temps enregistré ;
    /// nil si rien n'est enregistré à cet instant.
    func shift(at time: Double) -> Double? {
        isRecorded(time) ? pausedDuration(before: time) : nil
    }

    /// L'instant `time`, ramené au début de la pause s'il tombe dans une pause, et à l'arrêt s'il le dépasse.
    func clamped(_ time: Double) -> Double {
        var clamped = time
        if let end { clamped = min(clamped, end) }
        if let open { clamped = min(clamped, open) }
        if let pause = pauses.first(where: { clamped >= $0.start && clamped < $0.end }) { clamped = pause.start }
        return clamped
    }

    /// Temps enregistré de l'instant `time` ; un instant pris dans une pause (ou après l'arrêt)
    /// est ramené au début de cette pause (ou à l'arrêt).
    func recordingTime(_ time: Double) -> Double {
        let instant = clamped(time)
        return instant - pausedDuration(before: instant)
    }
}

/// L'horloge d'un enregistrement en cours, partagée par tout ce qui écrit (écran, son, caméra, souris) :
/// tous retirent ainsi exactement les mêmes pauses, et restent synchronisés. Utilisable depuis n'importe quel fil.
final class RecordingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var timeline = PauseTimeline()

    /// Instant présent sur l'horloge hôte, en secondes.
    static func now() -> Double {
        CMClockGetTime(CMClockGetHostTimeClock()).seconds
    }

    var isPaused: Bool { lock.withLock { timeline.isPaused } }
    var snapshot: PauseTimeline { lock.withLock { timeline } }

    @discardableResult
    func pause(at time: Double) -> Bool { lock.withLock { timeline.pause(at: time) } }

    @discardableResult
    func resume(at time: Double) -> Bool { lock.withLock { timeline.resume(at: time) } }

    @discardableResult
    func stop(at time: Double) -> Double { lock.withLock { timeline.stop(at: time) } }

    func shift(at time: Double) -> Double? { lock.withLock { timeline.shift(at: time) } }

    func recordingTime(_ time: Double) -> Double { lock.withLock { timeline.recordingTime(time) } }
}

// MARK: - Ce qu'on enregistre

enum RecordingChoice {
    case display(NSScreen)
    /// Rectangle en coordonnées globales, contenu dans cet écran.
    case area(NSScreen, CGRect)
    /// Une fenêtre : son numéro et son cadre, en coordonnées globales.
    case window(CGWindowID, CGRect)
    case webPage
}

enum RecordingTarget: Equatable {
    case display(CGDirectDisplayID)
    /// `rect` : coordonnées globales, contenu dans cet écran.
    case area(displayID: CGDirectDisplayID, rect: CGRect)
    /// `frame` : cadre de la fenêtre ; `crop` : partie de la fenêtre à garder. Les deux en coordonnées globales.
    case window(windowID: CGWindowID, frame: CGRect, crop: CGRect)

    /// Zone enregistrée, en coordonnées globales. Sert à normaliser les positions de la souris.
    var regionRect: CGRect {
        switch self {
        case .display(let id): return CGDisplayBounds(id)
        case .area(_, let rect): return rect
        case .window(_, _, let crop): return crop
        }
    }

    var kind: String {
        switch self {
        case .display: return "display"
        case .area: return "area"
        case .window: return "window"
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    /// Cadre de l'écran en coordonnées globales (origine en haut à gauche de l'écran principal).
    var globalFrame: CGRect { CGDisplayBounds(displayID) }
}

// MARK: - Réglages de montage

/// Un zoom, en temps source.
struct ZoomSegment: Codable, Equatable, Identifiable {
    var id = UUID()
    var start: Double
    var end: Double
    /// Agrandissement (1 = pas de zoom).
    var scale: Double
    /// Vrai : la vue suit la souris pendant le zoom. Faux : elle reste centrée sur `centerX/centerY`.
    var followsCursor = true
    /// Point visé, en position normalisée (là où a eu lieu le clic).
    var centerX = 0.5
    var centerY = 0.5
    /// Créé automatiquement à partir des clics (remplacé quand on recalcule les zooms).
    var isAutomatic = false
}

struct ZoomSettings: Codable, Equatable {
    var enabled = true
    /// Force des zooms automatiques, de 1,2 à 4.
    var scale = 2.0
    /// Durée de l'entrée dans un zoom, en secondes.
    var easeIn = 0.7
    /// Durée de la sortie, en secondes.
    var easeOut = 0.8
    /// Temps passé zoomé après le dernier clic, en secondes.
    var hold = 1.8
    /// Deux clics séparés de moins que cela restent dans le même zoom, en secondes.
    var mergeGap = 2.5
    /// 0 = la vue reste où elle est tant que la souris est visible ; 1 = elle suit la souris de près.
    var follow = 0.5
    /// Flou de mouvement pendant les déplacements de la vue, de 0 à 1.
    var motionBlur = 0.0
}

struct CursorSettings: Codable, Equatable {
    var visible = true
    /// Taille du curseur, de 0,5 à 4 (1 = taille réelle).
    var size = 1.5
    /// Lissage du mouvement, de 0 (aucun) à 1 (très doux).
    var smoothing = 0.5
    /// Onde affichée à chaque clic.
    var clickEffect = true
    /// Taille de l'onde, de 0,5 à 3.
    var clickEffectSize = 1.0
    /// Le curseur disparaît quand la souris ne bouge plus.
    var hideWhenIdle = false
    /// Délai avant disparition, en secondes.
    var idleDelay = 2.0
}

/// Un passage gardé de la vidéo, en temps source, avec sa vitesse de lecture.
struct Clip: Codable, Equatable, Identifiable {
    var id = UUID()
    var start: Double
    var end: Double
    var speed = 1.0

    /// Durée dans la vidéo montée.
    var outputDuration: Double { max(0, end - start) / max(speed, 0.01) }
}

/// Volume des bandes son du montage, de 0 (coupé) à 1,5.
struct AudioSettings: Codable, Equatable {
    var systemVolume = 1.0
    var microphoneVolume = 1.0
    /// Le son d'une vidéo importée.
    var videoVolume = 1.0

    func volume(for kind: String) -> Double {
        switch kind {
        case AudioTrackKind.microphone: return microphoneVolume
        case AudioTrackKind.system: return systemVolume
        default: return videoVolume
        }
    }
}

extension AudioSettings {
    /// Lecture tolérante : un réglage absent du fichier (version plus ancienne) prend sa valeur d'origine.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        systemVolume = try container.decodeIfPresent(Double.self, forKey: .systemVolume) ?? 1
        microphoneVolume = try container.decodeIfPresent(Double.self, forKey: .microphoneVolume) ?? 1
        videoVolume = try container.decodeIfPresent(Double.self, forKey: .videoVolume) ?? 1
    }
}

/// Pastille de la webcam, posée sur la vidéo au montage.
struct CameraSettings: Codable, Equatable {
    enum Corner: String, Codable, CaseIterable, Identifiable {
        case bottomLeft, bottomRight, topLeft, topRight

        var id: String { rawValue }
        var isLeft: Bool { self == .bottomLeft || self == .topLeft }
        var isTop: Bool { self == .topLeft || self == .topRight }

        var title: String {
            switch self {
            case .bottomLeft: return "En bas à gauche"
            case .bottomRight: return "En bas à droite"
            case .topLeft: return "En haut à gauche"
            case .topRight: return "En haut à droite"
            }
        }
    }

    enum Shape: String, Codable, CaseIterable, Identifiable {
        case circle, rounded

        var id: String { rawValue }

        var title: String {
            switch self {
            case .circle: return "Ronde"
            case .rounded: return "Carrée arrondie"
            }
        }
    }

    var visible = true
    /// Côté de la pastille, en fraction du petit côté de la vidéo (de 0,12 à 0,45).
    var size = 0.24
    var corner = Corner.bottomLeft
    var shape = Shape.circle
    /// Image retournée comme dans un miroir : c'est ainsi qu'on a l'habitude de se voir.
    var mirrored = true
}

extension CameraSettings {
    /// Lecture tolérante : un réglage absent du fichier (version plus ancienne) prend sa valeur d'origine.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        visible = try container.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        size = try container.decodeIfPresent(Double.self, forKey: .size) ?? 0.24
        corner = try container.decodeIfPresent(Corner.self, forKey: .corner) ?? .bottomLeft
        shape = try container.decodeIfPresent(Shape.self, forKey: .shape) ?? .circle
        mirrored = try container.decodeIfPresent(Bool.self, forKey: .mirrored) ?? true
    }
}

struct RecordingEdit: Codable, Equatable {
    var zoom = ZoomSettings()
    var cursor = CursorSettings()
    /// Triés par début, sans chevauchement.
    var segments: [ZoomSegment] = []
    /// Dans l'ordre de la vidéo source, sans chevauchement.
    var clips: [Clip] = []
    var audio = AudioSettings()
    var camera = CameraSettings()
}

extension RecordingEdit {
    /// Lecture tolérante : un montage enregistré par une version plus ancienne de l'app n'a pas
    /// tous les réglages ; ceux qui manquent prennent leur valeur d'origine.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        zoom = try container.decodeIfPresent(ZoomSettings.self, forKey: .zoom) ?? ZoomSettings()
        cursor = try container.decodeIfPresent(CursorSettings.self, forKey: .cursor) ?? CursorSettings()
        segments = try container.decodeIfPresent([ZoomSegment].self, forKey: .segments) ?? []
        clips = try container.decodeIfPresent([Clip].self, forKey: .clips) ?? []
        audio = try container.decodeIfPresent(AudioSettings.self, forKey: .audio) ?? AudioSettings()
        camera = try container.decodeIfPresent(CameraSettings.self, forKey: .camera) ?? CameraSettings()
    }
}

// MARK: - Correspondance entre temps source et temps de sortie

struct ClipTimeline {
    let clips: [Clip]
    /// Début de chaque passage dans la vidéo montée.
    let outputStarts: [Double]
    let outputDuration: Double

    init(clips: [Clip]) {
        self.clips = clips
        var starts: [Double] = []
        var total = 0.0
        for clip in clips {
            starts.append(total)
            total += clip.outputDuration
        }
        outputStarts = starts
        outputDuration = total
    }

    /// Passage lu à l'instant de sortie `t` (le dernier si `t` dépasse la fin).
    func clipIndex(output t: Double) -> Int? {
        guard !clips.isEmpty else { return nil }
        for index in clips.indices.reversed() where t >= outputStarts[index] { return index }
        return 0
    }

    func sourceTime(output t: Double) -> Double {
        guard let index = clipIndex(output: t) else { return 0 }
        let clip = clips[index]
        let local = max(0, t - outputStarts[index]) * clip.speed
        return min(clip.start + local, clip.end)
    }

    /// Instant de sortie où l'on voit le temps source `t` ; nil s'il a été coupé.
    func outputTime(source t: Double) -> Double? {
        for (index, clip) in clips.enumerated() where t >= clip.start && t <= clip.end {
            return outputStarts[index] + (t - clip.start) / max(clip.speed, 0.01)
        }
        return nil
    }

    /// Comme `outputTime(source:)`, mais un temps coupé est ramené au bord gardé le plus proche.
    func nearestOutputTime(source t: Double) -> Double {
        if let exact = outputTime(source: t) { return exact }
        var best = 0.0
        var bestDistance = Double.infinity
        for (index, clip) in clips.enumerated() {
            for (edge, output) in [(clip.start, outputStarts[index]),
                                   (clip.end, outputStarts[index] + clip.outputDuration)] {
                let distance = abs(edge - t)
                if distance < bestDistance {
                    bestDistance = distance
                    best = output
                }
            }
        }
        return best
    }
}

// MARK: - État de l'éditeur d'enregistrement

/// Tout ce que l'éditeur d'un enregistrement partage entre la lecture, la ligne de temps et les réglages.
///
/// Annulation : les actions ponctuelles (`cut`, `splitClip`, `removeClip`, `setClipSpeed`, `addZoom`, `removeZoom`,
/// `regenerateAutoZooms`) s'enregistrent elles-mêmes. Pour un réglage continu (glisser un bloc, bouger
/// un curseur de réglage), l'interface appelle `registerUndo()` une fois au début du geste, puis modifie `edit`.
final class RecordingEditorState: ObservableObject {
    static let minimumClipLength = 0.1
    static let minimumZoomLength = 0.3
    static let speeds: [Double] = [0.5, 1, 1.5, 2, 3, 4]

    @Published var edit: RecordingEdit
    /// Tête de lecture, en temps de sortie.
    @Published var currentTime: Double = 0
    @Published var isPlaying = false
    @Published var selectedSegmentID: UUID?
    @Published var selectedClipID: UUID?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    // Affichage de la ligne de temps (ne fait pas partie du montage).
    /// 1 = tout le montage tient dans la largeur ; au-delà, on n'en voit qu'une partie.
    @Published private(set) var timelineZoom = 1.0
    /// Début de la partie visible, en fraction de la durée du montage (de 0 à 1 − 1/zoom).
    @Published private(set) var timelineScroll = 0.0
    static let maximumTimelineZoom = 64.0

    /// Durée de la vidéo source.
    let duration: Double
    let track: CursorTrack

    /// Branchés par l'éditeur : déplacer la lecture, lire / mettre en pause, calculer les zooms automatiques.
    var onSeek: ((Double) -> Void)?
    var onTogglePlay: (() -> Void)?
    var autoZoomProvider: ((ZoomSettings) -> [ZoomSegment])?

    /// Annulation confiée au document qui possède ce montage : il annule alors ensemble le montage,
    /// le cadre et le recadrage. Sans ces branchements, le montage gère sa propre pile.
    struct UndoHooks {
        var register: () -> Void
        var undo: () -> Void
        var redo: () -> Void
    }
    var undoHooks: UndoHooks?

    private var undoStack: [RecordingEdit] = [] {
        didSet { canUndo = !undoStack.isEmpty }
    }
    private var redoStack: [RecordingEdit] = [] {
        didSet { canRedo = !redoStack.isEmpty }
    }

    init(duration: Double, track: CursorTrack, edit: RecordingEdit? = nil) {
        self.duration = max(duration, 0.05)
        self.track = track
        var initial = edit ?? RecordingEdit()
        if initial.clips.isEmpty {
            initial.clips = [Clip(start: 0, end: self.duration)]
        }
        self.edit = initial
    }

    var timeline: ClipTimeline { ClipTimeline(clips: edit.clips) }
    var outputDuration: Double { timeline.outputDuration }
    var hasCursor: Bool { !track.samples.isEmpty }

    // MARK: Lecture

    func seek(toOutput time: Double) {
        let clamped = max(0, min(time, outputDuration))
        currentTime = clamped
        revealPlayhead()
        onSeek?(clamped)
    }

    func togglePlay() {
        onTogglePlay?()
    }

    // MARK: Zoom et défilement de la ligne de temps

    /// Part du montage visible dans la ligne de temps.
    var timelineVisibleFraction: Double { 1 / max(timelineZoom, 1) }

    /// Change le zoom de la ligne de temps en gardant fixe l'instant situé à `anchor`
    /// (fraction de la largeur visible, 0 = bord gauche, 1 = bord droit).
    func setTimelineZoom(_ value: Double, anchor: Double = 0.5) {
        let zoom = min(max(value, 1), Self.maximumTimelineZoom)
        guard zoom != timelineZoom else { return }
        let pinned = timelineScroll + anchor * timelineVisibleFraction
        timelineZoom = zoom
        setTimelineScroll(pinned - anchor / zoom)
    }

    /// `value` : début de la partie visible, en fraction de la durée du montage.
    func setTimelineScroll(_ value: Double) {
        let bounded = min(max(value, 0), max(0, 1 - timelineVisibleFraction))
        if bounded != timelineScroll { timelineScroll = bounded }
    }

    /// Fait défiler juste assez pour que la tête de lecture soit visible. Pendant la lecture,
    /// quand elle atteint le bord droit, on avance d'une « page ».
    func revealPlayhead() {
        guard timelineZoom > 1, outputDuration > 0 else { return }
        let position = min(max(currentTime / outputDuration, 0), 1)
        let visible = timelineVisibleFraction
        if position < timelineScroll {
            setTimelineScroll(position - visible * 0.1)
        } else if position > timelineScroll + visible {
            setTimelineScroll(position - visible * 0.1)
        }
    }

    // MARK: Annulation

    func registerUndo() {
        if let undoHooks {
            undoHooks.register()
            return
        }
        undoStack.append(edit)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        if let undoHooks {
            undoHooks.undo()
            return
        }
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(edit)
        edit = previous
        validateSelection()
    }

    func redo() {
        if let undoHooks {
            undoHooks.redo()
            return
        }
        guard let next = redoStack.popLast() else { return }
        undoStack.append(edit)
        edit = next
        validateSelection()
    }

    /// Remet en place un montage antérieur (appelé par le document lors d'une annulation).
    func restoreEdit(_ restored: RecordingEdit) {
        edit = restored
        validateSelection()
    }

    /// Tenu à jour par le document quand c'est lui qui gère l'annulation.
    func setUndoAvailability(canUndo undoable: Bool, canRedo redoable: Bool) {
        if canUndo != undoable { canUndo = undoable }
        if canRedo != redoable { canRedo = redoable }
    }

    private func validateSelection() {
        if let id = selectedSegmentID, !edit.segments.contains(where: { $0.id == id }) { selectedSegmentID = nil }
        if let id = selectedClipID, !edit.clips.contains(where: { $0.id == id }) { selectedClipID = nil }
        currentTime = min(currentTime, outputDuration)
    }

    // MARK: Passages

    /// Passage qu'une coupe à l'instant de sortie `time` scinderait ; nil si elle tombe trop près d'un bord.
    private func clipToSplit(atOutput time: Double) -> (index: Int, source: Double)? {
        let timeline = self.timeline
        guard let index = timeline.clipIndex(output: time) else { return nil }
        let clip = edit.clips[index]
        let cut = timeline.sourceTime(output: time)
        guard cut - clip.start >= Self.minimumClipLength, clip.end - cut >= Self.minimumClipLength else { return nil }
        return (index, cut)
    }

    /// Zoom qu'une coupe au temps source `time` scinderait ; nil s'il n'y en a pas ou si un morceau serait trop court.
    private func zoomToSplit(atSource time: Double) -> Int? {
        edit.segments.firstIndex { segment in
            time - segment.start >= Self.minimumZoomLength && segment.end - time >= Self.minimumZoomLength
        }
    }

    private func performSplitClip(_ target: (index: Int, source: Double)) {
        let clip = edit.clips[target.index]
        var first = clip
        first.end = target.source
        let second = Clip(start: target.source, end: clip.end, speed: clip.speed)
        edit.clips.replaceSubrange(target.index...target.index, with: [first, second])
        selectedClipID = second.id
    }

    /// Les deux moitiés deviennent des zooms manuels, réglables séparément. La seconde vise l'endroit
    /// où se trouve la souris à l'instant de la coupe : la vue ne saute pas.
    private func performSplitZoom(_ index: Int, atSource time: Double) {
        let segment = edit.segments[index]
        var first = segment
        first.end = time
        first.isAutomatic = false
        var second = segment
        second.id = UUID()
        second.start = time
        second.isAutomatic = false
        if let focus = track.rawPosition(at: time) {
            second.centerX = min(max(focus.x, 0), 1)
            second.centerY = min(max(focus.y, 0), 1)
        }
        edit.segments.replaceSubrange(index...index, with: [first, second])
    }

    /// Coupe en deux le passage lu à l'instant de sortie `time`. Renvoie faux si la coupe est trop près d'un bord.
    @discardableResult
    func splitClip(atOutput time: Double) -> Bool {
        guard let target = clipToSplit(atOutput: time) else { return false }
        registerUndo()
        performSplitClip(target)
        return true
    }

    /// Vrai si `cut(atOutput:)` a quelque chose à couper à cet instant.
    func canCut(atOutput time: Double) -> Bool {
        clipToSplit(atOutput: time) != nil || zoomToSplit(atSource: timeline.sourceTime(output: time)) != nil
    }

    /// Coupe à l'instant de sortie `time` le passage ET le zoom qui s'y trouvent, en une seule annulation.
    /// Renvoie faux si rien n'a pu être coupé (trop près d'un bord).
    @discardableResult
    func cut(atOutput time: Double) -> Bool {
        let source = timeline.sourceTime(output: time)
        let clip = clipToSplit(atOutput: time)
        let zoom = zoomToSplit(atSource: source)
        guard clip != nil || zoom != nil else { return false }
        registerUndo()
        if let clip { performSplitClip(clip) }
        if let zoom { performSplitZoom(zoom, atSource: source) }
        return true
    }

    /// Retire un passage (il doit en rester au moins un).
    @discardableResult
    func removeClip(_ id: UUID) -> Bool {
        guard edit.clips.count > 1, let index = edit.clips.firstIndex(where: { $0.id == id }) else { return false }
        registerUndo()
        edit.clips.remove(at: index)
        if selectedClipID == id { selectedClipID = nil }
        currentTime = min(currentTime, outputDuration)
        return true
    }

    func setClipSpeed(_ id: UUID, speed: Double) {
        guard let index = edit.clips.firstIndex(where: { $0.id == id }), edit.clips[index].speed != speed else { return }
        registerUndo()
        edit.clips[index].speed = max(0.25, min(speed, 8))
        currentTime = min(currentTime, outputDuration)
    }

    /// Change les bornes d'un passage (temps source), sans empiéter sur ses voisins. Geste continu.
    func trimClip(_ id: UUID, start: Double? = nil, end: Double? = nil) {
        guard let index = edit.clips.firstIndex(where: { $0.id == id }) else { return }
        var clip = edit.clips[index]
        let lower = index > 0 ? edit.clips[index - 1].end : 0
        let upper = index < edit.clips.count - 1 ? edit.clips[index + 1].start : duration
        if let start {
            clip.start = max(lower, min(start, clip.end - Self.minimumClipLength))
        }
        if let end {
            clip.end = min(upper, max(end, clip.start + Self.minimumClipLength))
        }
        edit.clips[index] = clip
        currentTime = min(currentTime, outputDuration)
    }

    // MARK: Zooms

    /// Plage libre (sans autre zoom) autour du temps source `time`.
    private func freeRange(around time: Double, ignoring id: UUID? = nil) -> ClosedRange<Double> {
        var lower = 0.0
        var upper = duration
        for segment in edit.segments where segment.id != id {
            if segment.end <= time { lower = max(lower, segment.end) }
            if segment.start >= time { upper = min(upper, segment.start) }
            if segment.start < time && segment.end > time { return time...time }
        }
        return lower...max(lower, upper)
    }

    /// Ajoute un zoom manuel de deux secondes à l'instant de sortie `time`. Renvoie nil s'il n'y a pas la place.
    @discardableResult
    func addZoom(atOutput time: Double) -> ZoomSegment? {
        let source = timeline.sourceTime(output: time)
        let free = freeRange(around: source)
        let end = min(source + 2, free.upperBound)
        guard end - source >= Self.minimumZoomLength else { return nil }
        let focus = track.rawPosition(at: source) ?? CGPoint(x: 0.5, y: 0.5)
        let segment = ZoomSegment(start: source, end: end, scale: edit.zoom.scale,
                                  followsCursor: hasCursor,
                                  centerX: min(max(focus.x, 0), 1), centerY: min(max(focus.y, 0), 1))
        registerUndo()
        edit.segments.append(segment)
        edit.segments.sort { $0.start < $1.start }
        selectedSegmentID = segment.id
        return segment
    }

    /// Longueur d'un zoom ajouté d'un clic dans la piste des zooms, en secondes.
    static let clickedZoomLength = 2.0

    /// Bords (temps source) du zoom qu'un clic à l'instant de sortie `time` ajouterait : centré sur cet instant,
    /// glissé contre un voisin ou un bout de la vidéo s'il dépasse, raccourci si la place manque.
    /// Nil dans un zoom existant, ou s'il n'y a pas la place minimale.
    func zoomRange(centeredAtOutput time: Double) -> ClosedRange<Double>? {
        let source = timeline.sourceTime(output: time)
        let free = freeRange(around: source)
        let room = free.upperBound - free.lowerBound
        guard room >= Self.minimumZoomLength else { return nil }
        let length = min(Self.clickedZoomLength, room)
        let start = max(free.lowerBound, min(source - length / 2, free.upperBound - length))
        return start...(start + length)
    }

    /// Ajoute un zoom manuel autour de l'instant de sortie `time` (clic dans la piste des zooms) et le sélectionne.
    /// Il vise l'endroit où se trouvait la souris à cet instant. Renvoie nil s'il n'y a pas la place.
    @discardableResult
    func addZoom(centeredAtOutput time: Double) -> ZoomSegment? {
        guard let range = zoomRange(centeredAtOutput: time) else { return nil }
        let focus = track.rawPosition(at: timeline.sourceTime(output: time)) ?? CGPoint(x: 0.5, y: 0.5)
        let segment = ZoomSegment(start: range.lowerBound, end: range.upperBound, scale: edit.zoom.scale,
                                  followsCursor: hasCursor,
                                  centerX: min(max(focus.x, 0), 1), centerY: min(max(focus.y, 0), 1))
        registerUndo()
        edit.segments.append(segment)
        edit.segments.sort { $0.start < $1.start }
        selectedSegmentID = segment.id
        return segment
    }

    func removeZoom(_ id: UUID) {
        guard let index = edit.segments.firstIndex(where: { $0.id == id }) else { return }
        registerUndo()
        edit.segments.remove(at: index)
        if selectedSegmentID == id { selectedSegmentID = nil }
    }

    /// Déplace ou redimensionne un zoom (temps source), sans chevaucher ses voisins. Geste continu.
    /// Un zoom modifié à la main n'est plus remplacé quand on recalcule les zooms automatiques.
    func updateZoom(_ id: UUID, start: Double, end: Double) {
        guard let index = edit.segments.firstIndex(where: { $0.id == id }) else { return }
        let current = edit.segments[index]
        let free = freeRange(around: (current.start + current.end) / 2, ignoring: id)
        let minimum = Self.minimumZoomLength
        guard free.upperBound - free.lowerBound >= minimum else { return }
        let length = current.end - current.start
        var newStart = current.start
        var newEnd = current.end
        if abs((end - start) - length) < 0.0001 {
            // Déplacement : la longueur est gardée, le bloc bute contre ses voisins.
            newStart = max(free.lowerBound, min(start, free.upperBound - length))
            newEnd = min(free.upperBound, newStart + length)
        } else if abs(end - current.end) < 0.0001 {
            // Bord gauche tiré : la fin ne bouge pas.
            newStart = max(free.lowerBound, min(start, current.end - minimum))
        } else if abs(start - current.start) < 0.0001 {
            // Bord droit tiré : le début ne bouge pas.
            newEnd = min(free.upperBound, max(end, current.start + minimum))
        } else {
            newStart = max(free.lowerBound, min(start, free.upperBound - minimum))
            newEnd = min(free.upperBound, max(end, newStart + minimum))
        }
        guard newEnd - newStart >= minimum - 0.0001 else { return }
        edit.segments[index].start = newStart
        edit.segments[index].end = newEnd
        edit.segments[index].isAutomatic = false
    }

    /// Choisit à la main le point visé par un zoom (position normalisée dans la zone enregistrée).
    /// Le zoom reste alors sur ce point : il ne suit plus la souris. Geste continu.
    func setZoomCenter(_ id: UUID, x: Double, y: Double) {
        guard let index = edit.segments.firstIndex(where: { $0.id == id }), x.isFinite, y.isFinite else { return }
        edit.segments[index].centerX = min(max(x, 0), 1)
        edit.segments[index].centerY = min(max(y, 0), 1)
        edit.segments[index].followsCursor = false
        edit.segments[index].isAutomatic = false
    }

    /// Geste continu.
    func setZoomScale(_ id: UUID, scale: Double) {
        guard let index = edit.segments.firstIndex(where: { $0.id == id }) else { return }
        edit.segments[index].scale = max(1.05, min(scale, 6))
        edit.segments[index].isAutomatic = false
    }

    /// Recalcule les zooms automatiques à partir des clics ; les zooms manuels sont conservés.
    /// Passer `registerUndo: false` pendant un geste continu (réglage glissé), après un seul `registerUndo()`.
    func regenerateAutoZooms(registerUndo shouldRegister: Bool = true) {
        guard let provider = autoZoomProvider else { return }
        if shouldRegister { registerUndo() }
        let manual = edit.segments.filter { !$0.isAutomatic }
        let automatic = provider(edit.zoom).filter { candidate in
            !manual.contains { $0.start < candidate.end && $0.end > candidate.start }
        }
        edit.segments = (manual + automatic).sorted { $0.start < $1.start }
        validateSelection()
    }
}
