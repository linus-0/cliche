import AppKit
import Combine

/// Zone de dessin de l'éditeur : affiche la composition et gère souris / clavier.
final class CanvasView: NSView, NSTextFieldDelegate {
    let doc: EditorDocument

    private var cancellables = Set<AnyCancellable>()
    private var displayScale: CGFloat = 1
    private var canvasOrigin: CGPoint = .zero
    private var currentLayout = CanvasLayout(size: .zero, imageRect: .zero)
    private var lastTool: Tool

    // Zoom et déplacement dans l'image
    /// 1 = composition ajustée à la vue. Au-delà, elle est agrandie.
    private var zoom: CGFloat = 1
    /// Décalage de la composition par rapport au centre de la vue, en points de la vue.
    private var pan = CGPoint.zero
    /// Échelle d'affichage quand la composition est ajustée à la vue.
    private var fitScale: CGFloat = 1
    /// Agrandissement maximal : 8 points d'écran pour un point de la capture (800 %).
    private static let maximumPointScale: CGFloat = 8

    private enum Drag {
        case none
        case creating(id: UUID, start: CGPoint)
        /// `isCopy` : on déplace une copie faite par ⌥-glisser ; sans mouvement, elle est retirée.
        case moving(id: UUID, last: CGPoint, moved: Bool, isCopy: Bool)
        case placing(id: UUID, last: CGPoint)
        case resizing(id: UUID, handle: Int, anchor: CGPoint)
    }
    private var drag: Drag = .none

    /// Partie fixe de la composition (fond, capture, ombre), rendue une fois à la résolution de l'écran.
    /// La redessiner à chaque mouvement de souris coûtait ~130 ms sur une grande capture Retina,
    /// contre ~20 ms en la gardant en cache : le dessin d'annotations reste fluide.
    /// Seule la partie visible dans la vue est rendue : quand on zoome, l'image entière serait énorme.
    private struct BaseCache {
        let bitmap: CGImage
        let pixelWidth: Int
        let pixelHeight: Int
        let displayScale: CGFloat
        /// Coin haut gauche de la partie rendue, par rapport à celui de la composition (points de la vue).
        let offset: CGPoint
        let layout: CanvasLayout
        let image: CGImage
        let background: Background
        let backgroundImage: CGImage?
        let cornerRadius: Double
        let shadow: Double
    }
    private var baseCache: BaseCache?

    // Édition de texte en place
    private var textField: NSTextField?
    private var editingID: UUID?
    private var editingIsNew = false
    private var editingStyle: (RGBA, Int, Bool)?

