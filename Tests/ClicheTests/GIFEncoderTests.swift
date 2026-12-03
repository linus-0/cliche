import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Cliche

// Encodeur GIF maison : justesse (relu par ImageIO image par image) et poids, comparé à l'ancien
// export par ImageIO sur une vidéo fabriquée qui ressemble à un enregistrement d'écran.

// MARK: - Outils

/// Images d'un GIF telles qu'ImageIO les montre (RGBA sRGB, image complète), et leurs durées.
private func decodeGIF(_ data: Data) throws -> (frames: [[UInt8]], delays: [Double], width: Int, height: Int) {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    var frames: [[UInt8]] = [], delays: [Double] = []
    var width = 0, height = 0
    for index in 0..<CGImageSourceGetCount(source) {
        let image = try #require(CGImageSourceCreateImageAtIndex(source, index, nil))
        width = image.width
        height = image.height
        frames.append(rgba(of: image))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        delays.append((gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? 0)
    }
    return (frames, delays, width, height)
}

private func rgba(of image: CGImage) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 4 * image.width * image.height)
    let ctx = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                        bytesPerRow: 4 * image.width, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return bytes
}

/// Plus grand écart sur une composante entre deux images RGBA, dans le rectangle donné (toute l'image sinon).
private func maxError(_ a: [UInt8], _ b: [UInt8], width: Int, in rect: (Int, Int, Int, Int)? = nil) -> Int {
    let height = a.count / 4 / width
    let (x0, y0, x1, y1) = rect ?? (0, 0, width, height)
    var worst = 0
    for y in max(0, y0)..<max(max(0, y0), min(height, y1)) {
        for x in max(0, x0)..<max(max(0, x0), min(width, x1)) {
            let i = 4 * (y * width + x)
            for c in 0..<3 { worst = max(worst, abs(Int(a[i + c]) - Int(b[i + c]))) }
        }
    }
    return worst
}

/// Écart moyen par composante, et part des pixels dont l'écart dépasse `limit` sur une composante.
private func errorStats(_ a: [UInt8], _ b: [UInt8], limit: Int) -> (mean: Double, outliers: Double) {
    var sum = 0, outliers = 0
    let pixels = a.count / 4
    for p in 0..<pixels {
        var worst = 0
        for c in 0..<3 {
            let d = abs(Int(a[4 * p + c]) - Int(b[4 * p + c]))
            sum += d
            worst = max(worst, d)
        }
        if worst > limit { outliers += 1 }
    }
    return (Double(sum) / Double(3 * pixels), Double(outliers) / Double(pixels))
}

/// Image unie avec un carré d'une autre couleur en (x, y).
private func squareFrame(width: Int, height: Int, x: Int, y: Int, size: Int = 12,
                         background: (UInt8, UInt8, UInt8) = (240, 120, 160),
                         square: (UInt8, UInt8, UInt8) = (20, 20, 30)) -> [UInt8] {
    var bytes = [UInt8](repeating: 255, count: 4 * width * height)
    for py in 0..<height {
        for px in 0..<width {
            let inside = px >= x && px < x + size && py >= y && py < y + size
            let c = inside ? square : background
            let i = 4 * (py * width + px)
            bytes[i] = c.0; bytes[i + 1] = c.1; bytes[i + 2] = c.2
        }
    }
    return bytes
}

// MARK: - Séquence qui ressemble à une vidéo d'écran

/// Une fenêtre sombre avec du code qui s'écrit peu à peu et un curseur qui se déplace (position au
/// sous-pixel près, donc lissage différent à chaque image). `framed` : posée sur un fond en dégradé rose,
/// avec coins arrondis et ombre (sinon la fenêtre remplit l'image, comme un enregistrement d'écran
/// que Cliché encadre lui-même).
private struct ScreenScene {
    let width: Int, height: Int
    let duration: Double
    var framed = true

