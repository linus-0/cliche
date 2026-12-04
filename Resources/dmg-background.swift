// Dessine le fond de la fenêtre de l'image disque : un dégradé, une flèche de l'app vers
// le dossier Applications et une ligne d'explication. Lancé par release.sh :
//
//   swift Resources/dmg-background.swift <dossier de sortie>
//
// Écrit fond.png (660 × 400 pixels). Une image deux fois plus fine serait plus nette sur un écran
// Retina, mais le Finder l'affiche de travers et à moitié de sa taille (vérifié sur macOS 27), dans un
// TIFF à deux définitions comme dans un PNG à 144 points par pouce. Les icônes sont posées par release.sh
// aux points (170 ; 190) et (490 ; 190), comptés depuis le coin haut gauche : garde les deux en accord.
import AppKit

// Image opaque (sans canal alpha) : le Finder affiche de travers un fond qui en a un.
let size = CGSize(width: 660, height: 400)
let appCenter = CGPoint(x: 170, y: 190)
let folderCenter = CGPoint(x: 490, y: 190)

func draw(scale: CGFloat) -> Data? {
    let pixels = (width: Int(size.width * scale), height: Int(size.height * scale))
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels.width, pixelsHigh: pixels.height,
                                        bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let cg = context.cgContext
    // Repère comme dans le Finder : origine en haut à gauche.
    cg.translateBy(x: 0, y: size.height)
    cg.scaleBy(x: 1, y: -1)

    // Fond : le dégradé rose de Cliché, adouci.
    let colors = [NSColor(srgbRed: 1.00, green: 0.62, blue: 0.55, alpha: 1).cgColor,
                  NSColor(srgbRed: 0.98, green: 0.45, blue: 0.56, alpha: 1).cgColor,
                  NSColor(srgbRed: 0.96, green: 0.60, blue: 0.70, alpha: 1).cgColor] as CFArray
    if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors,
                                 locations: [0, 0.55, 1]) {
        cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
    }
    // Deux halos clairs, sous les icônes, pour qu'elles se détachent du fond.
    for center in [appCenter, folderCenter] {
        let halo = [NSColor.white.withAlphaComponent(0.30).cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: halo, locations: [0, 1]) {
            cg.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: 130, options: [])
        }
    }

    // Flèche de l'app vers Applications.
    let start = CGPoint(x: appCenter.x + 96, y: appCenter.y)
    let end = CGPoint(x: folderCenter.x - 96, y: folderCenter.y)
    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
    cg.setLineWidth(7)
    cg.setLineCap(.round)
    cg.setLineJoin(.round)
    cg.setShadow(offset: CGSize(width: 0, height: 2), blur: 6, color: NSColor.black.withAlphaComponent(0.18).cgColor)
    cg.move(to: start)
    cg.addLine(to: end)
    cg.move(to: CGPoint(x: end.x - 22, y: end.y - 20))
    cg.addLine(to: end)
    cg.addLine(to: CGPoint(x: end.x - 22, y: end.y + 20))
    cg.strokePath()
    cg.setShadow(offset: .zero, blur: 0, color: nil)

    // Explication, sous les icônes et leurs noms.
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    let text = NSAttributedString(string: "Glisse Cliché sur le dossier Applications", attributes: [
        .font: NSFont.systemFont(ofSize: 15, weight: .medium),
        .foregroundColor: NSColor.white,
        .paragraphStyle: paragraph
    ])
    // Le texte se dessine dans un repère à l'endroit : on retourne localement.
    // Assez haut pour ne pas passer sous la barre de chemin du Finder, si elle est affichée.
    let textRect = CGRect(x: 0, y: 310, width: size.width, height: 24)
    cg.saveGState()
    cg.translateBy(x: 0, y: textRect.maxY)
    cg.scaleBy(x: 1, y: -1)
    text.draw(in: CGRect(x: 0, y: 0, width: textRect.width, height: textRect.height))
    cg.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage : swift dmg-background.swift <dossier de sortie>\n".utf8))
    exit(2)
}
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
do {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    guard let data = draw(scale: 1) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: folder.appendingPathComponent("fond.png"))
} catch {
    FileHandle.standardError.write(Data("fond de l'image disque : \(error.localizedDescription)\n".utf8))
    exit(1)
}
