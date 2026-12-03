import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

// Ce qui donne le même rendu d'une capture à l'autre, et d'une personne à l'autre :
// les images de fond perso (gardées sur le disque) et les préréglages de style, qu'on peut
// exporter dans un fichier et envoyer à ses collègues.

/// Dossiers de Cliché dans « Application Support ».
enum AppSupport {
    static var base: URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return root.appendingPathComponent("Cliché", isDirectory: true)
    }

    /// Sous-dossier, créé au besoin.
    static func folder(_ name: String) -> URL {
        let url = base.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

// MARK: - Images de fond

/// Images de fond perso. Chaque image est copiée dans le dossier de l'app : elle reste disponible
/// pour les captures suivantes, même si le fichier d'origine est déplacé ou supprimé.
final class BackgroundLibrary: ObservableObject {
    static let shared = BackgroundLibrary(folder: AppSupport.folder("Fonds"))

    struct Item: Identifiable, Equatable {
        /// Nom du fichier dans le dossier : une empreinte du contenu, suivie de l'extension.
        let id: String
        let thumbnail: CGImage

        static func == (a: Item, b: Item) -> Bool { a.id == b.id }
    }

    @Published private(set) var items: [Item] = []
    private let folder: URL
    private var cache: [String: CGImage] = [:]

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let keys: [URLResourceKey] = [.creationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles])) ?? []
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }
        items = dated.sorted { $0.1 < $1.1 }.compactMap { file, _ in
            Self.thumbnail(of: file).map { Item(id: file.lastPathComponent, thumbnail: $0) }
        }
    }

    /// Ajoute une image à partir d'un fichier. Renvoie son identifiant, ou nil si le fichier n'est pas une image lisible.
    @discardableResult
    func add(fileAt url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return add(data: data, fileExtension: url.pathExtension)
    }

    /// La même image ajoutée deux fois (ou importée avec deux préréglages) n'est gardée qu'une fois.
    @discardableResult
    func add(data: Data, fileExtension: String) -> String? {
        guard CGImageSourceCreateWithData(data as CFData, nil).map({ CGImageSourceGetCount($0) > 0 }) == true else { return nil }
        let digest = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
        let cleaned = fileExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        let id = digest + "." + (cleaned.isEmpty ? "png" : cleaned)
        let file = folder.appendingPathComponent(id)
        if !FileManager.default.fileExists(atPath: file.path) {
            do {
                try data.write(to: file, options: .atomic)
            } catch {
                return nil
            }
        }
        if !items.contains(where: { $0.id == id }), let thumbnail = Self.thumbnail(of: file) {
            items.append(Item(id: id, thumbnail: thumbnail))
        }
        return items.contains(where: { $0.id == id }) ? id : nil
    }

    func contains(_ id: String) -> Bool {
        items.contains { $0.id == id }
    }

    /// L'image en pleine définition (gardée en mémoire après la première lecture).
    func image(_ id: String) -> CGImage? {
        if let cached = cache[id] { return cached }
        guard contains(id), let loaded = ImageLoader.load(url: folder.appendingPathComponent(id)) else { return nil }
        cache[id] = loaded.image
        return loaded.image
    }

    /// Contenu du fichier, pour le joindre à un préréglage exporté.
    func data(_ id: String) -> Data? {
        guard contains(id) else { return nil }
        return try? Data(contentsOf: folder.appendingPathComponent(id))
    }

    func remove(_ id: String) {
        guard contains(id) else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id))
        cache[id] = nil
        items.removeAll { $0.id == id }
    }

    private static func thumbnail(of file: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 160
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

// MARK: - Préréglages de style

/// Les images (captures) et les vidéos (enregistrements, vidéos importées, GIF) ont chacune leur cadre
/// par défaut et leur liste de préréglages. Les couleurs perso et les images de fond restent communes.
enum StyleKind {
    case image
    case video
}

/// Un style nommé : le cadre (fond, marge, coins, ombre, format) et, si on veut, les couleurs d'annotation perso.
struct StylePreset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var style: FrameStyle
    var palette: [RGBA]?
}

/// Contenu d'un fichier de préréglage (`.clichestyle`) : le style, et l'image de fond s'il en utilise une.
struct StylePresetFile: Codable {
    var version = 1
    var preset: StylePreset
    var backgroundImage: Data?
    var backgroundImageExtension: String?
}