    private static let code: [(String, (CGFloat, CGFloat, CGFloat))] = [
        ("import Foundation", (0.98, 0.45, 0.62)),
        ("", (1, 1, 1)),
        ("/// Exporte la vidéo en GIF animé, image par image.", (0.45, 0.5, 0.55)),
        ("final class GIFExporter {", (0.55, 0.75, 1)),
        ("    static let maxSize: (CGFloat, CGFloat) = (1000, 1000)", (0.9, 0.9, 0.9)),
        ("    static let framesPerSecond = 15.0", (0.9, 0.9, 0.9)),
        ("    private let generator: AVAssetImageGenerator", (0.9, 0.9, 0.9)),
        ("    private var cancelled = false", (1, 0.75, 0.4)),
        ("", (1, 1, 1)),
        ("    func cancel() {", (0.55, 0.75, 1)),
        ("        cancelled = true", (0.9, 0.9, 0.9)),
        ("        generator.cancelAllCGImageGeneration()", (0.6, 0.9, 0.6)),
        ("    }", (0.55, 0.75, 1)),
        ("", (1, 1, 1)),
        ("    // Les images arrivent une par une, dans l'ordre demandé.", (0.45, 0.5, 0.55)),
        ("    static func export(_ doc: EditorDocument, to url: URL) {", (0.55, 0.75, 1)),
        ("        let count = max(1, Int(duration * framesPerSecond))", (0.9, 0.9, 0.9)),
        ("        let times = (0..<count).map { Double($0) / framesPerSecond }", (0.9, 0.9, 0.9)),
        ("        try? FileManager.default.removeItem(at: url)", (1, 0.75, 0.4)),
        ("    }", (0.55, 0.75, 1)),
        ("}", (0.55, 0.75, 1))
    ]

    /// Position du curseur : il se promène pendant la première moitié, s'arrête, puis repart à la fin.
    func cursor(at t: Double) -> CGPoint {
        let u: Double
        if t < duration * 0.45 { u = t / (duration * 0.45) } else if t < duration * 0.8 { u = 1 } else {
            u = 1 + (t - duration * 0.8) / (duration * 0.2)
        }
        let w = Double(width), h = Double(height)
        return CGPoint(x: w * (0.18 + 0.52 * (0.5 + 0.5 * sin(u * 2.3))) + 0.37 * u, y: h * (0.2 + 0.5 * (0.5 + 0.5 * cos(u * 1.7))))
    }

