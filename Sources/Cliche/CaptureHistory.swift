import AppKit
import ImageIO
import UniformTypeIdentifiers

// Historique des captures : chaque capture est gardée avec ses annotations, son recadrage et son cadre,
// pour la rouvrir plus tard telle qu'on l'a laissée (corriger un texte, changer le fond, la recopier).
// Tout reste sur le Mac, dans le dossier de l'app ; le nombre de captures gardées se règle dans les Réglages.

/// Ce qu'il faut pour retrouver une capture telle qu'on l'a laissée.
struct CaptureState: Codable, Equatable {
    var version = 1
    var createdAt: Date
    /// Pixels par point de la capture.
    var pixelScale: Double
    /// Annotations dans le repère de l'image d'origine (avant recadrage).
    var annotations: [Annotation] = []
    var crop = CropInsets.zero
    var style: FrameStyle
}

struct HistoryEntry: Identifiable, Equatable {
    /// Nom du dossier de la capture : il commence par sa date, donc l'ordre alphabétique est l'ordre du temps.
    let id: String
    let createdAt: Date
}

final class CaptureHistory: ObservableObject {
    static let shared = CaptureHistory(folder: AppSupport.folder("Historique"))

    static let imageName = "capture.png"
    static let stateName = "etat.json"
    static let thumbnailName = "vignette.jpg"

    /// Les plus récentes d'abord.
    @Published private(set) var entries: [HistoryEntry] = []
    @Published private(set) var thumbnails: [String: CGImage] = [:]

    private let folder: URL
    /// Les écritures se font à la suite, hors du fil principal ; les lectures attendent qu'elles soient finies.
    private let queue = DispatchQueue(label: "fr.cliche.app.historique", qos: .utility)

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        reload()
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func folder(for id: String) -> URL {
        folder.appendingPathComponent(id, isDirectory: true)
    }

    /// Relit la liste sur le disque.
    func reload() {
        queue.sync {}
        let folders = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey],
                                                                    options: [.skipsHiddenFiles])) ?? []
        entries = folders.compactMap { url -> HistoryEntry? in
            guard FileManager.default.fileExists(atPath: url.appendingPathComponent(Self.imageName).path) else { return nil }
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return HistoryEntry(id: url.lastPathComponent, createdAt: created)
        }
        .sorted { $0.id > $1.id }
        let known = Set(entries.map(\.id))
        thumbnails = thumbnails.filter { known.contains($0.key) }
    }

    /// Ajoute une capture qui vient d'être faite et renvoie son identifiant.
    /// - Parameter limit: nombre de captures à garder ; les plus anciennes sont retirées. 0 : rien n'est gardé.
    @discardableResult
    func add(image: CGImage, pixelScale: CGFloat, style: FrameStyle, limit: Int, now: Date = Date()) -> String? {
        guard limit > 0 else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let id = "\(formatter.string(from: now)) \(UUID().uuidString.prefix(6))"
        let target = folder(for: id)
        let state = CaptureState(createdAt: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)),
                                 pixelScale: Double(pixelScale), style: style)
        queue.async {
            try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            if let data = ImageExport.data(for: image, type: .png, pixelScale: pixelScale, jpegQuality: 1) {
                try? data.write(to: target.appendingPathComponent(Self.imageName), options: .atomic)
            }
            if let data = try? Self.encoder.encode(state) {
                try? data.write(to: target.appendingPathComponent(Self.stateName), options: .atomic)
            }
            Self.writeThumbnail(of: image, to: target.appendingPathComponent(Self.thumbnailName))
        }
        entries.insert(HistoryEntry(id: id, createdAt: now), at: 0)
        thumbnails[id] = Self.scaled(image, maxSide: 480)
        prune(limit: limit)
        return id
    }

    /// Enregistre l'état de la capture (annotations, recadrage, cadre) et, si on la fournit, sa vignette à jour.
    func save(_ state: CaptureState, thumbnail: CGImage?, for id: String) {
        guard entries.contains(where: { $0.id == id }) else { return }
        let target = folder(for: id)
        if let thumbnail { thumbnails[id] = Self.scaled(thumbnail, maxSide: 480) }
        queue.async {
            guard FileManager.default.fileExists(atPath: target.path) else { return }
            if let data = try? Self.encoder.encode(state) {
                try? data.write(to: target.appendingPathComponent(Self.stateName), options: .atomic)
            }
            if let thumbnail {
                Self.writeThumbnail(of: thumbnail, to: target.appendingPathComponent(Self.thumbnailName))
            }
        }
    }

    /// La capture d'origine et l'état dans lequel on l'a laissée.
    func load(_ id: String) -> (image: CGImage, state: CaptureState)? {
        queue.sync {}
        let source = folder(for: id)
        guard let loaded = ImageLoader.load(url: source.appendingPathComponent(Self.imageName)) else { return nil }
        let stored = (try? Data(contentsOf: source.appendingPathComponent(Self.stateName)))
            .flatMap { try? Self.decoder.decode(CaptureState.self, from: $0) }
        let state = stored ?? CaptureState(createdAt: Date(), pixelScale: Double(loaded.pixelScale), style: FrameStyle())
        return (loaded.image, state)
    }

    /// Vignette d'une capture (gardée en mémoire après la première lecture).
    func thumbnail(_ id: String) -> CGImage? {
        if let cached = thumbnails[id] { return cached }
        queue.sync {}
        let file = folder(for: id).appendingPathComponent(Self.thumbnailName)
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        thumbnails[id] = image
        return image
    }

    func remove(_ id: String) {
        let target = folder(for: id)
        entries.removeAll { $0.id == id }
        thumbnails[id] = nil
        queue.async { try? FileManager.default.removeItem(at: target) }
    }

    func removeAll() {
        for entry in entries { remove(entry.id) }
    }

    /// Ne garde que les `limit` captures les plus récentes.
    func prune(limit: Int) {
        guard entries.count > max(limit, 0) else { return }
        for entry in entries.suffix(entries.count - max(limit, 0)) { remove(entry.id) }
    }

    /// Attend la fin des écritures en cours (pour les tests, et avant de quitter l'app).
    func flush() {
        queue.sync {}
    }

    // MARK: Vignettes

    static func scaled(_ image: CGImage, maxSide: CGFloat) -> CGImage {
        let factor = min(1, maxSide / CGFloat(max(image.width, image.height, 1)))
        guard factor < 0.999 else { return image }
        let width = max(1, Int((CGFloat(image.width) * factor).rounded()))
        let height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage() ?? image
    }

    private static func writeThumbnail(of image: CGImage, to url: URL) {
        let small = scaled(image, maxSide: 480)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, small, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(destination)
    }
}

enum HistoryFormat {
    /// « Aujourd'hui à 14h03 », « Hier à 9h12 », « 17 nov. à 18h40 ».
    static func date(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = DateFormatter()
        time.locale = Locale(identifier: "fr_FR")
        time.timeZone = calendar.timeZone
        time.dateFormat = "H'h'mm"
        if calendar.isDate(date, inSameDayAs: now) { return "Aujourd'hui à \(time.string(from: date))" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Hier à \(time.string(from: date))"
        }
        let day = DateFormatter()
        day.locale = Locale(identifier: "fr_FR")
        day.timeZone = calendar.timeZone
        day.dateFormat = calendar.component(.year, from: date) == calendar.component(.year, from: now) ? "d MMM" : "d MMM yyyy"
        return "\(day.string(from: date)) à \(time.string(from: date))"
    }
}
