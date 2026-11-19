import AppKit
import Testing
@testable import Cliche

// Historique des captures, tailles d'export, annotations (duplication, ordre, étapes, cache opaque), texte.

private func plainDocument(width: Int = 400, height: Int = 300, scale: CGFloat = 2) -> EditorDocument {
    let doc = EditorDocument(image: makeImage(width: width, height: height), pixelScale: scale)
    doc.style = FrameStyle(background: .transparent, padding: 0, cornerRadius: 0, shadow: 0, aspect: .auto)
    return doc
}

// MARK: - Historique

@Test func captureGardeeEtRouverteTelleQuelle() throws {
    let folder = try temporaryFolder("cliche-historique")
    defer { try? FileManager.default.removeItem(at: folder) }
    let history = CaptureHistory(folder: folder)
    #expect(history.entries.isEmpty)

    // Une capture annotée, recadrée, avec son cadre.
    let doc = EditorDocument(image: makeImage(width: 400, height: 300, fill: red), pixelScale: 2)
    doc.style = FrameStyle(background: .solid(RGBA(hex: 0x224466)), padding: 30, cornerRadius: 6, shadow: 0.2, aspect: .wide)
    let id = try #require(history.add(image: doc.sourceImage, pixelScale: 2, style: doc.style, limit: 10))
    doc.historyID = id
    var arrow = doc.newAnnotation(kind: .arrow)
    arrow.points = [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 150)]
    doc.add(arrow)
    var note = doc.newAnnotation(kind: .text)
    note.rect = CGRect(x: 50, y: 60, width: 0, height: 0)
    note.text = "Ici\nsur deux lignes"
    doc.add(note)
    doc.setCrop(CropInsets(top: 10, left: 20, bottom: 0, right: 40))
    history.save(doc.captureState(), thumbnail: doc.renderComposite(opaque: false), for: id)
    history.flush()

    // Au lancement suivant : la capture est dans la liste, avec sa vignette.
    let later = CaptureHistory(folder: folder)
    #expect(later.entries.map(\.id) == [id])
    #expect(later.thumbnail(id) != nil)

    let stored = try #require(later.load(id))
    #expect(stored.image.width == 400 && stored.image.height == 300)
    #expect(pixel(stored.image, 200, 150) == [255, 0, 0, 255])
    let reopened = EditorDocument(image: stored.image, pixelScale: CGFloat(stored.state.pixelScale))
    reopened.apply(stored.state)
    #expect(reopened.pixelScale == 2)
    #expect(reopened.cropInsets == CropInsets(top: 10, left: 20, bottom: 0, right: 40))
    #expect(reopened.style == doc.style)
    #expect(reopened.annotations == doc.annotations)
    #expect(reopened.annotations[1].text == "Ici\nsur deux lignes")
    // Rouvrir n'est pas une modification : rien à annuler.
    #expect(!reopened.canUndo)

    later.remove(id)
    later.flush()
    #expect(later.entries.isEmpty)
    #expect(CaptureHistory(folder: folder).entries.isEmpty)
}

@Test func historiqueLimiteAuxDernieresCaptures() throws {
    let folder = try temporaryFolder("cliche-historique")
    defer { try? FileManager.default.removeItem(at: folder) }
    let history = CaptureHistory(folder: folder)
    let image = makeImage(width: 40, height: 30)

    // Historique désactivé : rien n'est gardé.
    #expect(history.add(image: image, pixelScale: 1, style: FrameStyle(), limit: 0) == nil)
    #expect(history.entries.isEmpty)

    var ids: [String] = []
    for step in 0..<5 {
        let date = Date(timeIntervalSince1970: 1_800_000_000 + Double(step) * 60)
        ids.append(try #require(history.add(image: image, pixelScale: 1, style: FrameStyle(), limit: 3, now: date)))
    }
    history.flush()
    // Les trois plus récentes, la dernière en tête.
    #expect(history.entries.map(\.id) == [ids[4], ids[3], ids[2]])
    #expect(CaptureHistory(folder: folder).entries.map(\.id) == [ids[4], ids[3], ids[2]])

    history.removeAll()
    history.flush()
    #expect(CaptureHistory(folder: folder).entries.isEmpty)
}

@Test func rouvrirUneCaptureNeChangePasLeCadreDesSuivantes() {
    // Réglages rangés dans un domaine jetable, propre à ce test.
    let name = "cliche-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }

    let doc = EditorDocument(image: makeImage(width: 400, height: 300), pixelScale: 2, defaults: defaults)
    doc.padding = 12 // retenu pour la prochaine capture
    doc.background = .gradient(3)
    let old = CaptureState(createdAt: Date(timeIntervalSince1970: 1_700_000_000), pixelScale: 2,
                           style: FrameStyle(background: .gradient(5), padding: 150, cornerRadius: 30, shadow: 1, aspect: .square))
    doc.apply(old)
    #expect(doc.padding == 150 && doc.background == .gradient(5))
    #expect(defaults.double(forKey: "style.padding") == 12)
    #expect(defaults.string(forKey: "style.background") == "gradient:3")
    // La capture suivante reprend donc le cadre d'avant, pas celui de la vieille capture rouverte.
    let next = EditorDocument(image: makeImage(width: 100, height: 100), pixelScale: 2, defaults: defaults)
    #expect(next.padding == 12 && next.background == .gradient(3))

    // Une modification faite ensuite dans la capture rouverte, elle, est retenue.
    doc.updateStyle("marge") { $0.padding = 77 }
    #expect(defaults.double(forKey: "style.padding") == 77)
    // Et un recadrage fait juste après la réouverture s'annule bien.
    doc.setCrop(CropInsets(top: 0, left: 10, bottom: 0, right: 0))
    doc.undo()
    #expect(doc.cropInsets == .zero)
}

@Test func datesDeLHistorique() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
    func date(_ day: Int, _ hour: Int, _ minute: Int, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: 11, day: day, hour: hour, minute: minute))!
    }
    let now = date(19, 16, 0)
    #expect(HistoryFormat.date(date(19, 14, 3), now: now, calendar: calendar) == "Aujourd'hui à 14h03")
    #expect(HistoryFormat.date(date(18, 9, 12), now: now, calendar: calendar) == "Hier à 9h12")
    #expect(HistoryFormat.date(date(2, 18, 40), now: now, calendar: calendar) == "2 nov. à 18h40")
    #expect(HistoryFormat.date(date(2, 18, 40, year: 2025), now: now, calendar: calendar) == "2 nov. 2025 à 18h40")
}

