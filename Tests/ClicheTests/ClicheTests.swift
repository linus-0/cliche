import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Cliche

// MARK: - Détection des bordures

@Test func bandesNoiresEnHautEtEnBas() {
    let image = makeImage(width: 200, height: 100, patches: [
        (CGRect(x: 0, y: 0, width: 200, height: 10), black),
        (CGRect(x: 0, y: 88, width: 200, height: 12), black)
    ])
    #expect(BorderDetector.detect(image) == CropInsets(top: 10, left: 0, bottom: 12, right: 0))
}

@Test func imageUnieNonRognee() {
    let image = makeImage(width: 200, height: 100, fill: black)
    #expect(BorderDetector.detect(image) == nil)
    #expect(BorderDetector.detect([image]) == .zero)
}

@Test func videoNeGardeQueLesBorduresCommunes() {
    // Un peu de contenu au milieu : une image presque unie est ignorée par le détecteur.
    let contenu = (CGRect(x: 50, y: 30, width: 100, height: 50), red)
    let large = makeImage(width: 200, height: 100, patches: [(CGRect(x: 0, y: 0, width: 200, height: 20), black), contenu])
    let fine = makeImage(width: 200, height: 100, patches: [(CGRect(x: 0, y: 0, width: 200, height: 8), black), contenu])
    #expect(BorderDetector.detect([large, fine]).top == 8)
}

// MARK: - Mise en page et recadrage

private func document(width: Int = 400, height: Int = 300) -> EditorDocument {
    let doc = EditorDocument(image: makeImage(width: width, height: height), pixelScale: 2)
    doc.padding = 10
    doc.aspect = .auto
    return doc
}

@Test func miseEnPageAutomatique() {
    let layout = document(width: 400, height: 200).layout()
    #expect(layout.size == CGSize(width: 440, height: 240))
    #expect(layout.imageRect == CGRect(x: 20, y: 20, width: 400, height: 200))
}

@Test func miseEnPageCarree() {
    let doc = document(width: 400, height: 200)
    doc.aspect = .square
    let layout = doc.layout()
    #expect(layout.size == CGSize(width: 440, height: 440))
    #expect(layout.imageRect == CGRect(x: 20, y: 120, width: 400, height: 200))
}

@Test func recadrageBorneEtAnnotationsCollees() {
    let doc = document()
    var shape = doc.newAnnotation(kind: .rectangle)
    shape.rect = CGRect(x: 100, y: 100, width: 50, height: 50)
    doc.add(shape)

    doc.setCrop(CropInsets(top: 20, left: 40, bottom: 0, right: 0))
    #expect(doc.annotations[0].rect.origin == CGPoint(x: 60, y: 80))
    #expect(doc.imageSize == CGSize(width: 360, height: 280))

    doc.setCrop(CropInsets(top: 0, left: 5000, bottom: 0, right: 0))
    #expect(doc.imageSize.width == 16) // il reste toujours au moins 16 px
}

@Test func annulerApresUnRecadrageNeDecalePasLesAnnotations() {
    let doc = document()
    doc.pushUndo()
    var shape = doc.newAnnotation(kind: .rectangle)
    shape.rect = CGRect(x: 100, y: 100, width: 50, height: 50)
    doc.add(shape)
    doc.pushUndo()
    doc.update(shape.id) { $0.translate(dx: 10, dy: 0) }

    doc.setCrop(CropInsets(top: 20, left: 40, bottom: 0, right: 0))
    #expect(doc.annotations[0].rect.origin == CGPoint(x: 70, y: 80))

    // Première annulation : le recadrage. La forme retrouve sa place dans l'image entière.
    doc.undo()
    #expect(doc.cropInsets == .zero)
    #expect(doc.imageSize == CGSize(width: 400, height: 300))
    #expect(doc.annotations[0].rect.origin == CGPoint(x: 110, y: 100))

    // Deuxième annulation : le déplacement.
    doc.undo()
    #expect(doc.annotations[0].rect.origin == CGPoint(x: 100, y: 100))

    // Tout rétablir : la forme est de nouveau collée au contenu, dans le repère recadré.
    doc.redo()
    doc.redo()
    #expect(doc.cropInsets.left == 40)
    #expect(doc.annotations[0].rect.origin == CGPoint(x: 70, y: 80))

    doc.undo()
    doc.undo()
    doc.undo()
    #expect(doc.annotations.isEmpty)
    #expect(doc.cropInsets == .zero)
    #expect(!doc.canUndo)
}

