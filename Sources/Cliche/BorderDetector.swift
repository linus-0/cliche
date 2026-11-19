import CoreGraphics

/// Marges à retirer de chaque côté, en pixels de l'image source.
struct CropInsets: Equatable, Codable {
    var top = 0
    var left = 0
    var bottom = 0
    var right = 0

    static let zero = CropInsets()

    var isZero: Bool { self == .zero }
}

/// Détecte les bandes unies sur les bords (bandes noires, marges blanches, bordures de couleur).
enum BorderDetector {
    /// Pour une vidéo : on ne garde que ce qui est une bordure sur toutes les images analysées,
    /// pour ne pas rogner une scène sombre par erreur.
    static func detect(_ images: [CGImage]) -> CropInsets {
        var result: CropInsets?
        for image in images {
            guard let insets = detect(image) else { continue }
            if let current = result {
                result = CropInsets(top: min(current.top, insets.top),
                                    left: min(current.left, insets.left),
                                    bottom: min(current.bottom, insets.bottom),
                                    right: min(current.right, insets.right))
            } else {
                result = insets
            }
        }
        return result ?? .zero
    }

    static func detect(_ image: CGImage) -> CropInsets? {
        let width = image.width
        let height = image.height
        guard width >= 8, height >= 8 else { return nil }
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        // En mémoire, la ligne 0 est le haut de l'image.
        func color(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let i = y * bytesPerRow + x * 4
            return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
        }
        func close(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Bool {
            max(abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2)) <= 26
        }
        /// Une ligne est « unie » si au moins 97 % de ses pixels ont la couleur de référence.
        func uniform(_ count: Int, _ ref: (Int, Int, Int), _ pixel: (Int) -> (Int, Int, Int)) -> Bool {
            let step = max(1, count / 600)
            var total = 0
            var matching = 0
            var i = 0
            while i < count {
                total += 1
                if close(pixel(i), ref) { matching += 1 }
                i += step
            }
            return Double(matching) >= Double(total) * 0.97
        }

        let maxV = height * 45 / 100
        let maxH = width * 45 / 100

        let topRef = color(width / 2, 0)
        var top = 0
        while top < maxV, uniform(width, topRef, { color($0, top) }) { top += 1 }

        let bottomRef = color(width / 2, height - 1)
        var bottom = 0
        while bottom < maxV, uniform(width, bottomRef, { color($0, height - 1 - bottom) }) { bottom += 1 }

        let leftRef = color(0, height / 2)
        var left = 0
        while left < maxH, uniform(height, leftRef, { color(left, $0) }) { left += 1 }

        let rightRef = color(width - 1, height / 2)
        var right = 0
        while right < maxH, uniform(height, rightRef, { color(width - 1 - right, $0) }) { right += 1 }

        // Une « bordure » qui couvre presque toute l'image n'en est pas une (écran noir, fondu, fond uni) :
        // on ignore cette image plutôt que de la rogner.
        if top >= maxV || bottom >= maxV || left >= maxH || right >= maxH { return nil }
        return CropInsets(top: top, left: left, bottom: bottom, right: right)
    }
}
