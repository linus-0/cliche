import AppKit
import Testing
@testable import Cliche

// Contour de la capture : coins continus et captures de fenêtre (coins transparents, liseré sombre).

/// Une « capture de fenêtre » : coins transparents arrondis au rayon `radius`, contenu blanc, liseré sombre
/// de `rim` pixels le long du bord, comme ce que produit `screencapture -w -o`.
private func makeWindowCapture(width: Int, height: Int, radius: CGFloat, rim: CGFloat = 1) -> CGImage? {
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let box = CGRect(x: 0, y: 0, width: width, height: height)
    ctx.clear(box)
    ctx.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fillPath()
    ctx.addPath(CGPath(roundedRect: box.insetBy(dx: rim / 2, dy: rim / 2), cornerWidth: radius - rim / 2,
                       cornerHeight: radius - rim / 2, transform: nil))
    ctx.setStrokeColor(CGColor(gray: 0.2, alpha: 1))
    ctx.setLineWidth(rim)
    ctx.strokePath()
    return ctx.makeImage()
}

@Test func coinsContinusDansLeRectangle() {
    let rect = CGRect(x: 10, y: 20, width: 300, height: 200)
    let path = continuousRoundedRectPath(rect, radius: 30)
    // Le contour touche les quatre bords, sans en sortir.
    let bounds = path.boundingBoxOfPath
    #expect(abs(bounds.minX - rect.minX) < 0.01 && abs(bounds.maxX - rect.maxX) < 0.01)
    #expect(abs(bounds.minY - rect.minY) < 0.01 && abs(bounds.maxY - rect.maxY) < 0.01)
    // Le milieu des bords est dedans, les sommets dehors.
    #expect(path.contains(CGPoint(x: rect.midX, y: rect.minY + 0.5)))
    #expect(path.contains(CGPoint(x: rect.minX + 0.5, y: rect.midY)))
    for corner in [CGPoint(x: rect.minX + 1, y: rect.minY + 1), CGPoint(x: rect.maxX - 1, y: rect.minY + 1),
                   CGPoint(x: rect.maxX - 1, y: rect.maxY - 1), CGPoint(x: rect.minX + 1, y: rect.maxY - 1)] {
        #expect(!path.contains(corner), "sommet \(corner) dans le contour")
    }
    // À 45°, le coin est aussi profond qu'un arc de cercle de même rayon (0,293 × r) : 8,7 pour r = 30.
    #expect(!path.contains(CGPoint(x: rect.maxX - 8, y: rect.minY + 8)))
    #expect(path.contains(CGPoint(x: rect.maxX - 9.5, y: rect.minY + 9.5)))
    // Il commence à s'arrondir plus loin du sommet qu'un arc de cercle : à 30 du sommet, là où l'arc de
    // cercle rejoint le bord, il est déjà un peu rentré.
    #expect(!path.contains(CGPoint(x: rect.maxX - 30, y: rect.minY + 0.2)))

    // Rayon trop grand : borné, sans coins qui se chevauchent ; rayon nul : un rectangle.
    let huge = continuousRoundedRectPath(rect, radius: 10_000).boundingBoxOfPath
    #expect(abs(huge.width - rect.width) < 0.01 && abs(huge.height - rect.height) < 0.01)
    #expect(continuousRoundedRectPath(rect, radius: 0).contains(CGPoint(x: rect.minX + 0.2, y: rect.minY + 0.2)))
}

@Test func arrondiDUneFenetreMesure() throws {
    let window = try #require(makeWindowCapture(width: 400, height: 300, radius: 40))
    let measure = try #require(WindowCorners.measure(window))
    #expect(abs(measure.radius - 40) < 5, "rayon mesuré : \(measure.radius)")
    // Une image opaque ou entièrement transparente n'est pas une fenêtre.
    #expect(WindowCorners.measure(makeImage(width: 200, height: 100)) == nil)
    let empty = try #require(CGContext(data: nil, width: 50, height: 50, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
    #expect(WindowCorners.measure(empty) == nil)
}

@MainActor
@Test func lisereDeLaFenetreLaisseHorsDuCadre() throws {
    let window = try #require(makeWindowCapture(width: 400, height: 300, radius: 40))
    let defaults = UserDefaults(suiteName: "cliche-tests-coins-\(UUID().uuidString)")!
    let doc = EditorDocument(image: window, pixelScale: 1, defaults: defaults)
    // Cadre bien moins arrondi que la fenêtre : sans précaution, le liseré resterait visible dans les coins.
    doc.cornerRadius = 6
    let rect = CGRect(x: 0, y: 0, width: 400, height: 300)
    let path = Renderer.framePath(doc, in: rect)
    // Le liseré, à 45° dans le coin (entre 11,7 et 12,4 du bord), et sur un bord droit : hors du contour.
    #expect(!path.contains(CGPoint(x: 12.5, y: 12.5)))
    #expect(!path.contains(CGPoint(x: 387.5, y: 12.5)))
    #expect(!path.contains(CGPoint(x: 200, y: 0.5)))
    // Le contenu de la fenêtre, lui, est dedans.
    #expect(path.contains(CGPoint(x: 200, y: 4)))
    #expect(path.contains(CGPoint(x: 18, y: 18)))

    // Une capture ordinaire garde exactement le rayon choisi.
    let plain = EditorDocument(image: makeImage(width: 400, height: 300), pixelScale: 1, defaults: defaults)
    plain.cornerRadius = 6
    let plainPath = Renderer.framePath(plain, in: rect)
    #expect(plainPath.contains(CGPoint(x: 200, y: 0.5)))
    #expect(plainPath.contains(CGPoint(x: 4, y: 4)))
}