@Test func annulerCouvreLeCadre() {
    let doc = document()
    doc.background = .gradient(2)
    doc.updateStyle("marge") { $0.padding = 40 }
    doc.updateStyle("fond") { $0.background = .solid(RGBA(hex: 0x112233)) }
    #expect(doc.padding == 40)

    doc.undo()
    #expect(doc.background == .gradient(2))
    #expect(doc.padding == 40)
    doc.undo()
    #expect(doc.padding == 10)
    #expect(!doc.canUndo)
    doc.redo()
    doc.redo()
    #expect(doc.padding == 40)
    #expect(doc.background == .solid(RGBA(hex: 0x112233)))

    // Un changement qui ne change rien ne crée pas d'annulation.
    doc.undo()
    doc.undo()
    doc.updateStyle("marge") { $0.padding = 10 }
    #expect(!doc.canUndo)
}

@Test func unCurseurGlisseNeFaitQuUneAnnulation() {
    let doc = document()
    // Trois valeurs du même réglage, coup sur coup : un seul geste.
    for value in [20.0, 30.0, 40.0] {
        doc.updateStyle("marge") { $0.padding = value }
    }
    #expect(doc.padding == 40)
    doc.undo()
    #expect(doc.padding == 10)
    #expect(!doc.canUndo)

    // Un autre réglage entre les deux : deux gestes distincts.
    doc.shadow = 0.3
    doc.updateStyle("marge") { $0.padding = 20 }
    doc.updateStyle("ombre") { $0.shadow = 0.9 }
    doc.updateStyle("marge") { $0.padding = 30 }
    doc.undo()
    #expect(doc.padding == 20 && doc.shadow == 0.9)
    doc.undo()
    doc.undo()
    #expect(doc.padding == 10)
}

@Test func annulationCommuneAuMontageEtAuCadre() {
    let state = RecordingEditorState(duration: 10, track: .empty)
    let doc = EditorDocument(image: makeImage(width: 400, height: 300), pixelScale: 2, recording: state)
    doc.padding = 10

    #expect(state.splitClip(atOutput: 4))
    doc.updateStyle("marge") { $0.padding = 50 }
    #expect(state.canUndo && doc.canUndo)

    // Annuler depuis la ligne de temps défait d'abord le dernier changement, ici la marge.
    state.undo()
    #expect(doc.padding == 10)
    #expect(state.edit.clips.count == 2)
    state.undo()
    #expect(state.edit.clips.count == 1)
    #expect(!state.canUndo && state.canRedo)

    doc.redo()
    doc.redo()
    #expect(state.edit.clips.count == 2)
    #expect(doc.padding == 50)
}

@Test func dureesEcritesAvecUneVirgule() {
    #expect(formatTime(0) == "0:00,0")
    #expect(formatTime(3.46) == "0:03,5")
    #expect(formatTime(59.96) == "1:00,0")
    #expect(formatTime(125.2) == "2:05,2")
    #expect(formatTime(-4) == "0:00,0")
    #expect(formatTime(.nan) == "0:00,0")
}

// MARK: - Modèle

@Test func fondEnregistreEtRelu() {
    let backgrounds: [Background] = [.transparent, .gradient(3), .solid(RGBA(hex: 0x1C1C1E)), .image]
    for background in backgrounds {
        #expect(Background(storage: background.storageString) == background)
    }
    #expect(Background(storage: "n'importe quoi") == .gradient(0))
    #expect(Background(storage: "gradient:999") == .gradient(0))
}

@Test func echelleNormalisee() {
    #expect(ImageLoader.normalized(1.97) == 2)
    #expect(ImageLoader.normalized(0.2) == 1)
    #expect(ImageLoader.normalized(9) == 4)
}

@Test func photoTourneeSelonExif() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("cliche-test-\(UUID().uuidString).jpg")
    defer { try? FileManager.default.removeItem(at: url) }
    let image = makeImage(width: 40, height: 20)
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    // Orientation 6 : l'appareil était tourné d'un quart de tour.
    CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))

    let loaded = try #require(ImageLoader.load(url: url))
    #expect(loaded.image.width == 20)
    #expect(loaded.image.height == 40)
}

// MARK: - Capture de la page web

