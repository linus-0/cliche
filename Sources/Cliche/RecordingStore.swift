import Foundation

/// Rangement des enregistrements : un dossier par enregistrement dans ~/Movies/Cliché,
/// avec la vidéo brute, le suivi de la souris et les réglages de montage.
enum RecordingStore {
    private enum Keys {
        static let zoom = "recording.zoomSettings"
        static let cursor = "recording.cursorSettings"
        static let camera = "recording.cameraSettings"
        static let audio = "recording.audioSettings"
    }

    /// Dossier des enregistrements : celui choisi dans les Réglages, sinon `~/Movies/Cliché`.
    static var baseFolder: URL {
        AppSettings.shared.recordingsFolderURL ?? defaultBaseFolder
    }

    static var defaultBaseFolder: URL {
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
        /// Vidéo de la webcam, si l'enregistrement en a une.
        let cameraURL: URL?
        /// Bandes son (son du Mac, micro) dont le fichier est bien là.
        let audio: [RecordingAudioFile]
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
        let camera = folder.appendingPathComponent(RecordingFiles.camera)
        let audio = (info.audio ?? []).filter {
            // Seulement les fichiers de Cliché, dans ce dossier.
            RecordingFiles.sideFiles.contains($0.file)
                && FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.file).path)
        }
        return Contents(folder: folder,
                        videoURL: folder.appendingPathComponent(RecordingFiles.video),
                        cameraURL: info.cameraOffset != nil && FileManager.default.fileExists(atPath: camera.path) ? camera : nil,
                        audio: audio,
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

    /// Annotations, recadrage et cadre de l'enregistrement, tels qu'on les a laissés.
    static func loadFrame(in folder: URL) -> CaptureState? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(RecordingFiles.frame)) else { return nil }
        return try? decoder.decode(CaptureState.self, from: data)
    }

    static func save(_ frame: CaptureState, in folder: URL) {
        guard let data = try? encoder.encode(frame) else { return }
        try? data.write(to: folder.appendingPathComponent(RecordingFiles.frame), options: .atomic)
    }

    /// Poids d'un dossier d'enregistrement sur le disque, en octets.
    static func size(of folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    /// Date d'un enregistrement : celle notée dans ses informations, sinon celle du dossier.
    static func date(of folder: URL) -> Date {
        if let data = try? Data(contentsOf: folder.appendingPathComponent(RecordingFiles.info)),
           let info = try? decoder.decode(RecordingInfo.self, from: data) {
            return info.createdAt
        }
        return (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
    }

    /// Met à la corbeille les enregistrements plus vieux que `days` jours. Renvoie ceux qui l'ont été.
    /// `keeping` : dossiers à ne pas toucher (ouverts dans un éditeur).
    @discardableResult
    static func trashRecordings(olderThan days: Int, in base: URL = baseFolder, now: Date = Date(),
                                keeping: Set<String> = []) -> [URL] {
        guard days > 0 else { return [] }
        let limit = now.addingTimeInterval(-Double(days) * 24 * 3600)
        var trashed: [URL] = []
        for folder in recent(limit: .max, in: base)
        where !keeping.contains(folder.lastPathComponent) && date(of: folder) < limit {
            if (try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)) != nil {
                trashed.append(folder)
            }
        }
        return trashed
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
        // Sans la vidéo de l'écran, le son et la webcam enregistrés à côté ne servent à rien non plus.
        let leftovers = Set([RecordingFiles.cursor, RecordingFiles.info, RecordingFiles.edit,
                             RecordingFiles.pending, RecordingFiles.journal, RecordingFiles.thumbnail,
                             RecordingFiles.frame, ".DS_Store"] + RecordingFiles.sideFiles)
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
        get { Defaults().zoom }
        set { Defaults().zoom = newValue }
    }

    static var defaultCursor: CursorSettings {
        get { Defaults().cursor }
        set { Defaults().cursor = newValue }
    }

    static var defaultCamera: CameraSettings {
        get { Defaults().camera }
        set { Defaults().camera = newValue }
    }

    static var defaultAudio: AudioSettings {
        get { Defaults().audio }
        set { Defaults().audio = newValue }
    }

    /// Les réglages de montage retenus d'un enregistrement à l'autre : zooms, curseur, pastille de la
    /// webcam et volumes. `store` : où ils sont gardés (les tests en donnent un à eux).
    struct Defaults {
        var store = UserDefaults.standard

        var zoom: ZoomSettings {
            get { stored(Keys.zoom) ?? ZoomSettings() }
            nonmutating set { save(newValue, Keys.zoom) }
        }

        var cursor: CursorSettings {
            get { stored(Keys.cursor) ?? CursorSettings() }
            nonmutating set { save(newValue, Keys.cursor) }
        }

        var camera: CameraSettings {
            get { stored(Keys.camera) ?? CameraSettings() }
            nonmutating set { save(newValue, Keys.camera) }
        }

        /// Volumes du micro et du son du Mac. Celui d'une vidéo importée n'est pas retenu : il corrige
        /// le son de cette vidéo-là.
        var audio: AudioSettings {
            get {
                var audio: AudioSettings = stored(Keys.audio) ?? AudioSettings()
                audio.videoVolume = AudioSettings().videoVolume
                return audio
            }
            nonmutating set { save(newValue, Keys.audio) }
        }

        /// Le montage d'un enregistrement tout neuf : les réglages de la dernière fois, sans zoom ni coupe.
        var newEdit: RecordingEdit {
            var edit = RecordingEdit(zoom: zoom, cursor: cursor)
            edit.audio = audio
            edit.camera = camera
            return edit
        }

        /// Retient ce qui a changé dans les réglages entre deux états du montage. Seul ce qu'on vient de
        /// régler est retenu : rouvrir un ancien enregistrement et y faire une coupe ne ramène pas ses
        /// réglages d'alors comme réglages des prochains.
        func remember(from old: RecordingEdit, to new: RecordingEdit) {
            if new.zoom != old.zoom { zoom = new.zoom }
            if new.cursor != old.cursor { cursor = new.cursor }
            if new.camera != old.camera { camera = new.camera }
            // Une bande son coupée (volume à 0) l'est pour cet enregistrement-là : le suivant ne doit pas
            // se retrouver muet sans qu'on l'ait demandé.
            var volumes = audio
            for volume in [\AudioSettings.systemVolume, \AudioSettings.microphoneVolume]
            where new.audio[keyPath: volume] != old.audio[keyPath: volume] && new.audio[keyPath: volume] > 0.001 {
                volumes[keyPath: volume] = new.audio[keyPath: volume]
            }
            if volumes != audio { audio = volumes }
        }

        private func stored<T: Decodable>(_ key: String) -> T? {
            store.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        }

        private func save<T: Encodable>(_ value: T, _ key: String) {
            if let data = try? JSONEncoder().encode(value) {
                store.set(data, forKey: key)
            }
        }
    }
}
