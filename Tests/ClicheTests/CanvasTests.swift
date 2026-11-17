import AppKit
import Testing
@testable import Cliche

/// Rend la zone de dessin hors écran, comme le ferait une fenêtre.
@MainActor
private func snapshot(_ view: NSView) -> CGImage? {
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep.cgImage
}

@Test @MainActor func editeurAfficheLaCapture() throws {
    let doc = EditorDocument(image: makeImage(width: 400, height: 300, fill: red), pixelScale: 2)
    doc.background = .transparent
    let view = CanvasView(doc: doc)
    view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)

    let first = try #require(snapshot(view))
    let centre = pixel(first, first.width / 2, first.height / 2)
    #expect(centre[0] > 200 && centre[1] < 60 && centre[2] < 60, "capture absente : \(centre)")

    // Deuxième dessin : il passe par le cache.
    let second = try #require(snapshot(view))
    let again = pixel(second, second.width / 2, second.height / 2)
    #expect(again[0] > 200 && again[1] < 60 && again[2] < 60, "capture absente depuis le cache : \(again)")
}

/// Une capture est chargée depuis un fichier temporaire supprimé aussitôt :
/// l'image doit être entièrement en mémoire à ce moment-là.
@Test func imageLisibleApresSuppressionDuFichier() throws {
    let source = makeImage(width: 2560, height: 1440, fill: red,
                           patches: [(CGRect(x: 100, y: 100, width: 900, height: 700), black)])
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("cliche-test-\(UUID().uuidString).png")
    let data = try #require(ImageExport.data(for: source, type: .png, pixelScale: 1))
    try data.write(to: url)

    let loaded = try #require(ImageLoader.load(url: url))
    try FileManager.default.removeItem(at: url)

    #expect(pixel(loaded.image, 2000, 1000) == [255, 0, 0, 255])
    #expect(pixel(loaded.image, 500, 500) == [0, 0, 0, 255])
}

/// Mesures relevées sur une vraie fenêtre Chrome (écran externe placé au-dessus de l'écran principal).
@Test func pageDeChromeSansAccessibiliteWeb() {
    let window = CGRect(x: -512, y: -1410, width: 2560, height: 1410)
    let areas = [
        CGRect(x: 1912, y: -1355, width: 2, height: 16),      // séparateur de la barre d'outils
        CGRect(x: -512, y: -1289, width: 2560, height: 1289), // vue qui héberge la page
        CGRect(x: -512, y: -1290, width: 2560, height: 1),    // trait sous la barre de favoris
        CGRect(x: -512, y: -1290, width: 2560, height: 1290), // conteneur de la page et du trait
        CGRect(x: -398, y: -1410, width: 2370, height: 41),   // fond de la barre d'onglets
        CGRect(x: 2006, y: -1410, width: 42, height: 41)
    ]
    #expect(WebPageCapture.hostArea(among: areas, in: window) == CGRect(x: -512, y: -1289, width: 2560, height: 1289))
}

@Test func devToolsAncresEcartes() {
    let window = CGRect(x: 0, y: 0, width: 1600, height: 1000)
    let areas = [
        CGRect(x: 0, y: 120, width: 1600, height: 880), // page + DevTools
        CGRect(x: 0, y: 120, width: 1000, height: 880), // page
        CGRect(x: 1000, y: 120, width: 600, height: 880) // DevTools
    ]
    #expect(WebPageCapture.hostArea(among: areas, in: window) == CGRect(x: 0, y: 120, width: 1000, height: 880))
}

@Test func aucuneZoneAssezGrande() {
    let window = CGRect(x: 0, y: 0, width: 1600, height: 1000)
    #expect(WebPageCapture.hostArea(among: [CGRect(x: 100, y: 0, width: 1400, height: 41)], in: window) == nil)
    #expect(WebPageCapture.hostArea(among: [], in: window) == nil)
}
