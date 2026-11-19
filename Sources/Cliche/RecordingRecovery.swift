import AVFoundation
import Foundation

/// Récupération des enregistrements interrompus (plantage, coupure de courant, arrêt forcé).
///
/// Pendant un enregistrement, la vidéo est écrite par fragments et la souris dans un journal :
/// ce qui était sur le disque au moment de l'interruption suffit à reconstituer un enregistrement
/// complet, aux dernières secondes près.
enum RecordingRecovery {
    /// Plus courte vidéo qui vaille la peine d'être récupérée, en secondes.
    static let minimumDuration = 0.5

    /// Remet en état les enregistrements interrompus et renvoie leurs dossiers.
    /// À appeler au lancement, quand aucun enregistrement n'est en cours.
    static func recoverInterrupted(in base: URL = RecordingStore.baseFolder) async -> [URL] {
        var recovered: [URL] = []
        for folder in RecordingStore.interruptedFolders(in: base) {
            if await recover(folder) { recovered.append(folder) }
        }
        return recovered
    }

    /// Renvoie vrai si le dossier est redevenu un enregistrement utilisable.
    static func recover(_ folder: URL) async -> Bool {
        guard let pending = RecordingStore.loadPending(in: folder) else { return false }
        let videoURL = folder.appendingPathComponent(RecordingFiles.video)
        let asset = AVURLAsset(url: videoURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize),
              let duration = try? await asset.load(.duration).seconds,
              duration.isFinite, duration >= minimumDuration, size.width >= 2, size.height >= 2 else {
            // Rien de lisible : l'interruption est arrivée avant le premier fragment.
            // À la corbeille plutôt que supprimé : on ne détruit rien de notre propre chef.
            try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)
            return false
        }

        let info = RecordingInfo(pixelWidth: Int(size.width.rounded()), pixelHeight: Int(size.height.rounded()),
                                 pointWidth: pending.pointWidth, pointHeight: pending.pointHeight,
                                 duration: duration, fps: pending.fps, kind: pending.kind, createdAt: pending.createdAt)
        let cursor = cursorTrack(in: folder, duration: duration)
        do {
            try RecordingStore.write(info, cursor, in: folder)
        } catch {
            return false
        }
        RecordingStore.removeWorkFiles(in: folder)
        return true
    }

    /// Piste de la souris reconstituée à partir du journal ; nil si le journal manque ou ne dit pas
    /// quand la vidéo a commencé.
    static func cursorTrack(in folder: URL, duration: Double) -> CursorTrack? {
        guard let journal = CursorJournal.read(url: folder.appendingPathComponent(RecordingFiles.journal)),
              let start = journal.firstFrame, !journal.samples.isEmpty else { return nil }
        let raw = CursorTracker.RawTrack(samples: journal.samples, clicks: journal.clicks,
                                         shapes: journal.shapes, shapeChanges: journal.shapeChanges)
        return CursorTracker.track(from: raw, start: start, duration: duration)
    }
}
