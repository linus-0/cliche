import AppKit
import Testing
@testable import Cliche

// Recadrage à la souris, zoom dans l'image, zoom et défilement de la ligne de temps.

// MARK: - Recadrage à la souris

@Test func poigneesDuRecadrage() {
    let image = CGSize(width: 400, height: 300)
    let start = CGRect(x: 100, y: 50, width: 200, height: 100)

    // Un bord ne déplace que lui-même.
    #expect(CropMath.resized(start, handle: .right, by: CGSize(width: 40, height: 99), in: image)
        == CGRect(x: 100, y: 50, width: 240, height: 100))
    #expect(CropMath.resized(start, handle: .top, by: CGSize(width: 99, height: -20), in: image)
        == CGRect(x: 100, y: 30, width: 200, height: 120))
    // Un coin déplace ses deux bords.
    #expect(CropMath.resized(start, handle: .bottomLeft, by: CGSize(width: -30, height: 25), in: image)
        == CGRect(x: 70, y: 50, width: 230, height: 125))

    // On ne sort pas de l'image, et il reste toujours au moins 16 px.
    #expect(CropMath.resized(start, handle: .topLeft, by: CGSize(width: -999, height: -999), in: image)
        == CGRect(x: 0, y: 0, width: 300, height: 150))
    #expect(CropMath.resized(start, handle: .right, by: CGSize(width: -999, height: 0), in: image).width == 16)
    #expect(CropMath.resized(start, handle: .bottom, by: CGSize(width: 0, height: 999), in: image).maxY == 300)
}

@Test func recadrageEnGardantLesProportions() {
    let image = CGSize(width: 400, height: 300)
    let start = CGRect(x: 100, y: 50, width: 200, height: 100) // proportions 2:1
    let wider = CropMath.resized(start, handle: .bottomRight, by: CGSize(width: 60, height: 0), in: image, keepingAspect: true)
    #expect(wider == CGRect(x: 100, y: 50, width: 260, height: 130))
    // Le coin opposé ne bouge pas.
    let fromTopLeft = CropMath.resized(start, handle: .topLeft, by: CGSize(width: -40, height: 0), in: image, keepingAspect: true)
    #expect(fromTopLeft.maxX == 300 && fromTopLeft.maxY == 150)
    #expect(abs(fromTopLeft.width / fromTopLeft.height - 2) < 0.0001)
    // Pas assez de place en hauteur : la largeur suit.
    let limited = CropMath.resized(start, handle: .bottomRight, by: CGSize(width: 999, height: 0), in: image, keepingAspect: true)
    #expect(limited.maxX <= 400 && limited.maxY <= 300)
    #expect(abs(limited.width / limited.height - 2) < 0.0001)
}

@Test func deplacementEtTraceDuRecadrage() {
    let image = CGSize(width: 400, height: 300)
    let start = CGRect(x: 100, y: 50, width: 200, height: 100)
    #expect(CropMath.moved(start, by: CGSize(width: 30, height: -10), in: image) == CGRect(x: 130, y: 40, width: 200, height: 100))
    #expect(CropMath.moved(start, by: CGSize(width: 999, height: 999), in: image) == CGRect(x: 200, y: 200, width: 200, height: 100))
    #expect(CropMath.moved(start, by: CGSize(width: -999, height: -999), in: image).origin == .zero)

    // Tracé dans n'importe quel sens, borné à l'image.
    #expect(CropMath.traced(from: CGPoint(x: 300, y: 200), to: CGPoint(x: 100, y: 80), in: image)
        == CGRect(x: 100, y: 80, width: 200, height: 120))
    #expect(CropMath.traced(from: CGPoint(x: -50, y: -50), to: CGPoint(x: 999, y: 100), in: image)
        == CGRect(x: 0, y: 0, width: 400, height: 100))
    // Un tracé minuscule garde la taille minimale.
    let tiny = CropMath.traced(from: CGPoint(x: 395, y: 295), to: CGPoint(x: 398, y: 297), in: image)
    #expect(tiny.width == 16 && tiny.height == 16 && tiny.maxX <= 400 && tiny.maxY <= 300)

    #expect(CropMath.insets(for: start, in: image) == CropInsets(top: 50, left: 100, bottom: 150, right: 100))
}

@Test func recadrageALaSourisAppliqueEtAnnule() {
    let doc = EditorDocument(image: makeImage(width: 400, height: 300), pixelScale: 2)
    #expect(!doc.isCropping)
    doc.beginCropping()
    #expect(doc.cropDraft == CGRect(x: 0, y: 0, width: 400, height: 300))

    // Garder le tiers gauche : impossible avec les anciens curseurs, limités à la moitié de l'image.
    doc.cropDraft = CGRect(x: 0, y: 0, width: 133, height: 300)
    doc.applyCropDraft()
    #expect(!doc.isCropping)
    #expect(doc.imageSize == CGSize(width: 133, height: 300))
    doc.undo()
    #expect(doc.imageSize == CGSize(width: 400, height: 300))

    doc.beginCropping()
    doc.cropDraft = CGRect(x: 10, y: 10, width: 50, height: 50)
    doc.cancelCropping()
    #expect(doc.cropInsets == .zero)
}

