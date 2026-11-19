import AVFoundation
import CoreGraphics
import ImageIO

enum VideoError: LocalizedError {
    case noVideoTrack
    case noFrame
    case compositionFailed
    case exportFailed(String)
    case cancelled
    case unsupportedFormat(String)

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "Ce fichier ne contient pas de piste vidéo."
        case .noFrame: return "Impossible de lire une image de la vidéo."
        case .compositionFailed: return "Impossible de préparer la vidéo."
        case .exportFailed(let detail): return "L'export a échoué : \(detail)"
        case .cancelled: return "Export annulé."
        case .unsupportedFormat(let ext):
            return """
            macOS ne sait pas lire les fichiers .\(ext). Cliché peut les convertir automatiquement en MP4 \
            grâce à ffmpeg, qui n'est pas installé sur ce Mac.

            Pour l'installer, tape dans le Terminal :
            brew install ffmpeg
            (Homebrew est nécessaire : https://brew.sh)

            Puis rouvre la vidéo dans Cliché.
            """
        }
    }
}

/// Une vidéo importée : pistes, durée, orientation, et lecture d'images à un instant donné.
final class VideoSource {
    let url: URL
    /// Nom affiché (celui du fichier d'origine, même après une conversion).
    var displayName: String
    let asset: AVURLAsset
    let videoTrack: AVAssetTrack
    let audioTracks: [AVAssetTrack]
    /// Ce que couvre chaque piste son dans le fichier (une piste peut commencer après la vidéo ou finir avant).
    let audioTimeRanges: [CMTimeRange]
    let duration: Double
    let naturalSize: CGSize
    let transform: CGAffineTransform
    /// Taille de l'image une fois l'orientation appliquée (vidéos de téléphone en portrait, etc.).
    let orientedSize: CGSize
    let frameRate: Float
    /// Vrai pour un fichier créé par Cliché (conversion ffmpeg) : il est supprimé
    /// dès que la vidéo n'est plus utilisée par aucun éditeur, aperçu ou export.
    var deletesFileWhenDone = false
    private let generator: AVAssetImageGenerator

    deinit {
        if deletesFileWhenDone { try? FileManager.default.removeItem(at: url) }
    }

    private init(url: URL, asset: AVURLAsset, videoTrack: AVAssetTrack, audioTracks: [AVAssetTrack],
                 audioTimeRanges: [CMTimeRange],
                 duration: Double, naturalSize: CGSize, transform: CGAffineTransform, frameRate: Float) {
        self.url = url
        self.displayName = url.lastPathComponent
        self.asset = asset
        self.videoTrack = videoTrack
        self.audioTracks = audioTracks
        self.audioTimeRanges = audioTimeRanges
        self.duration = duration
        self.naturalSize = naturalSize
        self.transform = transform
        let rotated = CGRect(origin: .zero, size: naturalSize).applying(transform)
        self.orientedSize = CGSize(width: abs(rotated.width).rounded(), height: abs(rotated.height).rounded())
        self.frameRate = frameRate

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        self.generator = generator
    }

    /// Charge la vidéo et renvoie aussi sa première image.
    static func load(url: URL) async throws -> (VideoSource, CGImage) {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoError.noVideoTrack
        }
        let (naturalSize, transform, frameRate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        // La durée qui compte est celle des images : un son qui dépasse un peu la fin de la vidéo ne doit
        // pas laisser des instants sans image.
        var length = duration.seconds
        if let range = try? await track.load(.timeRange), range.end.seconds.isFinite, range.end.seconds > 0.04 {
            length = min(length, range.end.seconds)
        }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        var audioRanges: [CMTimeRange] = []
        for audioTrack in audio {
            let range = try? await audioTrack.load(.timeRange)
            audioRanges.append(range ?? CMTimeRange(start: .zero, duration: duration))
        }
        let source = VideoSource(url: url, asset: asset, videoTrack: track, audioTracks: audio,
                                 audioTimeRanges: audioRanges,
                                 duration: max(length, 0.04), naturalSize: naturalSize,
                                 transform: transform, frameRate: frameRate)
        guard let first = await source.frame(at: min(0.05, source.duration / 2)) else {
            throw VideoError.noFrame
        }
        return (source, first)
    }

    func frame(at seconds: Double) async -> CGImage? {
        let clamped = max(0, min(seconds, duration - 0.001))
        let time = CMTime(seconds: clamped, preferredTimescale: 600)
        return try? await generator.image(at: time).image
    }

    /// Quelques images réparties sur toute la durée (pour détecter les bandes noires).
    func sampleFrames(count: Int) async -> [CGImage] {
        var frames: [CGImage] = []
        for i in 0..<count {
            let t = duration * (Double(i) + 0.5) / Double(count)
            if let image = await frame(at: t) { frames.append(image) }
        }
        return frames
    }

    /// Les enregistrements d'écran Retina sont en 2× : on adapte la taille des traits et des marges.
    var guessedPixelScale: CGFloat {
        let longSide = max(orientedSize.width, orientedSize.height)
        return longSide >= 2000 ? 2 : 1
    }

    /// Orientation à appliquer aux images brutes, d'après la transformation de la piste.
    var orientation: CGImagePropertyOrientation? {
        let t = transform
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.01 }
        if near(t.a, 0), near(t.b, 1), near(t.c, -1), near(t.d, 0) { return .right }
        if near(t.a, 0), near(t.b, -1), near(t.c, 1), near(t.d, 0) { return .left }
        if near(t.a, -1), near(t.b, 0), near(t.c, 0), near(t.d, -1) { return .down }
        return nil
    }
}

/// Une bande son du montage : la piste, ce qu'elle couvre dans son fichier, et son retard sur la vidéo.
struct Soundtrack {
    /// Voir `AudioTrackKind` : son du Mac, micro, ou son d'une vidéo importée.
    let kind: String
    /// Gardé en vie tant que la piste sert.
    let asset: AVAsset
    let track: AVAssetTrack
    let timeRange: CMTimeRange
    /// Retard du début du fichier sur celui de la vidéo, en secondes (négatif s'il a commencé avant).
    let offset: Double

    /// Bande son d'un fichier enregistré à côté de la vidéo ; nil s'il n'a pas de piste son lisible.
    static func load(url: URL, kind: String, offset: Double) async -> Soundtrack? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let range = try? await track.load(.timeRange), range.duration > .zero else { return nil }
        return Soundtrack(kind: kind, asset: asset, track: track, timeRange: range, offset: offset)
    }

    /// Les pistes son contenues dans la vidéo elle-même.
    static func embedded(in video: VideoSource) -> [Soundtrack] {
        zip(video.audioTracks, video.audioTimeRanges).map { track, range in
            Soundtrack(kind: AudioTrackKind.video, asset: video.asset, track: track, timeRange: range, offset: 0)
        }
    }
}

/// « 0:03,5 » : minutes, secondes et dixièmes, avec une virgule décimale.
func formatTime(_ seconds: Double) -> String {
    // Arrondi au dixième d'abord : 59,96 s s'écrit « 1:00,0 » et non « 0:60,0 ».
    let tenths = Int((max(0, seconds.isFinite ? seconds : 0) * 10).rounded())
    return String(format: "%d:%02d,%d", tenths / 600, (tenths % 600) / 10, tenths % 10)
}