    func frame(at t: Double) -> (CGImage, [UInt8]) {
        var bytes = [UInt8](repeating: 0, count: 4 * width * height)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 4 * width,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Origine en haut à gauche.
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        let w = CGFloat(width), h = CGFloat(height)

        var panel = CGRect(x: 0, y: 0, width: w, height: h)
        let dark = CGColor(srgbRed: 0.12, green: 0.12, blue: 0.15, alpha: 1)
        if framed {
            let gradient = CGGradient(colorsSpace: space, colors: [
                CGColor(srgbRed: 0.99, green: 0.76, blue: 0.85, alpha: 1),
                CGColor(srgbRed: 0.93, green: 0.42, blue: 0.62, alpha: 1)
            ] as CFArray, locations: [0, 1])!
            ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: w, y: h), options: [])
            panel = CGRect(x: 60, y: 50, width: w - 120, height: h - 100)
            let path = CGPath(roundedRect: panel, cornerWidth: 12, cornerHeight: 12, transform: nil)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 40, color: CGColor(gray: 0, alpha: 0.45))
            ctx.setFillColor(dark)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.restoreGState()
        } else {
            ctx.setFillColor(dark)
            ctx.fill(panel)
        }
        // Barre de titre et ses trois pastilles.
        ctx.setFillColor(CGColor(srgbRed: 0.17, green: 0.17, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: panel.minX, y: panel.minY + 12, width: panel.width, height: 22))
        for (k, color) in [(1.0, 0.37, 0.34), (1.0, 0.74, 0.18), (0.16, 0.79, 0.25)].enumerated() {
            ctx.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: panel.minX + 16 + CGFloat(k) * 20, y: panel.minY + 12, width: 12, height: 12))
        }

        // Le code s'écrit à partir du milieu de la vidéo (environ 25 caractères par seconde).
        let typed = t < duration * 0.45 ? 260 : 260 + Int((t - duration * 0.45) * 25)
        var shown = 0
        let font = CTFontCreateWithName("Menlo" as CFString, 14, nil)
        for (line, (text, color)) in Self.code.enumerated() {
            let visible = String(text.prefix(max(0, typed - shown)))
            shown += text.count + 1
            guard !visible.isEmpty else { continue }
            let attributes = [kCTFontAttributeName: font,
                              kCTForegroundColorAttributeName: CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1)]
                as CFDictionary
            let ctLine = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, visible as CFString, attributes))
            ctx.saveGState()
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.textPosition = CGPoint(x: panel.minX + 24, y: panel.minY + 64 + CGFloat(line) * 20)
            CTLineDraw(ctLine, ctx)
            ctx.restoreGState()
        }

        // Curseur : flèche noire bordée de blanc, avec une ombre douce.
        let p = cursor(at: t)
        let arrow = CGMutablePath()
        arrow.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 22), CGPoint(x: 5, y: 17), CGPoint(x: 9, y: 26),
                                 CGPoint(x: 13, y: 24), CGPoint(x: 9, y: 16), CGPoint(x: 16, y: 16)])
        arrow.closeSubpath()
        ctx.saveGState()
        ctx.translateBy(x: p.x, y: p.y)
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 4, color: CGColor(gray: 0, alpha: 0.4))
        ctx.addPath(arrow)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        ctx.setLineWidth(1.5)
        ctx.drawPath(using: .fillStroke)
        ctx.restoreGState()

        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * width,
                            space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return (image, bytes)
    }
}

// MARK: - Justesse

@Test func gifSeRelitImageParImageSansTraineeDuCurseur() throws {
    let width = 120, height = 80, fps = 15.0
    // Le carré va de gauche à droite, s'arrête trois images, puis repart.
    let positions = [10, 20, 30, 40, 40, 40, 40, 70, 90]
    let frames = positions.map { squareFrame(width: width, height: height, x: $0, y: 30) }
    let data = try GIFEncoder.encode(frames: frames, width: width, height: height,
                                     durations: Array(repeating: 1 / fps, count: frames.count))
    #expect(data.starts(with: Array("GIF89a".utf8)))
    let decoded = try decodeGIF(data)
    #expect(decoded.width == width && decoded.height == height)
    // Les trois images identiques n'en font qu'une, affichée plus longtemps.
    #expect(decoded.frames.count == 6)
    let total = decoded.delays.reduce(0, +)
    #expect(abs(total - Double(frames.count) / fps) < 0.011, "durée totale : \(total)")
    #expect(abs(decoded.delays[3] - 4 / fps) < 0.011, "image fusionnée : \(decoded.delays[3])")
    // Chaque image relue est celle de départ : peu de couleurs, donc la palette les a toutes, exactement.
    let distinct = [0, 1, 2, 3, 7, 8]
    for (shown, source) in distinct.enumerated() {
        #expect(maxError(decoded.frames[shown], frames[source], width: width) == 0, "image \(shown)")
    }
    // Pas de traînée : là où était le carré, on revoit le fond.
    #expect(maxError(decoded.frames.last!, frames.last!, width: width, in: (10, 30, 52, 42)) == 0)
}

