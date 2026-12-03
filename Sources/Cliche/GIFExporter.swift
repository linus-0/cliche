import AVFoundation
import CoreGraphics

/// Réglage d'un export GIF : net (fluide, fidèle) ou léger (moins d'images, compression plus poussée).
enum GIFQuality: String, CaseIterable {
    case net
    case léger

    /// Images par seconde.
    var framesPerSecond: Double {
        switch self {
        case .net: 15
        case .léger: 10
        }
    }

    /// Compression avec perte (voir `GIFEncoder.Options.lossy`). Mesuré sur un enregistrement de 10 s avec
    /// zooms : net 5,4 Mo ; léger 3,4 Mo. Au-delà de 8, le gain est faible (perte 12 : 3,2 Mo) et des restes
    /// de texte défilé restent visibles sur un fond sombre.
    var lossy: Double {
        switch self {
        case .net: 5
        case .léger: 8
        }
    }

    var options: GIFEncoder.Options {
        var options = GIFEncoder.Options.standard
        options.lossy = lossy
        return options
    }
}

/// Export d'une vidéo montée en GIF animé, avec notre propre encodeur (`GIFEncoder`) : une palette
/// pour toute la vidéo, et chaque image ne contient que ce qui a changé. Une vidéo d'écran
/// (fenêtres, texte, curseur) donne ainsi un fichier léger ; une vidéo qui bouge partout reste lourde.
///
/// Deux passes sur la vidéo : quelques images réparties sur toute la durée pour la palette, puis
/// toutes les images, encodées et écrites au fur et à mesure (rien n'est gardé en mémoire).
final class GIFExporter {
    static let maxSize: (CGFloat, CGFloat) = (1000, 1000)
    /// Au-delà, on prévient : le fichier devient lourd.
    static let comfortableDuration = 30.0
    /// Au-delà, on refuse. (Les images ne sont plus gardées en mémoire : cette limite pourrait être
    /// relevée ; elle reste pour l'instant celle d'origine.)
    static let maximumDuration = 90.0
    /// Images lues (au plus) pour calculer la palette.
    static let paletteSamples = 24

    private let generator: AVAssetImageGenerator
    private let url: URL
    private let frameTimes: [NSValue]
    private let sampleTimes: [NSValue]
    private let framesPerSecond: Double
    private let options: GIFEncoder.Options
    private let progress: (Double) -> Void
    private let completion: (Error?) -> Void
    private var cancelled = false

    private var palette = GIFPaletteBuilder()
    private var frame: FrameBuffer?
    private var encoder: GIFEncoder?
    private var file: FileHandle?
    private var writeError: Error?
    private var frameError: Error?
    private var handled = 0

    private init(generator: AVAssetImageGenerator, url: URL, frameTimes: [NSValue], sampleTimes: [NSValue],
                 framesPerSecond: Double, options: GIFEncoder.Options,
                 progress: @escaping (Double) -> Void, completion: @escaping (Error?) -> Void) {
        self.generator = generator
        self.url = url
        self.frameTimes = frameTimes
        self.sampleTimes = sampleTimes
        self.framesPerSecond = framesPerSecond
        self.options = options
        self.progress = progress
        self.completion = completion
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
                       quality: GIFQuality,
                       progress: @escaping (Double) -> Void,
                       completion: @escaping (Error?) -> Void) -> GIFExporter? {
        export(doc, to: url, framesPerSecond: quality.framesPerSecond, options: quality.options,
               progress: progress, completion: completion)
    }

    /// Variante aux réglages libres, pour comparer des réglages (tests, mesures).
    @discardableResult
    static func export(_ doc: EditorDocument,
                       to url: URL,
                       framesPerSecond: Double,
                       options: GIFEncoder.Options,
                       progress: @escaping (Double) -> Void,
                       completion: @escaping (Error?) -> Void) -> GIFExporter? {
        do {
            let rendered = try VideoRenderer.makeComposition(doc, maxSize: maxSize)
            let composition = rendered.composition
            let duration = composition.duration.seconds
            guard duration <= maximumDuration + 0.5 else {
                throw VideoError.exportFailed("la vidéo dépasse \(Int(maximumDuration)) secondes, c'est trop long pour un GIF")
            }
            let count = max(1, Int((duration * framesPerSecond).rounded(.down)))
            func time(_ index: Int) -> NSValue {
                NSValue(time: CMTime(seconds: Double(index) / framesPerSecond, preferredTimescale: 600))
            }
            // Échantillon pour la palette : des images réparties régulièrement sur toute la vidéo
            // (une sur quatre pour une vidéo courte, `paletteSamples` au plus).
            let samples = min(count, paletteSamples, max(4, count / 4))
            let sampleIndices = (0..<samples).map { (2 * $0 + 1) * count / (2 * samples) }

            try? FileManager.default.removeItem(at: url)
            let generator = AVAssetImageGenerator(asset: composition)
            generator.videoComposition = rendered.videoComposition
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let exporter = GIFExporter(generator: generator, url: url,
                                       frameTimes: (0..<count).map(time), sampleTimes: sampleIndices.map(time),
                                       framesPerSecond: framesPerSecond, options: options,
                                       progress: progress, completion: completion)
            exporter.samplePalette()
            return exporter
        } catch {
            completion(error)
            return nil
        }
    }