    init(doc: EditorDocument) {
        self.doc = doc
        self.lastTool = doc.tool
        super.init(frame: .zero)
        // Depuis macOS 14, une vue peut dessiner hors de ses limites : sans ça, le fond gris
        // de la zone de dessin recouvrait la barre d'outils et la barre du haut.
        clipsToBounds = true
        doc.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.documentChanged() }
            .store(in: &cancellables)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateGeometry()
        positionTextField()
    }

    private func documentChanged() {
        if doc.tool != lastTool {
            lastTool = doc.tool
            if editingID != nil { endEditing() }
            window?.invalidateCursorRects(for: self)
            if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        }
        if let id = editingID {
            updateGeometry()
            if let a = doc.annotation(id) {
                if editingStyle == nil || editingStyle! != (a.color, a.size, a.filled) {
                    if let field = textField { styleTextField(field, for: a) }
                }
                positionTextField()
            } else {
                cancelEditing()
            }
        }
        needsDisplay = true
    }

    // MARK: - Géométrie

    private static let margin: CGFloat = 28

    private func updateGeometry() {
        currentLayout = doc.layout()
        let size = currentLayout.size
        guard size.width > 0, size.height > 0 else { return }
        let availableW = max(bounds.width - Self.margin * 2, 40)
        let availableH = max(bounds.height - Self.margin * 2, 40)
        var fit = min(availableW / size.width, availableH / size.height)
        fit = min(fit, 1 / doc.pixelScale) // ajustée à la vue, mais jamais au-delà de la taille réelle
        fitScale = max(fit, 0.02)
        displayScale = min(fitScale * max(zoom, 1), largestScale)
        zoom = displayScale / fitScale
        let w = size.width * displayScale
        let h = size.height * displayScale
        // La composition ne se déplace que dans le sens où elle dépasse de la vue.
        let slackX = (w - bounds.width) / 2 + Self.margin
        let slackY = (h - bounds.height) / 2 + Self.margin
        pan.x = w > bounds.width ? min(max(pan.x, -slackX), slackX) : 0
        pan.y = h > bounds.height ? min(max(pan.y, -slackY), slackY) : 0
        canvasOrigin = CGPoint(x: ((bounds.width - w) / 2 + pan.x).rounded(),
                               y: ((bounds.height - h) / 2 + pan.y).rounded())
    }

    /// Plus grande échelle d'affichage permise.
    private var largestScale: CGFloat {
        max(Self.maximumPointScale / doc.pixelScale, fitScale)
    }

    private var isZoomed: Bool { zoom > 1.0001 }

    // MARK: - Zoom et déplacement

    /// Change l'agrandissement en gardant fixe le point de l'image situé sous `anchor` (repère de la vue).
    /// Sans ancre, on zoome autour du centre de la vue.
    private func setZoom(_ value: CGFloat, anchor: CGPoint? = nil) {
        updateGeometry()
        let anchor = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let newZoom = min(max(value, 1), largestScale / fitScale)
        guard abs(newZoom - zoom) > 0.0001 else { return }
        // Point de la composition sous l'ancre, avant le changement.
        let before = CGPoint(x: (anchor.x - canvasOrigin.x) / displayScale,
                             y: (anchor.y - canvasOrigin.y) / displayScale)
        zoom = newZoom
        let scale = fitScale * newZoom
        let size = currentLayout.size
        // Décalage qui ramène ce point sous l'ancre.
        pan = CGPoint(x: anchor.x - before.x * scale - (bounds.width - size.width * scale) / 2,
                      y: anchor.y - before.y * scale - (bounds.height - size.height * scale) / 2)
        if newZoom <= 1.0001 { pan = .zero }
        viewTransformChanged()
    }

    private func viewTransformChanged() {
        updateGeometry()
        if let id = editingID, let field = textField, let a = doc.annotation(id) {
            styleTextField(field, for: a)
            positionTextField()
        }
        needsDisplay = true
    }

    /// Pincement sur le pavé tactile.
    override func magnify(with event: NSEvent) {
        setZoom(zoom * (1 + event.magnification), anchor: convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            // ⌘ ou ⌥ + défilement : zoom autour de la souris.
            let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.1
            setZoom(zoom * exp(step), anchor: convert(event.locationInWindow, from: nil))
            return
        }
        guard isZoomed else {
            super.scrollWheel(with: event)
            return
        }
        // Image agrandie : le défilement la déplace.
        let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        pan.x += event.scrollingDeltaX * factor
        pan.y += event.scrollingDeltaY * factor
        viewTransformChanged()
    }

    // Menu Présentation.
    @objc func clicheZoomIn(_ sender: Any?) { setZoom(zoom * 1.5) }
    @objc func clicheZoomOut(_ sender: Any?) { setZoom(zoom / 1.5) }
    @objc func clicheZoomToFit(_ sender: Any?) { setZoom(1) }
    @objc func clicheZoomActualSize(_ sender: Any?) {
        updateGeometry()
        setZoom(1 / doc.pixelScale / fitScale)
    }

    /// Pastille « 250 % » en bas à droite, affichée tant que l'image est agrandie. Un clic revient à l'image entière.
    private var zoomBadgeRect: CGRect {
        CGRect(x: bounds.maxX - 78, y: bounds.maxY - 36, width: 66, height: 24)
    }

    private func drawZoomBadge() {
        guard isZoomed else { return }
        let rect = zoomBadgeRect
        NSColor.black.withAlphaComponent(0.62).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).fill()
        let text = "\(Int((displayScale * doc.pixelScale * 100).rounded())) %" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
    }

    /// Point de la vue → point de la capture (pixels).
    private func imagePoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - canvasOrigin.x) / displayScale - currentLayout.imageRect.minX,
                y: (p.y - canvasOrigin.y) / displayScale - currentLayout.imageRect.minY)
    }

    /// Point de la capture (pixels) → point de la vue.
    private func viewPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x + currentLayout.imageRect.minX) * displayScale + canvasOrigin.x,
                y: (p.y + currentLayout.imageRect.minY) * displayScale + canvasOrigin.y)
    }

    private func viewRect(_ r: CGRect) -> CGRect {
        let origin = viewPoint(r.origin)
        return CGRect(x: origin.x, y: origin.y, width: r.width * displayScale, height: r.height * displayScale)
    }

    // MARK: - Dessin

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        updateGeometry()

        NSColor.underPageBackgroundColor.setFill()
        bounds.intersection(dirtyRect).fill()

        let canvasRect = CGRect(x: canvasOrigin.x,
                                y: canvasOrigin.y,
                                width: currentLayout.size.width * displayScale,
                                height: currentLayout.size.height * displayScale)
        // Partie de la composition qui se trouve dans la vue (toute la composition, sauf quand on a zoomé).
        let visible = canvasRect.intersection(bounds)
        guard !visible.isEmpty else { return }
        if doc.background == .transparent {
            drawChecker(ctx, in: canvasRect, visible: visible)
        }

        ctx.saveGState()
        ctx.clip(to: canvasRect)
        let backing = window?.backingScaleFactor ?? 2
        let base = baseBitmap(visible: visible, backing: backing)
        if let base {
            // Un pixel du cache = un pixel de l'écran : aucune remise à l'échelle.
            let size = CGSize(width: CGFloat(base.width) / backing, height: CGFloat(base.height) / backing)
            Renderer.drawImage(base, in: CGRect(origin: visible.origin, size: size), ctx: ctx)
        }
        ctx.translateBy(x: canvasOrigin.x, y: canvasOrigin.y)
        ctx.scaleBy(x: displayScale, y: displayScale)
        ctx.interpolationQuality = imageInterpolation(backing: backing)
        if base == nil {
            Renderer.drawBase(doc, layout: currentLayout, in: ctx)
        }
        Renderer.drawContent(doc, layout: currentLayout, in: ctx, hiding: editingID)
        ctx.restoreGState()

        drawSelection(ctx)
        drawZoomBadge()
    }

    /// Très agrandie, la capture montre ses pixels nets plutôt qu'un dégradé flou entre eux.
    private func imageInterpolation(backing: CGFloat) -> CGInterpolationQuality {
        displayScale * backing >= 4 ? .none : .high
    }

    /// Renvoie la partie fixe depuis le cache, ou la redessine si quelque chose a changé
    /// (taille de la vue, zoom, déplacement, image, recadrage, fond, marge, coins, ombre).
    /// - Parameter visible: partie de la composition à rendre, dans le repère de la vue.
    private func baseBitmap(visible: CGRect, backing: CGFloat) -> CGImage? {
        let pixelWidth = Int((visible.width * backing).rounded(.up))
        let pixelHeight = Int((visible.height * backing).rounded(.up))
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        let offset = CGPoint(x: visible.minX - canvasOrigin.x, y: visible.minY - canvasOrigin.y)

        if let cache = baseCache,
           cache.pixelWidth == pixelWidth, cache.pixelHeight == pixelHeight, cache.displayScale == displayScale,
           cache.offset == offset,
           cache.layout.size == currentLayout.size, cache.layout.imageRect == currentLayout.imageRect,
           cache.image === doc.image, cache.backgroundImage === doc.backgroundImage,
           cache.background == doc.background,
           cache.cornerRadius == doc.cornerRadius, cache.shadow == doc.shadow {
            return cache.bitmap
        }

        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
              let ctx = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            baseCache = nil
            return nil
        }
        // Même repère que la vue : origine en haut à gauche, y vers le bas.
        ctx.translateBy(x: 0, y: CGFloat(pixelHeight))
        ctx.scaleBy(x: 1, y: -1)
        ctx.scaleBy(x: backing, y: backing)
        ctx.translateBy(x: -offset.x, y: -offset.y)
        ctx.scaleBy(x: displayScale, y: displayScale)
        ctx.interpolationQuality = imageInterpolation(backing: backing)
        Renderer.drawBase(doc, layout: currentLayout, in: ctx)
        guard let bitmap = ctx.makeImage() else {
            baseCache = nil
            return nil
        }
        baseCache = BaseCache(bitmap: bitmap, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                              displayScale: displayScale, offset: offset,
                              layout: currentLayout, image: doc.image, background: doc.background,
                              backgroundImage: doc.backgroundImage,
                              cornerRadius: doc.cornerRadius, shadow: doc.shadow)
        return bitmap
    }

    /// Damier du fond transparent. Seules les cases de la partie visible sont dessinées, mais elles
    /// restent calées sur le coin de la composition : le damier ne glisse pas quand on déplace l'image.
    private func drawChecker(_ ctx: CGContext, in rect: CGRect, visible: CGRect) {
        ctx.saveGState()
        ctx.clip(to: visible)
        ctx.setFillColor(CGColor(gray: 0.94, alpha: 1))
        ctx.fill(visible)
        ctx.setFillColor(CGColor(gray: 0.82, alpha: 1))
        let cell: CGFloat = 8
        var row = max(0, Int(((visible.minY - rect.minY) / cell).rounded(.down)))
        var y = rect.minY + CGFloat(row) * cell
        let firstColumn = max(0, Int(((visible.minX - rect.minX) / cell).rounded(.down)))
        while y < visible.maxY {
            var column = firstColumn
            if (column + row) % 2 != 0 { column += 1 }
            var x = rect.minX + CGFloat(column) * cell
            while x < visible.maxX {
                ctx.fill(CGRect(x: x, y: y, width: cell, height: cell))
                x += cell * 2
            }
            y += cell
            row += 1
        }
        ctx.restoreGState()
    }

    private func drawSelection(_ ctx: CGContext) {
        guard let a = doc.selected, a.id != editingID else { return }
        let accent = NSColor.controlAccentColor.cgColor
        ctx.saveGState()
        if a.kind != .arrow {
            var outline = viewRect(Renderer.bounds(of: a, scale: doc.pixelScale))
            if !a.kind.isRectBased { outline = outline.insetBy(dx: -4, dy: -4) }
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(outline)
            ctx.setLineDash(phase: 0, lengths: [])
        }
        for h in handlePoints(a) {
            let handle = CGRect(x: h.x - 4.5, y: h.y - 4.5, width: 9, height: 9)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fillEllipse(in: handle)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: handle)
        }
        ctx.restoreGState()
    }

    private func handlePoints(_ a: Annotation) -> [CGPoint] {
        if a.kind == .arrow {
            return a.points.prefix(2).map { viewPoint($0) }
        }
        if a.kind.isRectBased {
            return a.rect.standardized.cornerPoints.map { viewPoint($0) }
        }
        return []
    }

    private func handleIndex(at point: CGPoint, for a: Annotation) -> Int? {
        for (index, h) in handlePoints(a).enumerated() where hypot(h.x - point.x, h.y - point.y) <= 8 {
            return index
        }
        return nil
    }

    override func resetCursorRects() {
        let cursor: NSCursor
        switch doc.tool {
        case .select: cursor = .arrow
        case .text: cursor = .iBeam
        default: cursor = .crosshair
        }
        addCursorRect(bounds, cursor: cursor)
    }

    // MARK: - Souris

    override func mouseDown(with event: NSEvent) {
        if editingID != nil {
            endEditing()
            return
        }
        window?.makeFirstResponder(self)
        updateGeometry()
        let vp = convert(event.locationInWindow, from: nil)
        if isZoomed, zoomBadgeRect.contains(vp) {
            setZoom(1)
            return
        }
        let p = imagePoint(vp)
        let tolerance = 6 / displayScale

        // 1. Poignées de l'annotation sélectionnée
        if let selected = doc.selected, let handle = handleIndex(at: vp, for: selected) {
            doc.pushUndo()
            let anchor: CGPoint
            if selected.kind == .arrow {
                anchor = selected.points[1 - handle]
            } else {
                anchor = selected.rect.standardized.cornerPoints[(handle + 2) % 4]
            }
            drag = .resizing(id: selected.id, handle: handle, anchor: anchor)
            return
        }

        // 2. Double-clic sur un texte : édition
        if event.clickCount == 2, let hit = doc.hitTest(p, tolerance: tolerance), hit.kind == .text {
            doc.selectedID = hit.id
            doc.pushUndo()
            beginEditing(hit.id, isNew: false)
            return
        }

        // 3. Outil sélection : choisir / déplacer
        if doc.tool == .select {
            if let hit = doc.hitTest(p, tolerance: tolerance) {
                doc.selectedID = hit.id
                if event.modifierFlags.contains(.option), let copy = doc.duplicateSelected(offset: 0) {
                    // ⌥-glisser : c'est une copie qu'on déplace, l'original reste en place.
                    drag = .moving(id: copy, last: p, moved: false, isCopy: true)
                } else {
                    doc.pushUndo()
                    drag = .moving(id: hit.id, last: p, moved: false, isCopy: false)
                }
            } else {
                doc.selectedID = nil
            }
            return
        }

        // 4. Outil de dessin : on peut encore attraper l'annotation sélectionnée par son contour
        if let selected = doc.selected,
           Renderer.hits(selected, p, tolerance: tolerance, scale: doc.pixelScale, interior: false) {
            doc.pushUndo()
            drag = .moving(id: selected.id, last: p, moved: false, isCopy: false)
            return
        }

        // 5. Nouvelle annotation
        doc.pushUndo()
        var a = doc.newAnnotation(kind: doc.tool)
        switch doc.tool {
        case .text:
            let fontSize = Metrics.fontSize(a.size) * doc.pixelScale
            a.rect = CGRect(x: p.x, y: p.y - fontSize * 0.65, width: 0, height: 0)
            doc.add(a)
            doc.selectedID = a.id
            beginEditing(a.id, isNew: true)
            return
        case .step:
            a.points = [p]
            a.number = doc.nextStepNumber()
            doc.add(a)
            doc.selectedID = a.id
            drag = .placing(id: a.id, last: p)
            return
        case .arrow:
            a.points = [p, p]
        case .pen, .highlighter:
            a.points = [p]
        default:
            a.rect = CGRect(origin: p, size: .zero)
        }
        doc.add(a)
        doc.selectedID = a.id
        drag = .creating(id: a.id, start: p)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = imagePoint(convert(event.locationInWindow, from: nil))
        let shift = event.modifierFlags.contains(.shift)
        let minStep = 1.5 / displayScale

        switch drag {
        case .none:
            break
        case let .creating(id, start):
            doc.update(id) { a in
                switch a.kind {
                case .arrow:
                    a.points[1] = shift ? Self.snap45(from: start, to: p) : p
                case .pen, .highlighter:
                    if shift {
                        a.points = [start, p]
                    } else if let last = a.points.last, last.distance(to: p) >= minStep {
                        a.points.append(p)
                    }
                default:
                    a.rect = shift ? Self.squareRect(from: start, to: p) : CGRect(from: start, to: p)
                }
            }
        case let .moving(id, last, _, isCopy):
            let dx = p.x - last.x
            let dy = p.y - last.y
            doc.update(id) { $0.translate(dx: dx, dy: dy) }
            drag = .moving(id: id, last: p, moved: true, isCopy: isCopy)
        case let .placing(id, last):
            let dx = p.x - last.x
            let dy = p.y - last.y
            doc.update(id) { $0.translate(dx: dx, dy: dy) }
            drag = .placing(id: id, last: p)
        case let .resizing(id, handle, anchor):
            doc.update(id) { a in
                if a.kind == .arrow {
                    a.points[handle] = shift ? Self.snap45(from: anchor, to: p) : p
                } else {
                    a.rect = shift ? Self.squareRect(from: anchor, to: p) : CGRect(from: anchor, to: p)
                }
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch drag {
        case let .creating(id, _):
            if let a = doc.annotation(id), isTooSmall(a) {
                doc.remove(id)
                doc.discardLastUndo()
            }
        case let .moving(id, _, moved, isCopy):
            if !moved {
                // Simple clic : rien n'a changé. Une copie restée sur son original n'a pas lieu d'être.
                if isCopy { doc.remove(id) }
                doc.discardLastUndo()
            }
        default:
            break
        }
        drag = .none
    }

    private func isTooSmall(_ a: Annotation) -> Bool {
        let minimum = 4 / displayScale
        switch a.kind {
        case .arrow:
            return a.points.count < 2 || a.points[0].distance(to: a.points[1]) < minimum * 2
        case .pen, .highlighter:
            return a.points.count < 2
        default:
            let r = a.rect.standardized
            return r.width < minimum || r.height < minimum
        }
    }

    private static func snap45(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let step = CGFloat.pi / 4
        let angle = (atan2(dy, dx) / step).rounded() * step
        let length = hypot(dx, dy)
        return CGPoint(x: a.x + cos(angle) * length, y: a.y + sin(angle) * length)
    }

    private static func squareRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let side = max(abs(dx), abs(dy))
        let end = CGPoint(x: a.x + (dx < 0 ? -side : side), y: a.y + (dy < 0 ? -side : side))
        return CGRect(from: a, to: end)
    }

    // MARK: - Clavier

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117: // Retour arrière, Suppr
            doc.deleteSelected()
            return
        case 53: // Échap
            doc.selectedID = nil
            return
        case 123, 124, 125, 126: // Flèches : déplacer de 1 point (10 avec Maj)
            if let id = doc.selectedID {
                let step = (event.modifierFlags.contains(.shift) ? 10 : 1) * doc.pixelScale
                var dx: CGFloat = 0
                var dy: CGFloat = 0
                switch event.keyCode {
                case 123: dx = -step
                case 124: dx = step
                case 125: dy = step
                default: dy = -step
                }
                doc.pushUndo()
                doc.update(id) { $0.translate(dx: dx, dy: dy) }
                return
            }
        default:
            break
        }

        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        if modifiers.isEmpty, let characters = event.charactersIgnoringModifiers?.lowercased() {
            if let tool = Tool.allCases.first(where: { $0.key == characters }) {
                doc.tool = tool
                return
            }
            if characters == "k" {
                doc.beginCropping()
                return
            }
        }
        super.keyDown(with: event)
    }

    // ⌘C / ⌘V traités ici directement : la vue SwiftUI parente pourrait sinon intercepter ces commandes.
    @objc func copy(_ sender: Any?) {
        (window?.windowController as? EditorWindowController)?.copyImage()
    }

    @objc func paste(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.pasteFromClipboard(sender)
    }

    // MARK: - Texte

    private func beginEditing(_ id: UUID, isNew: Bool) {
        guard let a = doc.annotation(id) else { return }
        editingID = id
        editingIsNew = isNew

        let field = NSTextField(string: a.text)
        field.isBordered = false
        field.isBezeled = false
        field.focusRingType = .none
        field.delegate = self
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.maximumNumberOfLines = 0 // plusieurs lignes : ⌥↩ ou ⇧↩ va à la ligne
        styleTextField(field, for: a)
        addSubview(field)
        textField = field
        positionTextField()
        window?.makeFirstResponder(field)
        needsDisplay = true
    }

    private func styleTextField(_ field: NSTextField, for a: Annotation) {
        editingStyle = (a.color, a.size, a.filled)
        let fontSize = Metrics.fontSize(a.size) * doc.pixelScale * displayScale
        field.font = Renderer.roundedFont(size: max(fontSize, 6))
        if a.filled {
            field.drawsBackground = true
            field.backgroundColor = a.color.nsColor
            field.textColor = a.color.luminance > 0.65 ? NSColor.black : NSColor.white
        } else {
            field.drawsBackground = false
            field.textColor = a.color.nsColor
        }
    }

    private func positionTextField() {
        guard let field = textField, let id = editingID, let a = doc.annotation(id) else { return }
        let layout = Renderer.textLayout(a, s: doc.pixelScale)
        let origin = viewPoint(CGPoint(x: layout.box.minX + layout.inset.width, y: layout.box.minY + layout.inset.height))
        // Même mesure que le dessin final : le champ grandit avec le texte, en largeur et en nombre de lignes.
        let textWidth = (layout.box.width - layout.inset.width * 2) * displayScale
        let textHeight = (layout.box.height - layout.inset.height * 2) * displayScale
        field.frame = CGRect(x: origin.x - 2, y: origin.y - 1,
                             width: max(textWidth + 24, 60), height: max(textHeight + 4, 14))
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = textField, let id = editingID else { return }
        let text = field.stringValue
        doc.update(id) { $0.text = text }
        positionTextField()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        finishEditing()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)),
           NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
            // ⇧↩ : aller à la ligne (⌥↩ le fait déjà de lui-même).
            textView.insertNewlineIgnoringFieldEditor(nil)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) ||
            commandSelector == #selector(NSResponder.insertNewline(_:)) {
            endEditing()
            return true
        }
        return false
    }

    private func endEditing() {
        window?.makeFirstResponder(self)
        finishEditing()
    }

    private func finishEditing() {
        guard let id = editingID, let field = textField else { return }
        editingID = nil
        textField = nil
        editingStyle = nil
        let text = field.stringValue
        field.delegate = nil
        field.isHidden = true
        // Retrait différé : on peut être appelé pendant la notification de fin d'édition du champ.
        DispatchQueue.main.async { field.removeFromSuperview() }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            doc.remove(id)
            if editingIsNew { doc.discardLastUndo() }
        } else {
            doc.update(id) { $0.text = text }
        }
        needsDisplay = true
    }

    private func cancelEditing() {
        guard let field = textField else { return }
        editingID = nil
        textField = nil
        editingStyle = nil
        field.delegate = nil
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
    }
}
