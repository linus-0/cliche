import AppKit
@testable import Cliche

/// Image unie, avec éventuellement des zones d'une autre couleur.
/// Les rectangles sont en pixels, origine en haut à gauche.
func makeImage(width: Int, height: Int,
               fill: CGColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
               patches: [(CGRect, CGColor)] = []) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1)
    ctx.setFillColor(fill)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for (rect, color) in patches {
        ctx.clear(rect)
        ctx.setFillColor(color)
        ctx.fill(rect)
    }
    return ctx.makeImage()!
}

/// Composantes RGBA (0…255) du pixel (x, y), origine en haut à gauche.
func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 4)
    let ctx = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    return bytes
}

let black = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
let clear = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
