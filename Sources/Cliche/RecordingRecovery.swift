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

        // Le son et la webcam, enregistrés chacun dans leur fichier : gardés s'ils sont lisibles, et recalés
        // sur la vidéo grâce au journal (qui note le début de chaque fichier, et les pauses).
        let journal = CursorJournal.read(url: folder.appendingPathComponent(RecordingFiles.journal))
        var audio: [RecordingAudioFile] = []
        for kind in [AudioTrackKind.system, AudioTrackKind.microphone] {
            let file = RecordingFiles.audio(kind)
            if await isReadable(folder.appendingPathComponent(file), mediaType: .audio) {
                audio.append(RecordingAudioFile(kind: kind, file: file, offset: offset(of: file, in: journal)))
            } else {
                discard(folder.appendingPathComponent(file))
            }
        }
        var cameraOffset: Double?
        if await isReadable(folder.appendingPathComponent(RecordingFiles.camera), mediaType: .video) {
            cameraOffset = offset(of: RecordingFiles.camera, in: journal)
        } else {
            discard(folder.appendingPathComponent(RecordingFiles.camera))
        }

        let info = RecordingInfo(pixelWidth: Int(size.width.rounded()), pixelHeight: Int(size.height.rounded()),
                                 pointWidth: pending.pointWidth, pointHeight: pending.pointHeight,
                                 duration: duration, fps: pending.fps, kind: pending.kind, createdAt: pending.createdAt,
                                 audio: audio.isEmpty ? nil : audio, cameraOffset: cameraOffset)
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
        return CursorTracker.track(from: raw, start: start, duration: duration, pauses: journal.timeline)
    }

    /// Fichier annexe illisible (interrompu avant son premier fragment) : à la corbeille, comme le reste.
    private static func discard(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    /// Vrai si le fichier contient une piste de ce genre, avec quelque chose dedans.
    private static func isReadable(_ url: URL, mediaType: AVMediaType) async -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: mediaType).first,
              let range = try? await track.load(.timeRange) else { return false }
        return range.duration.seconds.isFinite && range.duration.seconds > 0.05
    }

    /// Retard du début d'un fichier annexe sur la première image de la vidéo, en temps enregistré.
    /// Sans journal (ou s'il ne dit rien de ce fichier), on suppose qu'ils ont commencé ensemble.
    private static func offset(of file: String, in journal: CursorJournal.Contents?) -> Double {
        guard let journal, let first = journal.firstFrame, let start = journal.mediaStarts[file] else { return 0 }
        let timeline = journal.timeline
        return timeline.recordingTime(start) - timeline.recordingTime(first)
    }
}