// MARK: - Zoom dans l'image

@MainActor
private func snapshot(_ view: NSView) -> CGImage? {
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep.cgImage
}

private func isRed(_ p: [UInt8]) -> Bool {
    p[0] > 200 && p[1] < 60 && p[2] < 60
}

@Test @MainActor func zoomDansLImage() throws {
    // Capture rouge de 200 × 150 points, sans marge, au milieu d'une vue de 800 × 600.
    let doc = EditorDocument(image: makeImage(width: 400, height: 300, fill: red), pixelScale: 2)
    doc.padding = 0
    doc.aspect = .auto
    doc.background = .transparent
    let view = CanvasView(doc: doc)
    view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)

    // Point situé à 10 points à gauche de l'image ajustée (qui va de x = 300 à x = 500).
    func probe(_ image: CGImage) -> [UInt8] {
        pixel(image, image.width * 290 / 800, image.height / 2)
    }
    let fitted = try #require(snapshot(view))
    #expect(isRed(pixel(fitted, fitted.width / 2, fitted.height / 2)))
    #expect(!isRed(probe(fitted)))

    // Agrandie d'une fois et demie, elle va de x = 250 à x = 550 : le point est maintenant dans l'image.
    view.clicheZoomIn(nil)
    let zoomed = try #require(snapshot(view))
    #expect(isRed(pixel(zoomed, zoomed.width / 2, zoomed.height / 2)))
    #expect(isRed(probe(zoomed)))
    // Deuxième dessin : il passe par le cache de la partie visible.
    let again = try #require(snapshot(view))
    #expect(isRed(probe(again)))

    // Très agrandie, l'image dépasse de la vue : toute la vue est rouge, jusque dans les coins.
    for _ in 0..<6 { view.clicheZoomIn(nil) }
    let huge = try #require(snapshot(view))
    #expect(isRed(pixel(huge, 4, 4)))
    #expect(isRed(pixel(huge, huge.width - 5, huge.height / 3)))

    view.clicheZoomToFit(nil)
    let back = try #require(snapshot(view))
    #expect(!isRed(probe(back)))
    #expect(isRed(pixel(back, back.width / 2, back.height / 2)))
}

// MARK: - Force du flou

@Test func forceDuFlouParAnnotation() throws {
    // Moitié gauche noire, moitié droite blanche : le flou étale la frontière plus ou moins loin.
    let image = makeImage(width: 400, height: 200, patches: [(CGRect(x: 0, y: 0, width: 200, height: 200), black)])
    let doc = EditorDocument(image: image, pixelScale: 1)
    doc.padding = 0
    doc.aspect = .auto
    doc.cornerRadius = 0
    doc.shadow = 0
    doc.background = .transparent

    var light = doc.newAnnotation(kind: .blur)
    light.size = 0
    light.rect = CGRect(x: 100, y: 0, width: 200, height: 100)
    var strong = doc.newAnnotation(kind: .blur)
    strong.size = 3
    strong.rect = CGRect(x: 100, y: 100, width: 200, height: 100)
    doc.add(light)
    doc.add(strong)

    let result = try #require(doc.renderComposite(opaque: true))
    // À 10 px de la frontière, côté blanc : le flou fort l'assombrit nettement plus que le flou léger.
    let lightly = Int(pixel(result, 210, 50)[0])
    let strongly = Int(pixel(result, 210, 150)[0])
    #expect(lightly > 200, "flou léger trop étalé : \(lightly)")
    #expect(strongly < lightly - 20, "le flou fort (\(strongly)) devrait être plus étalé que le léger (\(lightly))")
    // Hors des zones, rien ne change.
    #expect(pixel(result, 50, 50) == [0, 0, 0, 255])
    #expect(pixel(result, 350, 150) == [255, 255, 255, 255])

    // Changer la force de l'annotation sélectionnée passe par la barre du haut, et s'annule.
    doc.selectedID = light.id
    #expect(doc.sizeLevel == 0)
    doc.setSize(2)
    #expect(doc.annotations[0].size == 2)
    doc.undo()
    #expect(doc.annotations[0].size == 0)
    // La couleur ne concerne pas un flou : rien à annuler.
    doc.setColor(RGBA(hex: 0x123456))
    #expect(!doc.canUndo)
}

// MARK: - Ligne de temps agrandie