@Test func gifFusionneSansDeriveDeLaDureeTotale() throws {
    let width = 16, height = 16
    // 1/15 s ne tombe pas juste en centièmes : la durée totale doit rester exacte malgré tout.
    let frames = (0..<45).map { squareFrame(width: width, height: height, x: $0 % 2 == 0 ? 0 : 4, y: 0, size: 4) }
    let data = try GIFEncoder.encode(frames: frames, width: width, height: height,
                                     durations: Array(repeating: 1 / 15, count: frames.count))
    let decoded = try decodeGIF(data)
    #expect(decoded.frames.count == 45)
    #expect(abs(decoded.delays.reduce(0, +) - 3) < 0.001, "durée : \(decoded.delays.reduce(0, +))")
    #expect(decoded.delays.allSatisfy { $0 >= 0.02 })
    // Une image unique pendant 2 s, et rien d'autre.
    let still = try GIFEncoder.encode(frames: Array(repeating: frames[0], count: 30), width: width, height: height,
                                      durations: Array(repeating: 1 / 15, count: 30))
    let stillDecoded = try decodeGIF(still)
    #expect(stillDecoded.frames.count == 1 && abs(stillDecoded.delays[0] - 2) < 0.001)
}

/// Beaucoup de couleurs en désordre : le dictionnaire LZW se remplit (codes de 12 bits) et repart de zéro.
@Test func gifLZWDictionnairePleinEtCodesDeDouzeBits() throws {
    let width = 300, height = 200
    var seed: UInt64 = 0x1234_5678
    let colors: [(UInt8, UInt8, UInt8)] = (0..<200).map { (k: Int) -> (UInt8, UInt8, UInt8) in
        (UInt8(k), UInt8(k * 37 % 256), UInt8(k * 91 % 256))
    }
    var frames: [[UInt8]] = []
    for _ in 0..<2 {
        var bytes = [UInt8](repeating: 255, count: 4 * width * height)
        for p in 0..<width * height {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            // Des plages de longueur variable, pour que le dictionnaire serve vraiment.
            let c = colors[Int(seed % 200) / (p % 7 == 0 ? 1 : 25)]
            bytes[4 * p] = c.0; bytes[4 * p + 1] = c.1; bytes[4 * p + 2] = c.2
        }
        frames.append(bytes)
    }
    for options in [GIFEncoder.Options(), GIFEncoder.Options(tolerance: 0, lossy: 0, dither: 0)] {
        let data = try GIFEncoder.encode(frames: frames, width: width, height: height, durations: [0.1, 0.1], options: options)
        let decoded = try decodeGIF(data)
        #expect(decoded.frames.count == 2)
        for k in 0..<2 { #expect(maxError(decoded.frames[k], frames[k], width: width) == 0, "image \(k)") }
    }
}

/// Avec perte et tramage, l'image relue reste proche de la source, et le curseur ne laisse pas de trace.
@Test func gifAvecPerteEtTramageResteFidele() throws {
    let scene = ScreenScene(width: 320, height: 200, duration: 1)
    let positions = [0.0, 0.2, 0.4, 0.45, 0.6, 0.9]
    let frames = positions.map { scene.frame(at: $0).1 }
    for options in [GIFEncoder.Options(), GIFEncoder.Options(tolerance: 3, lossy: 8, dither: 0),
                    GIFEncoder.Options(tolerance: 3, lossy: 0, dither: 6)] {
        let data = try GIFEncoder.encode(frames: frames, width: scene.width, height: scene.height,
                                         durations: Array(repeating: 0.1, count: frames.count), options: options)
        let decoded = try decodeGIF(data)
        #expect(abs(decoded.delays.reduce(0, +) - 0.6) < 0.011)
        let last = decoded.frames.last!
        let stats = errorStats(last, frames.last!, limit: 40)
        #expect(stats.mean < 3 + options.dither / 2, "écart moyen : \(stats.mean) (\(options))")
        #expect(stats.outliers < 0.002, "pixels très faux : \(stats.outliers) (\(options))")
        // Là où était le curseur au début (et plus à la fin) : le fond, pas de traînée.
        let start = scene.cursor(at: 0)
        let zone = (Int(start.x) - 4, Int(start.y) - 4, Int(start.x) + 22, Int(start.y) + 32)
        #expect(maxError(last, frames.last!, width: scene.width, in: zone) <= 30 + Int(options.dither),
                "traînée : \(maxError(last, frames.last!, width: scene.width, in: zone)) (\(options))")
    }
}