enum StylePresetError: LocalizedError {
    case unreadable

    var errorDescription: String? {
        "Ce fichier n'est pas un préréglage de style Cliché lisible."
    }
}

/// Une liste de préréglages, gardée dans un fichier. Les images gardent le fichier d'origine
/// (« Préréglages.json », toujours lu par les anciennes versions) ; les vidéos ont le leur.
final class StylePresetStore: ObservableObject {
    static let images = StylePresetStore(file: imagesFile, backgrounds: .shared)
    /// À la première ouverture, la liste des vidéos part d'une copie de celle des images : personne ne perd
    /// ses préréglages. Ensuite les deux listes sont indépendantes.
    static let videos = StylePresetStore(file: AppSupport.base.appendingPathComponent("Préréglages vidéo.json"),
                                         backgrounds: .shared, seededFrom: imagesFile)
    private static var imagesFile: URL { AppSupport.base.appendingPathComponent("Préréglages.json") }

    static func shared(for kind: StyleKind) -> StylePresetStore {
        kind == .image ? images : videos
    }

    static let fileExtension = "clichestyle"
    static var fileType: UTType { UTType(filenameExtension: fileExtension) ?? .json }

    @Published private(set) var presets: [StylePreset] = []
    private let file: URL
    private let backgrounds: BackgroundLibrary

    /// - Parameter seededFrom: si `file` n'existe pas encore, la liste part une fois de celle de ce fichier
    ///   (copie écrite aussitôt, même vide : la copie n'a lieu qu'une fois).
    init(file: URL, backgrounds: BackgroundLibrary, seededFrom seed: URL? = nil) {
        self.file = file
        self.backgrounds = backgrounds
        if FileManager.default.fileExists(atPath: file.path) {
            presets = Self.read(file) ?? []
        } else if let seed {
            presets = (Self.read(seed) ?? []).map { preset in
                var copy = preset
                copy.id = UUID()
                return copy
            }
            persist()
        }
    }

    private static func read(_ file: URL) -> [StylePreset]? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode([StylePreset].self, from: data)
    }

    /// Enregistre un style sous ce nom. Un préréglage du même nom est remplacé.
    @discardableResult
    func save(name: String, style: FrameStyle, palette: [RGBA]?) -> StylePreset {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let palette = palette.flatMap { $0.isEmpty ? nil : $0 }
        if let index = presets.firstIndex(where: { $0.name.caseInsensitiveCompare(cleaned) == .orderedSame }) {
            presets[index].style = style
            presets[index].palette = palette
            persist()
            return presets[index]
        }
        let preset = StylePreset(name: cleaned.isEmpty ? "Style" : cleaned, style: style, palette: palette)
        presets.append(preset)
        persist()
        return preset
    }

    func remove(_ id: UUID) {
        presets.removeAll { $0.id == id }
        persist()
    }

    /// Fichier à envoyer à un collègue : le préréglage, avec son image de fond s'il en a une.
    func exportData(for preset: StylePreset) -> Data? {
        var content = StylePresetFile(preset: preset)
        if preset.style.background == .image, let id = preset.style.backgroundImageID {
            content.backgroundImage = backgrounds.data(id)
            content.backgroundImageExtension = (id as NSString).pathExtension
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(content)
    }

    /// Lit un fichier de préréglage : son image de fond rejoint la bibliothèque, le style cette liste.
    /// Le format n'a pas changé : un fichier exporté par une ancienne version s'importe tel quel.
    @discardableResult
    func importData(_ data: Data) throws -> StylePreset {
        guard let content = try? JSONDecoder().decode(StylePresetFile.self, from: data) else {
            throw StylePresetError.unreadable
        }
        var style = content.preset.style
        if style.background == .image {
            if let image = content.backgroundImage,
               let id = backgrounds.add(data: image, fileExtension: content.backgroundImageExtension ?? "png") {
                style.backgroundImageID = id
            } else {
                // Image absente ou illisible : on retombe sur le premier dégradé plutôt que sur un fond vide.
                style.background = .gradient(0)
                style.backgroundImageID = nil
            }
        }
        return save(name: content.preset.name, style: style, palette: content.preset.palette)
    }

    private func persist() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(presets) {
            try? data.write(to: file, options: .atomic)
        }
    }
}
