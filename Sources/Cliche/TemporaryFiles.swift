import Foundation

/// Fichiers de travail que Cliché crée dans le dossier temporaire du Mac.
enum TemporaryFiles {
    /// Vidéos converties par ffmpeg : utiles seulement tant que leur éditeur est ouvert.
    static let conversions = FileManager.default.temporaryDirectory
        .appendingPathComponent("Cliché-conversions", isDirectory: true)

    /// Vidéos exportées pour le presse-papiers : gardées un moment, le temps d'être collées ailleurs.
    static let clipboard = FileManager.default.temporaryDirectory
        .appendingPathComponent("Cliché", isDirectory: true)

    /// À appeler au lancement : plus aucun éditeur n'utilise les vidéos converties,
    /// et une vidéo copiée il y a plus d'un jour ne sera plus collée.
    static func purge() {
        let manager = FileManager.default
        try? manager.removeItem(at: conversions)
        removeFiles(in: clipboard, olderThan: 24 * 3600)
    }

    static func removeFiles(in folder: URL, olderThan age: TimeInterval, now: Date = Date()) {
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(at: folder,
                                                      includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, now.timeIntervalSince(modified) > age {
                try? manager.removeItem(at: file)
            }
        }
    }
}
