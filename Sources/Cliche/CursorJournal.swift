import Foundation

/// Journal du suivi de la souris, écrit au fil de l'enregistrement (une ligne JSON par mesure).
///
/// Si l'enregistrement est interrompu (plantage, coupure de courant), la piste de la souris est
/// reconstituée à partir de ce fichier ; s'il se termine normalement, le fichier est supprimé.
final class CursorJournal {
    /// Les temps sont ceux de l'horloge hôte, comme dans `CursorTracker.RawTrack`.
    enum Entry: Codable, Equatable {
        case sample(CursorSample)
        case click(CursorClick)
        case shape(CursorShape)
        case shapeChange(CursorShapeChange)
        /// Instant de la première image de la vidéo : le zéro du temps source.
        case firstFrame(Double)
        /// Début et fin d'une pause de l'enregistrement.
        case pause(Double)
        case resume(Double)
        /// Instant du premier échantillon d'un fichier enregistré à côté de l'écran (son, caméra).
        case mediaStart(MediaStart)
    }

    struct MediaStart: Codable, Equatable {
        /// Nom du fichier (voir `RecordingFiles`).
        var file: String
        var time: Double
    }

    /// Délai entre deux écritures sur le disque : c'est au plus ce qu'un plantage fait perdre.
    static let flushInterval = 2.0

    private let handle: FileHandle
    private let encoder = JSONEncoder()
    private var buffer = Data()

    /// Crée le fichier (ou le vide s'il existe). Renvoie nil si le fichier ne peut pas être écrit.
    init?(url: URL) {
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else { return nil }
        self.handle = handle
    }

    deinit {
        try? handle.close()
    }

    func add(_ entry: Entry) {
        guard let line = try? encoder.encode(entry) else { return }
        buffer.append(line)
        buffer.append(0x0A)
    }

    /// Écrit sur le disque ce qui est en attente.
    func flush() {
        guard !buffer.isEmpty else { return }
        try? handle.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }

    struct Contents: Equatable {
        var samples: [CursorSample] = []
        var clicks: [CursorClick] = []
        var shapes: [CursorShape] = []
        var shapeChanges: [CursorShapeChange] = []
        var firstFrame: Double?
        /// Pauses terminées, et début de la pause en cours si l'enregistrement s'est arrêté pendant une pause.
        var pauses: [RecordingPause] = []
        var openPause: Double?
        /// Instant du premier échantillon de chaque fichier annexe, par nom de fichier.
        var mediaStarts: [String: Double] = [:]

        var timeline: PauseTimeline { PauseTimeline(pauses: pauses, open: openPause) }
    }

    /// Relit un journal. Une ligne illisible (écriture interrompue en plein milieu) est ignorée.
    static func read(url: URL) -> Contents? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        var contents = Contents()
        for line in data.split(separator: 0x0A) {
            guard let entry = try? decoder.decode(Entry.self, from: Data(line)) else { continue }
            switch entry {
            case .sample(let sample): contents.samples.append(sample)
            case .click(let click): contents.clicks.append(click)
            case .shape(let shape): contents.shapes.append(shape)
            case .shapeChange(let change): contents.shapeChanges.append(change)
            case .firstFrame(let time): if contents.firstFrame == nil { contents.firstFrame = time }
            case .pause(let time): contents.openPause = time
            case .resume(let time):
                if let start = contents.openPause, time > start {
                    contents.pauses.append(RecordingPause(start: start, end: time))
                }
                contents.openPause = nil
            case .mediaStart(let start):
                if contents.mediaStarts[start.file] == nil { contents.mediaStarts[start.file] = start.time }
            }
        }
        return contents
    }
}