@Test func rectangleDeLaPageDansLaFenetre() {
    let window = CGRect(x: 100, y: 50, width: 1000, height: 800)
    let viewport = CGRect(x: 100, y: 137, width: 1000, height: 713)
    // Écran Retina : 2 pixels par point.
    #expect(WebPageCapture.cropRect(viewport: viewport, window: window, imageSize: CGSize(width: 2000, height: 1600))
        == CGRect(x: 0, y: 174, width: 2000, height: 1426))
    // Écran standard.
    #expect(WebPageCapture.cropRect(viewport: viewport, window: window, imageSize: CGSize(width: 1000, height: 800))
        == CGRect(x: 0, y: 87, width: 1000, height: 713))
}

@Test func rectangleDeLaPageBorneALaFenetre() {
    let window = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let debordant = CGRect(x: -50, y: 100, width: 1200, height: 900)
    #expect(WebPageCapture.cropRect(viewport: debordant, window: window, imageSize: CGSize(width: 1000, height: 800))
        == CGRect(x: 0, y: 100, width: 1000, height: 700))
    let ailleurs = CGRect(x: 5000, y: 5000, width: 100, height: 100)
    #expect(WebPageCapture.cropRect(viewport: ailleurs, window: window, imageSize: CGSize(width: 1000, height: 800)) == nil)
}

@Test func coinsTransparentsCombles() {
    // Page rouge dont les deux coins du bas sont transparents, comme sous une fenêtre arrondie.
    let image = makeImage(width: 100, height: 80, fill: red, patches: [
        (CGRect(x: 0, y: 74, width: 6, height: 6), clear),
        (CGRect(x: 94, y: 74, width: 6, height: 6), clear)
    ])
    #expect(pixel(image, 0, 79) == [0, 0, 0, 0])

    let filled = WebPageCapture.fillTransparentCorners(image, reach: 20)
    for (x, y) in [(0, 79), (5, 74), (99, 79), (94, 74), (50, 40)] {
        #expect(pixel(filled, x, y) == [255, 0, 0, 255])
    }
}

@Test func imageSansCoinTransparentInchangee() {
    let opaque = makeImage(width: 100, height: 80, fill: red)
    #expect(WebPageCapture.fillTransparentCorners(opaque, reach: 20) === opaque)

    // Une vraie zone transparente, plus large qu'un coin arrondi, est laissée telle quelle.
    let trouee = makeImage(width: 100, height: 80, fill: red, patches: [(CGRect(x: 0, y: 40, width: 60, height: 40), clear)])
    let result = WebPageCapture.fillTransparentCorners(trouee, reach: 20)
    #expect(pixel(result, 0, 79) == [0, 0, 0, 0])
}

// MARK: - Fichiers temporaires

@Test func seulsLesVieuxFichiersSontSupprimes() throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appendingPathComponent("cliche-test-\(UUID().uuidString)", isDirectory: true)
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: folder) }
    let ancien = folder.appendingPathComponent("ancien.mp4")
    let recent = folder.appendingPathComponent("recent.mp4")
    try Data("a".utf8).write(to: ancien)
    try Data("b".utf8).write(to: recent)
    try manager.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -2 * 24 * 3600)], ofItemAtPath: ancien.path)

    TemporaryFiles.removeFiles(in: folder, olderThan: 24 * 3600)
    #expect(!manager.fileExists(atPath: ancien.path))
    #expect(manager.fileExists(atPath: recent.path))
}

// MARK: - Rendu

@Test func compositionFondCaptureEtFocus() throws {
    let doc = document(width: 200, height: 100)
    doc.background = .solid(RGBA(hex: 0xFF0000))
    doc.cornerRadius = 0
    doc.shadow = 0
    var focus = doc.newAnnotation(kind: .focus)
    focus.rect = CGRect(x: 100, y: 0, width: 100, height: 100)
    doc.add(focus)

    // Marge de 10 pt en 2× : la capture commence à 20 px du bord.
    let image = try #require(doc.renderComposite(opaque: false))
    #expect(image.width == 240 && image.height == 140)
    #expect(pixel(image, 5, 5) == [255, 0, 0, 255])        // fond
    #expect(pixel(image, 190, 70) == [255, 255, 255, 255]) // capture, dans la zone de focus
    let assombri = pixel(image, 50, 70)                    // capture, hors focus : assombrie
    #expect(assombri[0] > 100 && assombri[0] < 130)
}