// MARK: - Poids

/// Écrit la scène en vidéo H.264 à 30 images par seconde, comme un enregistrement d'écran.
private func makeScreenMovie(_ scene: ScreenScene, at url: URL, fps: Int = 30) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: scene.width,
        AVVideoHeightKey: scene.height,
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
        ],
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000]
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: scene.width,
        kCVPixelBufferHeightKey as String: scene.height
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? VideoError.noFrame }
    writer.startSession(atSourceTime: .zero)
    let frames = Int(scene.duration * Double(fps))
    for index in 0..<frames {
        var waited = 0
        while !input.isReadyForMoreMediaData {
            guard waited < 2000 else { throw VideoError.exportFailed("l'écriture de la vidéo de test n'avance plus") }
            try await Task.sleep(nanoseconds: 2_000_000)
            waited += 1
        }
        let buffer = try makePixelBuffer(width: scene.width, height: scene.height,
                                         picture: scene.frame(at: Double(index) / Double(fps)).0)
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps))) else {
            throw writer.error ?? VideoError.noFrame
        }
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(fps)))
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? VideoError.noFrame }
}

/// L'export d'avant : ImageIO, 15 images par seconde, chaque image donnée entière.
@MainActor
private func exportWithImageIO(_ doc: EditorDocument, to url: URL) async throws {
    let rendered = try VideoRenderer.makeComposition(doc, maxSize: (1000, 1000))
    let fps = 15.0
    let count = max(1, Int((rendered.composition.duration.seconds * fps).rounded(.down)))
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil))
    CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps,
                                                      kCGImagePropertyGIFUnclampedDelayTime: 1 / fps]] as CFDictionary
    let generator = renderedFrames(rendered)
    for index in 0..<count {
        let image = try await generator.image(at: CMTime(seconds: Double(index) / fps, preferredTimescale: 600)).image
        CGImageDestinationAddImage(destination, image, properties)
    }
    #expect(CGImageDestinationFinalize(destination))
}

private func renderedFrames(_ rendered: RenderComposition) -> AVAssetImageGenerator {
    let generator = AVAssetImageGenerator(asset: rendered.composition)
    generator.videoComposition = rendered.videoComposition
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    return generator
}

@MainActor
private func exportWithCliche(_ doc: EditorDocument, to url: URL, quality: GIFQuality = .net) async -> Error? {
    await withCheckedContinuation { continuation in
        GIFExporter.export(doc, to: url, quality: quality, progress: { _ in },
                           completion: { continuation.resume(returning: $0) })
    }
}