    private var total: Double { Double(sampleTimes.count + frameTimes.count) }

    private func report() {
        let value = Double(handled) / total
        DispatchQueue.main.async { [progress] in progress(value) }
    }

    /// Première passe : la palette. Les images arrivent une par une, dans l'ordre, sur une file interne.
    private func samplePalette() {
        var remaining = sampleTimes.count
        generator.generateCGImagesAsynchronously(forTimes: sampleTimes) { [self] _, image, _, result, _ in
            if let image, result == .succeeded, let pixels = load(image), let frame {
                palette.add(rgba: pixels, width: frame.width, height: frame.height, bytesPerRow: 4 * frame.width)
            }
            handled += 1
            remaining -= 1
            report()
            guard remaining == 0 else { return }
            // Hors de la file du générateur, qui n'aime pas être relancé depuis son propre rappel.
            DispatchQueue.global(qos: .userInitiated).async { self.encodeFrames() }
        }
    }

    /// Seconde passe : chaque image est encodée et écrite dès qu'elle arrive.
    private func encodeFrames() {
        guard !cancelled, !palette.isEmpty, let frame else {
            finish()
            return
        }
        let builtPalette = palette.build()
        palette = GIFPaletteBuilder() // libère l'histogramme
        do {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw VideoError.exportFailed("impossible de créer le fichier GIF")
            }
            let file = try FileHandle(forWritingTo: url)
            self.file = file
            encoder = GIFEncoder(width: frame.width, height: frame.height, palette: builtPalette,
                                 options: options) { data in
                try file.write(contentsOf: data)
            }
        } catch {
            writeError = error
            finish()
            return
        }

        let step = 1 / framesPerSecond
        var remaining = frameTimes.count
        generator.generateCGImagesAsynchronously(forTimes: frameTimes) { [self] _, image, _, result, error in
            if cancelled, result != .cancelled { generator.cancelAllCGImageGeneration() }
            if let encoder, writeError == nil, !cancelled {
                if let image, result == .succeeded, let pixels = load(image) {
                    do {
                        try encoder.add(rgba: pixels, bytesPerRow: 4 * encoder.width, duration: step)
                    } catch {
                        writeError = error
                        generator.cancelAllCGImageGeneration()
                    }
                } else {
                    // Image perdue : la précédente reste affichée à sa place.
                    if result == .failed, frameError == nil { frameError = error }
                    encoder.extend(by: step)
                }
            }
            handled += 1
            remaining -= 1
            report()
            if remaining == 0 { finish() }
        }
    }

    private func finish() {
        var failure: Error? = writeError
        if !cancelled, failure == nil {
            if let encoder, encoder.frameCount > 0 {
                do { try encoder.finish() } catch { failure = error }
            } else {
                failure = frameError ?? VideoError.exportFailed("aucune image n'a pu être produite")
            }
        }
        try? file?.close()
        file = nil
        encoder = nil
        frame = nil
        let cancelled = self.cancelled
        DispatchQueue.main.async { [url, completion] in
            if cancelled {
                try? FileManager.default.removeItem(at: url)
                completion(VideoError.cancelled)
            } else if let failure {
                try? FileManager.default.removeItem(at: url)
                completion(failure)
            } else {
                completion(nil)
            }
        }
    }

    /// Pixels RGBA (sRGB) de l'image, dans un tampon réutilisé d'une image à l'autre.
    /// Toutes les images ont la taille de la première.
    private func load(_ image: CGImage) -> UnsafePointer<UInt8>? {
        if frame == nil { frame = FrameBuffer(width: image.width, height: image.height) }
        return frame?.load(image)
    }
}

/// Tampon RGBA 8 bits où l'on dessine chaque image de la vidéo.
private final class FrameBuffer {
    let width: Int
    let height: Int
    private let context: CGContext
    private let pixels: UnsafeMutablePointer<UInt8>

    init?(width: Int, height: Int) {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let pixels = UnsafeMutablePointer<UInt8>.allocate(capacity: 4 * width * height)
        guard let context = CGContext(data: pixels, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 4 * width, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            pixels.deallocate()
            return nil
        }
        context.interpolationQuality = .high
        self.width = width
        self.height = height
        self.context = context
        self.pixels = pixels
    }

    deinit { pixels.deallocate() }

    func load(_ image: CGImage) -> UnsafePointer<UInt8> {
        // Sur du noir : une image transparente par endroits devient noire, comme dans un MP4.
        context.setBlendMode(.copy)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setBlendMode(.normal)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return UnsafePointer(pixels)
    }
}