@Test func echelleDeLaLigneDeTemps() {
    // 100 s sur 500 points : 5 points par seconde quand tout est visible.
    let fitted = TimelineScale(width: 500, duration: 100)
    #expect(fitted.pointsPerSecond == 5)
    #expect(fitted.x(20) == 100)
    #expect(fitted.time(atX: 250) == 50)

    // Agrandie 4 fois, à partir du milieu : on voit de 50 à 75 s.
    let zoomed = TimelineScale(width: 500, duration: 100, zoom: 4, scroll: 0.5)
    #expect(zoomed.pointsPerSecond == 20)
    #expect(zoomed.visibleStart == 50)
    #expect(zoomed.x(50) == 0)
    #expect(zoomed.x(75) == 500)
    #expect(zoomed.x(40) == -200)
    #expect(zoomed.time(atX: 100) == 55)
    for time in [0.0, 12.5, 50, 99] {
        #expect(abs(zoomed.time(atX: zoomed.x(time)) - time) < 1e-9)
    }
}

@Test func zoomEtDefilementDeLaLigneDeTemps() {
    let state = RecordingEditorState(duration: 100, track: .empty)
    #expect(state.timelineZoom == 1 && state.timelineScroll == 0)

    // Zoom ×4 autour du milieu : l'instant du milieu (50 s) reste au milieu.
    state.setTimelineZoom(4, anchor: 0.5)
    #expect(state.timelineZoom == 4)
    #expect(abs(state.timelineScroll - 0.375) < 1e-9)
    #expect(abs(state.timelineVisibleFraction - 0.25) < 1e-9)

    // Le défilement reste dans les bornes.
    state.setTimelineScroll(2)
    #expect(abs(state.timelineScroll - 0.75) < 1e-9)
    state.setTimelineScroll(-1)
    #expect(state.timelineScroll == 0)

    // Zoom autour du bord gauche : le début visible ne bouge pas.
    state.setTimelineScroll(0.2)
    state.setTimelineZoom(8, anchor: 0)
    #expect(abs(state.timelineScroll - 0.2) < 1e-9)

    // La tête de lecture reste visible quand on la déplace.
    state.seek(toOutput: 90)
    #expect(state.timelineScroll <= 0.9 && state.timelineScroll + state.timelineVisibleFraction >= 0.9)
    state.seek(toOutput: 5)
    #expect(state.timelineScroll <= 0.05)

    // Bornes du zoom, et retour à la vue d'ensemble.
    state.setTimelineZoom(10_000)
    #expect(state.timelineZoom == RecordingEditorState.maximumTimelineZoom)
    state.setTimelineZoom(0.1)
    #expect(state.timelineZoom == 1 && state.timelineScroll == 0)
}

@Test func vignettesDeLaLigneDeTemps() {
    #expect(Filmstrip.frameCount(duration: 1) == 8)
    #expect(Filmstrip.frameCount(duration: 20) == 40)
    #expect(Filmstrip.frameCount(duration: 3600) == 90)
    #expect(Filmstrip.frameCount(duration: .nan) == 8)
    // Dix vignettes sur 100 s : chacune couvre 10 s.
    #expect(Filmstrip.index(for: 0, duration: 100, count: 10) == 0)
    #expect(Filmstrip.index(for: 9.9, duration: 100, count: 10) == 0)
    #expect(Filmstrip.index(for: 10, duration: 100, count: 10) == 1)
    #expect(Filmstrip.index(for: 100, duration: 100, count: 10) == 9)
    #expect(Filmstrip.index(for: -5, duration: 100, count: 10) == 0)
}

// MARK: - Cible d'un zoom

@Test func cibleDUnZoomChoisieALaMain() throws {
    let track = CursorTrack(samples: [CursorSample(t: 0, x: 0.2, y: 0.4), CursorSample(t: 10, x: 0.8, y: 0.4)])
    let state = RecordingEditorState(duration: 10, track: track)
    let zoom = try #require(state.addZoom(atOutput: 2))
    #expect(zoom.followsCursor)

    state.registerUndo()
    state.setZoomCenter(zoom.id, x: 0.9, y: 1.4)
    let moved = try #require(state.edit.segments.first)
    #expect(moved.centerX == 0.9 && moved.centerY == 1) // ramené dans l'image
    #expect(!moved.followsCursor)                         // il reste sur ce point
    #expect(!moved.isAutomatic)

    // La caméra vise bien ce point : zoomée, la vue contient la cible.
    let cursor = CursorPath(track: track, settings: state.edit.cursor, duration: 10)
    let camera = CameraPath(segments: state.edit.segments, cursor: cursor, settings: state.edit.zoom, duration: 10)
    let view = camera.state(at: 3.5).viewport
    #expect(view.maxX > 0.99 && view.maxY > 0.99)

    state.undo()
    #expect(state.edit.segments.first?.followsCursor == true)
}