// MARK: - Tailles d'export

@Test func taillesDExportDesImages() throws {
    // Capture Retina de 3000 × 2000 px (1500 × 1000 points).
    let size = CGSize(width: 3000, height: 2000)
    #expect(ImageExportSize.full.factor(pixelSize: size, pixelScale: 2) == 1)
    #expect(ImageExportSize.standard.factor(pixelSize: size, pixelScale: 2) == 0.5)
    #expect(abs(ImageExportSize.web.factor(pixelSize: size, pixelScale: 2) - 1600.0 / 3000) < 1e-9)
    // Jamais d'agrandissement : une petite image reste telle quelle.
    #expect(ImageExportSize.web.factor(pixelSize: CGSize(width: 800, height: 600), pixelScale: 2) == 1)
    #expect(ImageExportSize.standard.factor(pixelSize: size, pixelScale: 1) == 1)

    let doc = plainDocument(width: 400, height: 300, scale: 2)
    let full = try #require(doc.renderExport(opaque: false, size: .full))
    #expect(full.image.width == 400 && full.image.height == 300 && full.pixelScale == 2)
    let standard = try #require(doc.renderExport(opaque: false, size: .standard))
    #expect(standard.image.width == 200 && standard.image.height == 150 && standard.pixelScale == 1)
    #expect(pixel(standard.image, 100, 75) == [255, 255, 255, 255])

    let wide = plainDocument(width: 3200, height: 400, scale: 2)
    let web = try #require(wide.renderExport(opaque: true, size: .web))
    #expect(web.image.width == 1600 && web.image.height == 200 && web.pixelScale == 1)

    // 1080p et 720p bornent le grand et le petit côté de la vidéo.
    #expect(VideoExportSize.p1080.maxSize == (1920, 1080))
    #expect(VideoExportSize.p720.maxSize == (1280, 720))
}

// MARK: - Annotations

@Test func dupliquerEtChangerLOrdre() throws {
    let doc = plainDocument()
    var first = doc.newAnnotation(kind: .rectangle)
    first.rect = CGRect(x: 10, y: 10, width: 50, height: 40)
    var second = doc.newAnnotation(kind: .ellipse)
    second.rect = CGRect(x: 100, y: 100, width: 50, height: 40)
    doc.add(first)
    doc.add(second)

    // La copie se pose juste au-dessus de l'original, décalée de 12 points (24 px en Retina).
    doc.selectedID = first.id
    let copyID = try #require(doc.duplicateSelected())
    #expect(doc.annotations.map(\.id) == [first.id, copyID, second.id])
    #expect(doc.selectedID == copyID)
    #expect(doc.annotations[1].rect == CGRect(x: 34, y: 34, width: 50, height: 40))
    #expect(doc.annotations[1].kind == .rectangle)

    doc.moveSelected(.front)
    #expect(doc.annotations.map(\.id) == [first.id, second.id, copyID])
    doc.moveSelected(.front) // déjà devant : rien à annuler de plus
    doc.moveSelected(.backward)
    #expect(doc.annotations.map(\.id) == [first.id, copyID, second.id])
    doc.moveSelected(.back)
    #expect(doc.annotations.map(\.id) == [copyID, first.id, second.id])
    doc.moveSelected(.forward)
    #expect(doc.annotations.map(\.id) == [first.id, copyID, second.id])

    // Quatre déplacements et une duplication : cinq annulations ramènent au départ.
    for _ in 0..<5 { doc.undo() }
    #expect(doc.annotations.map(\.id) == [first.id, second.id])
    #expect(!doc.canUndo)
}