/// Banc d'essai : une vidéo d'écran (fenêtre sombre, code qui s'écrit, curseur qui bouge) passée dans
/// le cadre par défaut de Cliché (dégradé rose, coins arrondis, ombre), exportée en GIF avec l'ancien
/// export ImageIO puis avec le nouveau. 2 s pour garder les tests rapides ; `CLICHE_GIF_BANC=12` pour
/// 12 s (et `CLICHE_GIF_DOSSIER=…` pour garder les deux GIF), de préférence en version optimisée.
@MainActor
@Test func gifBancDEssaiPoidsAvantApres() async throws {
    let environment = ProcessInfo.processInfo.environment
    let seconds = Double(environment["CLICHE_GIF_BANC"] ?? "") ?? 2
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let suite = "cliche-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let scene = ScreenScene(width: 1160, height: 680, duration: seconds, framed: false)
    let movie = folder.appendingPathComponent("ecran.mov")
    try await makeScreenMovie(scene, at: movie)
    let (video, first) = try await VideoSource.load(url: movie)
    let doc = EditorDocument(image: first, pixelScale: 1, video: video, defaults: defaults)
    doc.trimEnd = video.duration

    let before = folder.appendingPathComponent("avant.gif")
    var started = Date()
    try await exportWithImageIO(doc, to: before)
    let beforeTime = Date().timeIntervalSince(started)
    let after = folder.appendingPathComponent("apres.gif")
    started = Date()
    let failure = await exportWithCliche(doc, to: after)
    let afterTime = Date().timeIntervalSince(started)
    #expect(failure == nil, "export en échec : \(failure?.localizedDescription ?? "")")

    let beforeSize = try #require(try before.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    let afterSize = try #require(try after.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    let ratio = Double(beforeSize) / Double(afterSize)
    print("GIF \(seconds) s : ImageIO \(beforeSize / 1024) Ko en \(String(format: "%.1f", beforeTime)) s, "
          + "Cliché \(afterSize / 1024) Ko en \(String(format: "%.1f", afterTime)) s (÷\(String(format: "%.1f", ratio)))")
    if let keep = environment["CLICHE_GIF_DOSSIER"] {
        for file in [before, after] {
            let target = URL(fileURLWithPath: keep).appendingPathComponent(file.lastPathComponent)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: file, to: target)
        }
    }
    #expect(ratio >= 5, "gain insuffisant : ÷\(ratio)")

    // Relu image par image : la bonne durée, et chaque instant ressemble à l'image source.
    let decoded = try decodeGIF(try Data(contentsOf: after))
    let fps = GIFQuality.net.framesPerSecond
    let count = Int((video.duration * fps).rounded(.down))
    #expect(abs(decoded.delays.reduce(0, +) - Double(count) / fps) < 0.011, "durée : \(decoded.delays.reduce(0, +))")
    let rendered = try VideoRenderer.makeComposition(doc, maxSize: GIFExporter.maxSize)
    let generator = renderedFrames(rendered)
    for index in Array(stride(from: 0, to: count, by: max(1, count / 4))) + [count - 1] {
        let t = Double(index) / fps
        // Image affichée à l'instant t (les débuts d'image sont arrondis au centième).
        var shown = 0, elapsed = decoded.delays[0]
        while shown + 1 < decoded.frames.count, elapsed <= t + 0.006 {
            shown += 1
            elapsed += decoded.delays[shown]
        }
        let source = rgba(of: try await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image)
        let stats = errorStats(decoded.frames[shown], source, limit: 48)
        // Une traînée du curseur (flèche noire bordée de blanc) ferait quelques centaines de pixels très faux.
        #expect(stats.mean < 3 && stats.outliers < 0.0001, "image \(index) : écart moyen \(stats.mean), très faux \(stats.outliers)")
    }
}

/// Le profil « léger » donne un fichier nettement plus petit que le profil « net », pour la même durée.
@MainActor
@Test func gifLegerPlusPetitQueNetEtMemeDuree() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let suite = "cliche-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let scene = ScreenScene(width: 1160, height: 680, duration: 2, framed: false)
    let movie = folder.appendingPathComponent("ecran.mov")
    try await makeScreenMovie(scene, at: movie)
    let (video, first) = try await VideoSource.load(url: movie)
    let doc = EditorDocument(image: first, pixelScale: 1, video: video, defaults: defaults)
    doc.trimEnd = video.duration

    var sizes: [GIFQuality: Int] = [:], durations: [GIFQuality: Double] = [:]
    for quality in GIFQuality.allCases {
        let url = folder.appendingPathComponent("\(quality.rawValue).gif")
        let failure = await exportWithCliche(doc, to: url, quality: quality)
        #expect(failure == nil, "export \(quality) en échec : \(failure?.localizedDescription ?? "")")
        sizes[quality] = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        durations[quality] = try decodeGIF(try Data(contentsOf: url)).delays.reduce(0, +)
    }
    let net = try #require(sizes[.net]), light = try #require(sizes[.léger])
    print("GIF 2 s : net \(net / 1024) Ko, léger \(light / 1024) Ko (÷\(String(format: "%.2f", Double(net) / Double(light))))")
    #expect(Double(light) < 0.85 * Double(net), "léger \(light) octets, net \(net) octets")
    let netDuration = try #require(durations[.net]), lightDuration = try #require(durations[.léger])
    #expect(abs(netDuration - 2) < 0.011, "durée nette : \(netDuration)")
    #expect(abs(lightDuration - netDuration) < 0.011, "durées : net \(netDuration), léger \(lightDuration)")
}

