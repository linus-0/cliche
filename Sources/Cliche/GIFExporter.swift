import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Export d'une vidéo montée en GIF animé. Un GIF pèse vite très lourd : l'image est réduite
/// et la cadence limitée. À réserver aux séquences courtes.
final class GIFExporter {
    static let maxSize: (CGFloat, CGFloat) = (1000, 1000)
    static let framesPerSecond = 15.0
    /// Au-delà, on prévient : le fichier devient très lourd.
    static let comfortableDuration = 30.0
    /// Au-delà, on refuse : toutes les images d'un GIF doivent tenir en mémoire avant l'écriture
    /// du fichier, et une longue vidéo saturerait le Mac.
    static let maximumDuration = 90.0

    private let generator: AVAssetImageGenerator
    private var cancelled = false

    private init(generator: AVAssetImageGenerator) {
        self.generator = generator
    }

    func cancel() {
        cancelled = true
        generator.cancelAllCGImageGeneration()
    }

    /// `progress` et `completion` sont appelés sur le fil principal.
    /// `completion` reçoit `VideoError.cancelled` si l'export a été annulé.
    @discardableResult
    static func export(_ doc: EditorDocument,
                       to url: URL,
                       progress: @escaping (Double) -> Void,
                       completion: @escaping (Error?) -> Void) -> GIFExporter? {
        do {
            let rendered = try VideoRenderer.makeComposition(doc, maxSize: maxSize)
            let composition = rendered.composition
            let videoComposition = rendered.videoComposition
            let duration = composition.duration.seconds
            guard duration <= maximumDuration + 0.5 else {
                throw VideoError.exportFailed("la vidéo dépasse \(Int(maximumDuration)) secondes, c'est trop long pour un GIF")
            }
            let count = max(1, Int((duration * framesPerSecond).rounded(.down)))
            let times = (0..<count).map {
                NSValue(time: CMTime(seconds: Double($0) / framesPerSecond, preferredTimescale: 600))
            }

            try? FileManager.default.removeItem(at: url)
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString,
                                                                    count, nil) else {
                throw VideoError.exportFailed("impossible de créer le fichier GIF")
            }
            CGImageDestinationSetProperties(destination, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
            ] as CFDictionary)
            let frameProperties = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: 1 / framesPerSecond,
                    kCGImagePropertyGIFUnclampedDelayTime: 1 / framesPerSecond
                ]
            ] as CFDictionary

            let generator = AVAssetImageGenerator(asset: composition)
            generator.videoComposition = videoComposition
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let exporter = GIFExporter(generator: generator)

            var handled = 0
            var written = 0
            var failure: Error?
            // Les images arrivent une par une, dans l'ordre demandé, sur une file interne.
            generator.generateCGImagesAsynchronously(forTimes: times) { _, image, _, result, error in
                handled += 1
                if let image, result == .succeeded {
                    CGImageDestinationAddImage(destination, image, frameProperties)
                    written += 1
                } else if result == .failed, failure == nil {
                    failure = error
                }
                let done = handled
                DispatchQueue.main.async { progress(Double(done) / Double(count)) }
                guard handled == count else { return }

                let finalized = written > 0 && !exporter.cancelled && CGImageDestinationFinalize(destination)
                DispatchQueue.main.async {
                    if exporter.cancelled {
                        try? FileManager.default.removeItem(at: url)
                        completion(VideoError.cancelled)
                    } else if finalized {
                        completion(nil)
                    } else {
                        try? FileManager.default.removeItem(at: url)
                        completion(failure ?? VideoError.exportFailed("aucune image n'a pu être produite"))
                    }
                }
            }
            return exporter
        } catch {
            completion(error)
            return nil
        }
    }
}
