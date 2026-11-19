import AVFoundation
import CoreGraphics
import Foundation

/// Vignettes réparties sur toute la vidéo source, affichées dans la piste des passages de la ligne
/// de temps pour s'y repérer. Elles sont produites en tâche de fond, à petite taille.
final class Filmstrip: ObservableObject {
    /// Une vignette par intervalle régulier du temps source ; nil tant qu'elle n'est pas prête.
    @Published private(set) var frames: [CGImage?]
    /// Durée de la vidéo source, en secondes.
    let duration: Double

    private var task: Task<Void, Never>?

    /// Nombre de vignettes pour une vidéo de cette durée : environ deux par seconde, entre 8 et 90.
    static func frameCount(duration: Double) -> Int {
        guard duration.isFinite, duration > 0 else { return 8 }
        return min(max(Int((duration * 2).rounded()), 8), 90)
    }

    /// Indice de la vignette la plus proche du temps source `time`, parmi `count`.
    static func index(for time: Double, duration: Double, count: Int) -> Int {
        guard count > 1, duration > 0, time.isFinite else { return 0 }
        let position = (time / duration * Double(count)).rounded(.down)
        return min(max(Int(position), 0), count - 1)
    }

    init(video: VideoSource) {
        duration = video.duration
        let count = Self.frameCount(duration: video.duration)
        frames = Array(repeating: nil, count: count)

        let generator = AVAssetImageGenerator(asset: video.asset)
        generator.appliesPreferredTrackTransform = true
        // Petites images, et pas besoin de l'instant exact : c'est beaucoup plus rapide.
        generator.maximumSize = CGSize(width: 320, height: 96)
        let tolerance = CMTime(seconds: max(0.25, video.duration / Double(count) / 2), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let duration = video.duration
        task = Task { [weak self] in
            for index in 0..<count {
                if Task.isCancelled { return }
                // Milieu de l'intervalle que représente cette vignette.
                let seconds = min(duration * (Double(index) + 0.5) / Double(count), max(0, duration - 0.05))
                let image = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
                guard let image else { continue }
                await MainActor.run { [weak self] in
                    guard let self, self.frames.indices.contains(index) else { return }
                    self.frames[index] = image
                }
            }
        }
    }

    deinit {
        task?.cancel()
    }
}