/// Mesure sur un vrai enregistrement (rien sans `CLICHE_GIF_ENREGISTREMENT=<dossier>`, à donner sur une
/// COPIE : le montage peut y être réécrit). `CLICHE_GIF_ESSAIS="15:5,10:12"` : réglages à comparer
/// (images par seconde : perte), par défaut les deux profils.
@MainActor
@Test func gifMesureSurUnEnregistrement() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard let path = environment["CLICHE_GIF_ENREGISTREMENT"] else { return }
    let suite = "cliche-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let doc = try await EditorDocument.recording(in: URL(fileURLWithPath: path), defaults: defaults)
    let trials: [(Double, Double)] = environment["CLICHE_GIF_ESSAIS"].map { text in
        text.split(separator: ",").compactMap { item -> (Double, Double)? in
            let parts = item.split(separator: ":").compactMap { Double($0) }
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
    } ?? GIFQuality.allCases.map { ($0.framesPerSecond, $0.lossy) }
    let output = URL(fileURLWithPath: environment["CLICHE_GIF_DOSSIER"] ?? NSTemporaryDirectory())
    for (fps, lossy) in trials {
        var options = GIFEncoder.Options.standard
        options.lossy = lossy
        let url = output.appendingPathComponent("mesure-\(Int(fps))ips-perte\(Int(lossy)).gif")
        let started = Date()
        let failure: Error? = await withCheckedContinuation { continuation in
            GIFExporter.export(doc, to: url, framesPerSecond: fps, options: options, progress: { _ in },
                               completion: { continuation.resume(returning: $0) })
        }
        #expect(failure == nil)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let duration = (try? decodeGIF(try Data(contentsOf: url)).delays.reduce(0, +)) ?? 0
        print("Mesure \(Int(fps)) i/s, perte \(Int(lossy)) : \(size / 1024) Ko, "
              + "\(String(format: "%.2f", duration)) s, \(String(format: "%.1f", Date().timeIntervalSince(started))) s de calcul")
    }
}

/// Le format mémorisé : un identifiant, ou le rang qu'écrivaient les versions précédentes (qui garde son sens).
@Test func formatExporteMemoriseParIdentifiantEtAncienRang() throws {
    let suite = "cliche-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let video = ExportChoice.video, key = "export.videoFormat"
    #expect(ExportChoice.storedIndex(in: video, key: key, defaults: defaults) == nil)
    // Anciennes valeurs : 0 H.264, 1 HEVC, 2 GIF (celui d'avant, devenu « net »).
    defaults.set(2, forKey: key)
    #expect(ExportChoice.storedIndex(in: video, key: key, defaults: defaults).map { video[$0].gifQuality } == .net)
    defaults.set(1, forKey: key)
    #expect(ExportChoice.storedIndex(in: video, key: key, defaults: defaults).map { video[$0].codec } == .hevc)
    defaults.set(9, forKey: key)
    #expect(ExportChoice.storedIndex(in: video, key: key, defaults: defaults) == nil)
    defaults.set("gif-leger", forKey: key)
    #expect(ExportChoice.storedIndex(in: video, key: key, defaults: defaults).map { video[$0].gifQuality } == .léger)
    defaults.set("inconnu", forKey: key)
    #expect(ExportChoice.storedIndex(in: video, key: key, defaults: defaults) == nil)
    defaults.set(1, forKey: "export.format")
    #expect(ExportChoice.storedIndex(in: ExportChoice.image, key: "export.format", defaults: defaults)
        .map { ExportChoice.image[$0].id } == "jpeg")
    #expect(Set(video.map(\.id)).count == video.count)
}
