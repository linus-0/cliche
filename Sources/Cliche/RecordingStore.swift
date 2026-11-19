import Foundation

/// Rangement des enregistrements : un dossier par enregistrement dans ~/Movies/Cliché,
/// avec la vidéo brute, le suivi de la souris et les réglages de montage.
enum RecordingStore {
    private enum Keys {
        static let zoom = "recording.zoomSettings"
        static let cursor = "recording.cursorSettings"
    }

    static var baseFolder: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies")
        return movies.appendingPathComponent("Cliché", isDirectory: true)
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

    /// Crée le dossier d'un nouvel enregistrement, nommé d'après la date.
    static func newFolder(in base: URL = baseFolder, now: Date = Date()) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "yyyy-MM-dd 'à' HH.mm.ss"
        let name = folderPrefix + formatter.string(from: now)
        var folder = base.appendingPathComponent(name, isDirectory: true)
        var suffix = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = base.appendingPathComponent("\(name) (\(suffix))", isDirectory: true)
            suffix += 1
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func isRecordingFolder(_ url: URL) -> Bool {
        let files = FileManager.default
        return files.fileExists(atPath: url.appendingPathComponent(RecordingFiles.video).path)
            && files.fileExists(atPath: url.appendingPathComponent(RecordingFiles.info).path)
    }

    /// Dossier d'enregistrement auquel appartient ce fichier (le dossier lui-même, ou celui de sa vidéo).
    static func recordingFolder(containing url: URL) -> URL? {
        if isRecordingFolder(url) { return url }
        let parent = url.deletingLastPathComponent()
        return url.lastPathComponent == RecordingFiles.video && isRecordingFolder(parent) ? parent : nil
    }

    struct Contents {
        let folder: URL
        let videoURL: URL
        let info: RecordingInfo
        let track: CursorTrack
        /// Montage enregistré lors d'une ouverture précédente.
        let edit: RecordingEdit?
    }

    static func load(folder: URL) throws -> Contents {
        let info = try decoder.decode(RecordingInfo.self,
                                      from: Data(contentsOf: folder.appendingPathComponent(RecordingFiles.info)))
        // Sans suivi de la souris l'enregistrement reste utilisable : pas de curseur, zooms manuels seulement.
        let track = (try? Data(contentsOf: folder.appendingPathComponent(RecordingFiles.cursor)))
            .flatMap { try? decoder.decode(CursorTrack.self, from: $0) } ?? .empty
        return Contents(folder: folder,
                        videoURL: folder.appendingPathComponent(RecordingFiles.video),
                        info: info,
                        track: track,
                        edit: loadEdit(in: folder))
    }

    static func loadEdit(in folder: URL) -> RecordingEdit? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(RecordingFiles.edit)) else { return nil }
        return try? decoder.decode(RecordingEdit.self, from: data)
    }

    static func save(_ edit: RecordingEdit, in folder: URL) {
        guard let data = try? encoder.encode(edit) else { return }
        try? data.write(to: folder.appendingPathComponent(RecordingFiles.edit), options: .atomic)
    }

    /// Enregistrements les plus récents d'abord.
    static func recent(limit: Int = 10, in base: URL = baseFolder) -> [URL] {
        let keys: [URLResourceKey] = [.creationDateKey, .isDirectoryKey]
        let folders = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: keys,
                                                                    options: [.skipsHiddenFiles])) ?? []
        return folders
            .filter { isRecordingFolder($0) }
            .map { ($0, (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map { $0.0 }
    }

    // MARK: - Enregistrements interrompus ou ratés

    /// Début du nom de tous les dossiers créés par `newFolder`.
    static let folderPrefix = "Enregistrement "

    static func savePending(_ pending: PendingRecording, in folder: URL) {
        guard let data = try? encoder.encode(pending) else { return }
        try? data.write(to: folder.appendingPathComponent(RecordingFiles.pending), options: .atomic)
    }

    static func loadPending(in folder: URL) -> PendingRecording? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(RecordingFiles.pending)) else { return nil }
        return try? decoder.decode(PendingRecording.self, from: data)
    }

    /// Retire les fichiers de travail d'un enregistrement qui s'est terminé (bien ou mal).
    static func removeWorkFiles(in folder: URL) {
        for name in [RecordingFiles.pending, RecordingFiles.journal] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    static func write(_ info: RecordingInfo, _ track: CursorTrack?, in folder: URL) throws {
        if let track {
            try encoder.encode(track).write(to: folder.appendingPathComponent(RecordingFiles.cursor), options: .atomic)
        }
        try encoder.encode(info).write(to: folder.appendingPathComponent(RecordingFiles.info), options: .atomic)
    }

    private static func subfolders(of base: URL) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isDirectoryKey],
                                                                      options: [.skipsHiddenFiles])) ?? []
        return contents.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    /// Dossiers dont l'enregistrement a été interrompu : la vidéo et le témoin « en cours » sont là,
    /// pas les informations écrites à la fin.
    static func interruptedFolders(in base: URL = baseFolder) -> [URL] {
        let files = FileManager.default
        return subfolders(of: base).filter { folder in
            files.fileExists(atPath: folder.appendingPathComponent(RecordingFiles.video).path)
                && files.fileExists(atPath: folder.appendingPathComponent(RecordingFiles.pending).path)
                && !files.fileExists(atPath: folder.appendingPathComponent(RecordingFiles.info).path)
        }
    }

    /// Supprime le dossier s'il ne contient pas de vidéo (enregistrement raté ou annulé).
    /// Par prudence, un dossier où se trouve un fichier que Cliché ne connaît pas est laissé tel quel.
    @discardableResult
    static func removeIfEmpty(_ folder: URL) -> Bool {
        let files = FileManager.default
        guard let contents = try? files.contentsOfDirectory(atPath: folder.path) else { return false }
        let leftovers: Set<String> = [RecordingFiles.cursor, RecordingFiles.info, RecordingFiles.edit,
                                      RecordingFiles.pending, RecordingFiles.journal, ".DS_Store"]
        guard contents.allSatisfy({ leftovers.contains($0) }) else { return false }
        return (try? files.removeItem(at: folder)) != nil
    }

    /// À appeler au lancement, quand aucun enregistrement n'est en cours : retire les dossiers
    /// laissés vides par un enregistrement raté.
    static func removeEmptyFolders(in base: URL = baseFolder) {
        for folder in subfolders(of: base) where folder.lastPathComponent.hasPrefix(folderPrefix) {
            removeIfEmpty(folder)
        }
    }

    // MARK: - Réglages repris pour le prochain enregistrement

    static var defaultZoom: ZoomSettings {
        get { stored(Keys.zoom) ?? ZoomSettings() }
        set { store(newValue, Keys.zoom) }
    }

    static var defaultCursor: CursorSettings {
        get { stored(Keys.cursor) ?? CursorSettings() }
        set { store(newValue, Keys.cursor) }
    }

    private static func stored<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func store<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