@Test func etapesRenumeroteesApresUneSuppression() {
    let doc = plainDocument()
    var ids: [UUID] = []
    for index in 0..<4 {
        var step = doc.newAnnotation(kind: .step)
        step.points = [CGPoint(x: 40 + index * 50, y: 40)]
        step.number = doc.nextStepNumber()
        doc.add(step)
        ids.append(step.id)
    }
    #expect(doc.annotations.map(\.number) == [1, 2, 3, 4])

    doc.selectedID = ids[1]
    doc.deleteSelected()
    #expect(doc.annotations.map(\.number) == [1, 2, 3])
    #expect(doc.annotations.map(\.id) == [ids[0], ids[2], ids[3]])
    #expect(doc.nextStepNumber() == 4)

    // La copie d'une étape prend le numéro suivant.
    doc.selectedID = ids[0]
    doc.duplicateSelected()
    #expect(doc.annotations.map(\.number).sorted() == [1, 2, 3, 4])

    doc.undo()
    doc.undo()
    #expect(doc.annotations.map(\.number) == [1, 2, 3, 4])
}

@Test func cacheOpaqueMasqueVraiment() throws {
    let doc = EditorDocument(image: makeImage(width: 200, height: 100, fill: red), pixelScale: 1)
    doc.style = FrameStyle(background: .transparent, padding: 0, cornerRadius: 0, shadow: 0, aspect: .auto)
    var mask = doc.newAnnotation(kind: .redact)
    mask.rect = CGRect(x: 50, y: 20, width: 100, height: 60)
    doc.add(mask)

    let image = try #require(doc.renderComposite(opaque: false))
    // Sous le cache : la couleur du cache, sans rien de la capture.
    #expect(pixel(image, 100, 50) == [17, 17, 17, 255])
    #expect(pixel(image, 20, 50) == [255, 0, 0, 255])
    // On l'attrape en cliquant n'importe où dedans, et ni la couleur ni la taille ne le concernent.
    #expect(doc.hitTest(CGPoint(x: 100, y: 50), tolerance: 2)?.id == mask.id)
    #expect(!Tool.redact.usesColor && !Tool.redact.usesSize && !Tool.redact.usesFill)
    #expect(Tool.redact.isRectBased && !Tool.redact.isRegion)
}

@Test func texteSurPlusieursLignes() {
    var one = Annotation(kind: .text, color: RGBA.annotationPalette[0], size: 1, filled: false)
    one.text = "Une ligne"
    var two = one
    two.text = "Une ligne\net une autre"
    let single = Renderer.textLayout(one, s: 2).box
    let double = Renderer.textLayout(two, s: 2).box
    #expect(double.height > single.height * 1.7)
    #expect(double.width >= single.width)
}

// MARK: - Texte lu dans la capture

@Test func texteReconnuRemisDansLOrdreDeLecture() {
    // Repère de Vision : origine en bas à gauche. Deux colonnes sur la première ligne, puis deux lignes.
    let fragments = [
        TextRecognition.Fragment(text: "Total", box: CGRect(x: 0.1, y: 0.50, width: 0.2, height: 0.05)),
        TextRecognition.Fragment(text: "Prix", box: CGRect(x: 0.6, y: 0.81, width: 0.1, height: 0.05)),
        TextRecognition.Fragment(text: "Article", box: CGRect(x: 0.1, y: 0.80, width: 0.2, height: 0.05)),
        TextRecognition.Fragment(text: "  ", box: CGRect(x: 0.4, y: 0.65, width: 0.1, height: 0.05)),
        TextRecognition.Fragment(text: "42 €", box: CGRect(x: 0.6, y: 0.505, width: 0.1, height: 0.05)),
        TextRecognition.Fragment(text: "Merci", box: CGRect(x: 0.1, y: 0.20, width: 0.2, height: 0.05))
    ]
    #expect(TextRecognition.layout(fragments) == "Article  Prix\nTotal  42 €\nMerci")
    #expect(TextRecognition.layout([]) == "")
}

@Test func texteLuDansUneImage() async throws {
    // Un mot écrit en gros, noir sur blanc.
    let width = 900
    let height = 260
    let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSAttributedString(string: "Bonjour Cliché", attributes: [
        .font: NSFont.systemFont(ofSize: 96, weight: .semibold),
        .foregroundColor: NSColor.black
    ]).draw(at: CGPoint(x: 40, y: 70))
    NSGraphicsContext.restoreGraphicsState()
    let image = try #require(ctx.makeImage())

    // La reconnaissance de texte dépend de macOS : si elle n'est pas disponible sur cette machine
    // (certaines machines virtuelles), on vérifie seulement que l'appel ne plante pas.
    guard let text = try? await TextRecognition.text(in: image), !text.isEmpty else { return }
    #expect(text.localizedCaseInsensitiveContains("Bonjour"), "texte lu : \(text)")
}
