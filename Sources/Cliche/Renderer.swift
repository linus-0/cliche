import AppKit

/// Dessine la composition (fond, capture, ombre, annotations).
/// Le même code sert à l'aperçu à l'écran et à l'export : ce qu'on voit est ce qu'on exporte.
/// Le contexte reçu doit avoir l'origine en haut à gauche (y vers le bas), en pixels de la composition.
enum Renderer {

    // MARK: - Composition

    static func draw(_ doc: EditorDocument, layout: CanvasLayout, in ctx: CGContext, hiding hiddenID: UUID? = nil) {
        drawBase(doc, layout: layout, in: ctx)
        drawContent(doc, layout: layout, in: ctx, hiding: hiddenID)
    }

    /// Partie fixe : le fond, puis la capture dans son cadre arrondi avec son ombre.
    /// Elle ne dépend d'aucune annotation : l'éditeur la garde en cache pendant qu'on dessine.
    static func drawBase(_ doc: EditorDocument, layout: CanvasLayout, in ctx: CGContext) {
        drawBackground(doc, in: ctx, rect: CGRect(origin: .zero, size: layout.size))

        // Dans un calque, pour que l'ombre suive la forme de la capture (coins arrondis, transparence).
        ctx.saveGState()
        applyFrameShadow(doc, in: ctx)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(framePath(doc, in: layout.imageRect))
        ctx.clip()
        drawImage(doc.image, in: layout.imageRect, ctx: ctx)
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    /// Partie qui change pendant l'édition : zones floutées, focus et annotations.
    static func drawContent(_ doc: EditorDocument, layout: CanvasLayout, in ctx: CGContext, hiding hiddenID: UUID? = nil) {
        let s = doc.pixelScale
        let imageRect = layout.imageRect

        // Zones appliquées à la capture : elles ne débordent pas du cadre arrondi.
        ctx.saveGState()
        ctx.addPath(framePath(doc, in: imageRect))
        ctx.clip()
        ctx.translateBy(x: imageRect.minX, y: imageRect.minY)
        drawRegions(doc, in: ctx, s: s)
        drawFocus(doc, in: ctx, s: s)
        ctx.restoreGState()

        // Annotations au-dessus (elles peuvent déborder sur le fond).
        ctx.saveGState()
        ctx.translateBy(x: imageRect.minX, y: imageRect.minY)
        for a in doc.shownAnnotations where !a.kind.isRegion && a.id != hiddenID {
            drawOverlay(a, s: s, in: ctx)
        }
        ctx.restoreGState()
    }

    /// Contour de la capture : coins continus, au rayon choisi.
    ///
    /// Une capture de fenêtre arrive avec les coins arrondis de la fenêtre (transparents) et son fin liseré
    /// sombre. Si le cadre était moins arrondi que la fenêtre, ce liseré resterait visible dans les coins :
    /// le contour est alors légèrement rentré et au moins aussi arrondi que la fenêtre, pour le laisser dehors.
    static func framePath(_ doc: EditorDocument, in rect: CGRect) -> CGPath {
        var box = rect
        var radius = CGFloat(doc.cornerRadius) * doc.pixelScale
        if let window = WindowCorners.measure(doc.image), doc.image.width > 0 {
            // `rect` peut être à une autre échelle que l'image (aperçu réduit).
            let k = rect.width / CGFloat(doc.image.width)
            let rim = max(1, doc.pixelScale) * k
            box = rect.insetBy(dx: rim, dy: rim)
            // À 45°, un coin continu rentre de 0,2915 × rayon. Il doit passer au-delà du liseré de la fenêtre,
            // avec un pixel de marge pour l'imprécision de la mesure.
            let needed = (window.depth + 1) * k + rim * 0.5
            radius = max(radius, needed / 0.2915)
        }
        return continuousRoundedRectPath(box, radius: radius)
    }

    /// Ombre portée sous la capture (mêmes réglages pour l'image et la vidéo).
    static func applyFrameShadow(_ doc: EditorDocument, in ctx: CGContext) {
        guard doc.shadow > 0.001 else { return }
        let s = doc.pixelScale
        let ds = deviceScale(of: ctx)
        let blur = CGFloat(10 + 50 * doc.shadow) * s
        ctx.setShadow(offset: CGSize(width: 0, height: -blur * 0.3 * ds),
                      blur: blur * ds,
                      color: CGColor(gray: 0, alpha: CGFloat(0.22 + 0.33 * doc.shadow)))
    }

    // MARK: - Calques pour la vidéo

    /// Fond + ombre de la capture (la vidéo vient ensuite se poser dessus).
    static func drawVideoUnderlay(_ doc: EditorDocument, layout: CanvasLayout, in ctx: CGContext) {
        let full = CGRect(origin: .zero, size: layout.size)
        // Pas de transparence en vidéo : le fond « transparent » devient noir.
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(full)
        drawBackground(doc, in: ctx, rect: full)
        ctx.saveGState()
        applyFrameShadow(doc, in: ctx)
        // Un peu en retrait : ce fond sombre ne sert qu'à porter l'ombre ; au bord, adouci, il se verrait
        // à travers la vidéo et dessinerait un liseré noir.
        ctx.addPath(framePath(doc, in: layout.imageRect.insetBy(dx: 1.5, dy: 1.5)))
        ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()
    }

    /// Assombrissement du focus tel qu'il se pose sur la vidéo (limité au cadre arrondi), pour les zones
    /// de focus `annotations`.
    static func drawVideoFocus(_ annotations: [Annotation], doc: EditorDocument, layout: CanvasLayout, in ctx: CGContext) {
        let s = doc.pixelScale
        let imageRect = layout.imageRect
        ctx.saveGState()
        ctx.addPath(framePath(doc, in: imageRect))
        ctx.clip()
        ctx.translateBy(x: imageRect.minX, y: imageRect.minY)
        drawFocus(doc, in: ctx, s: s, annotations: annotations)
        ctx.restoreGState()
    }

    /// Les annotations `annotations` posées par-dessus la vidéo, dans l'ordre donné.
    static func drawVideoAnnotations(_ annotations: [Annotation], doc: EditorDocument, layout: CanvasLayout, in ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: layout.imageRect.minX, y: layout.imageRect.minY)
        for a in annotations where !a.kind.isRegion {
            drawOverlay(a, s: doc.pixelScale, in: ctx)
        }
        ctx.restoreGState()
    }

    /// Masque blanc (zones gardées) sur fond noir, dans le repère de la composition.
    /// Sans `matching` : la capture entière, dans son cadre arrondi. Avec : les zones des annotations retenues.
    static func drawMask(_ doc: EditorDocument, layout: CanvasLayout, in ctx: CGContext,
                         matching: ((Annotation) -> Bool)? = nil) {
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: layout.size))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        let s = doc.pixelScale
        guard let matching else {
            ctx.addPath(framePath(doc, in: layout.imageRect))
            ctx.fillPath()
            return
        }
        ctx.translateBy(x: layout.imageRect.minX, y: layout.imageRect.minY)
        for a in doc.annotations where matching(a) {
            let r = a.rect.standardized
            guard r.width > 0, r.height > 0 else { continue }
            ctx.addPath(roundedRectPath(r, radius: 6 * s))
            ctx.fillPath()
        }
    }

    // MARK: - Fond

    static func drawBackground(_ doc: EditorDocument, in ctx: CGContext, rect: CGRect) {
        switch doc.background {
        case .transparent:
            break
        case .solid(let color):
            ctx.setFillColor(color.cgColor)
            ctx.fill(rect)
        case .gradient(let index):
            let safeIndex = max(0, min(GradientPreset.all.count - 1, index))
            drawGradient(GradientPreset.all[safeIndex], in: ctx, rect: rect)
        case .image:
            if let picture = doc.backgroundImage {
                let iw = CGFloat(picture.width)
                let ih = CGFloat(picture.height)
                let scale = max(rect.width / iw, rect.height / ih)
                let w = iw * scale
                let h = ih * scale
                let target = CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
                ctx.saveGState()
                ctx.clip(to: rect)
                drawImage(picture, in: target, ctx: ctx)
                ctx.restoreGState()
            } else {
                drawGradient(GradientPreset.all[0], in: ctx, rect: rect)
            }
        }
    }

    static func drawGradient(_ preset: GradientPreset, in ctx: CGContext, rect: CGRect) {
        let colors = preset.colors.map { $0.cgColor } as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: nil) else { return }
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.drawLinearGradient(gradient,
                               start: CGPoint(x: rect.minX, y: rect.minY),
                               end: CGPoint(x: rect.maxX, y: rect.maxY),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    /// Dessine une CGImage à l'endroit dans un contexte dont l'axe y pointe vers le bas.
    static func drawImage(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    // MARK: - Zones (flou, pixellisation, focus)

    static func drawRegions(_ doc: EditorDocument, in ctx: CGContext, s: CGFloat) {
        let full = CGRect(origin: .zero, size: doc.imageSize)
        for a in doc.shownAnnotations where a.kind == .blur || a.kind == .pixelate {
            let r = a.rect.standardized
            guard r.width > 0, r.height > 0 else { continue }
            guard let filtered = (a.kind == .blur ? doc.blurredImage(level: a.size) : doc.pixelatedImage(level: a.size))
            else { continue }
            ctx.saveGState()
            ctx.addPath(roundedRectPath(r, radius: 6 * s))
            ctx.clip()
            drawImage(filtered, in: full, ctx: ctx)
            ctx.restoreGState()
        }
    }

    /// `annotations` : les annotations à prendre en compte (par défaut, celles visibles sur l'image affichée).
    static func drawFocus(_ doc: EditorDocument, in ctx: CGContext, s: CGFloat, annotations: [Annotation]? = nil) {
        let rects = (annotations ?? doc.shownAnnotations).filter { $0.kind == .focus }.map { $0.rect.standardized }
        guard !rects.isEmpty else { return }
        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.55))
        ctx.fill(CGRect(origin: .zero, size: doc.imageSize))
        ctx.setBlendMode(.clear)
        for r in rects where r.width > 0 && r.height > 0 {
            ctx.addPath(roundedRectPath(r, radius: 10 * s))
            ctx.fillPath()
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    // MARK: - Annotations

    static func drawOverlay(_ a: Annotation, s: CGFloat, in ctx: CGContext) {
        switch a.kind {
        case .rectangle, .roundedRect, .ellipse:
            drawShape(a, s: s, in: ctx)
        case .arrow:
            drawArrow(a, s: s, in: ctx)
        case .text:
            drawText(a, s: s, in: ctx)
        case .step:
            drawStep(a, s: s, in: ctx)
        case .pen, .highlighter:
            drawFreehand(a, s: s, in: ctx)
        case .redact:
            drawRedaction(a, s: s, in: ctx)
        case .select, .focus, .blur, .pixelate:
            break
        }
    }

    /// Cache opaque : un aplat sans transparence ni ombre, pour qu'il ne reste rien de ce qui est dessous.
    static func drawRedaction(_ a: Annotation, s: CGFloat, in ctx: CGContext) {
        let r = a.rect.standardized
        guard r.width > 0, r.height > 0 else { return }
        ctx.saveGState()
        ctx.addPath(roundedRectPath(r, radius: 3 * s))
        ctx.setFillColor(RGBA.redaction.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
    }

    static func applySoftShadow(_ ctx: CGContext, s: CGFloat) {
        let ds = deviceScale(of: ctx)
        ctx.setShadow(offset: CGSize(width: 0, height: -1.5 * s * ds),
                      blur: 4 * s * ds,
                      color: CGColor(gray: 0, alpha: 0.3))
    }

    static func shapePath(_ a: Annotation, s: CGFloat) -> CGPath {
        let r = a.rect.standardized
        switch a.kind {
        case .ellipse:
            return CGPath(ellipseIn: r, transform: nil)
        case .roundedRect:
            return roundedRectPath(r, radius: max(10 * s, min(r.width, r.height) * 0.12))
        default:
            return CGPath(rect: r, transform: nil)
        }
    }

    static func drawShape(_ a: Annotation, s: CGFloat, in ctx: CGContext) {
        let r = a.rect.standardized
        guard r.width > 0, r.height > 0 else { return }
        let path = shapePath(a, s: s)
        if a.filled {
            ctx.saveGState()
            ctx.addPath(path)
            ctx.setFillColor(a.color.withAlpha(0.28).cgColor)
            ctx.fillPath()
            ctx.restoreGState()
        }
        ctx.saveGState()
        applySoftShadow(ctx, s: s)
        ctx.addPath(path)
        ctx.setStrokeColor(a.color.cgColor)
        ctx.setLineWidth(Metrics.lineWidth(a.size) * s)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func drawArrow(_ a: Annotation, s: CGFloat, in ctx: CGContext) {
        guard a.points.count >= 2 else { return }
        let start = a.points[0]
        let tip = a.points[1]
        let lw = Metrics.lineWidth(a.size) * s
        let dx = tip.x - start.x
        let dy = tip.y - start.y
        let length = hypot(dx, dy)
        guard length > 1 else { return }

        let ux = dx / length
        let uy = dy / length
        let nx = -uy
        let ny = ux
        let headLength = min(max(lw * 3.6, 12 * s), length * 0.8)
        let headHalf = headLength * 0.58
        let shaftHalf = lw * 0.5
        let tailHalf = max(lw * 0.2, 0.5)
        let base = CGPoint(x: tip.x - ux * headLength, y: tip.y - uy * headLength)

        func side(_ p: CGPoint, _ k: CGFloat) -> CGPoint {
            CGPoint(x: p.x + nx * k, y: p.y + ny * k)
        }

        // Flèche effilée : queue fine, corps, pointe pleine.
        let path = CGMutablePath()
        path.move(to: side(start, tailHalf))
        path.addLine(to: side(base, shaftHalf))
        path.addLine(to: side(base, headHalf))
        path.addLine(to: tip)
        path.addLine(to: side(base, -headHalf))
        path.addLine(to: side(base, -shaftHalf))
        path.addLine(to: side(start, -tailHalf))
        path.closeSubpath()

        ctx.saveGState()
        applySoftShadow(ctx, s: s)
        ctx.addPath(path)
        ctx.setFillColor(a.color.cgColor)
        ctx.setStrokeColor(a.color.cgColor)
        ctx.setLineWidth(max(lw * 0.3, 1))
        ctx.setLineJoin(.round)
        ctx.drawPath(using: .fillStroke)
        ctx.restoreGState()
    }

    struct TextLayout {
        let box: CGRect
        let string: NSAttributedString
        let inset: CGSize
        let fontSize: CGFloat
    }

    static func textLayout(_ a: Annotation, s: CGFloat) -> TextLayout {
        let fontSize = Metrics.fontSize(a.size) * s
        let foreground: NSColor
        if a.filled {
            foreground = a.color.luminance > 0.65 ? NSColor.black : NSColor.white
        } else {
            foreground = a.color.nsColor
        }
        let string = NSAttributedString(string: a.text.isEmpty ? " " : a.text,
                                        attributes: [.font: roundedFont(size: fontSize), .foregroundColor: foreground])
        let measured = string.size()
        let inset = a.filled ? CGSize(width: fontSize * 0.45, height: fontSize * 0.22) : .zero
        let box = CGRect(x: a.rect.minX,
                         y: a.rect.minY,
                         width: ceil(measured.width) + inset.width * 2,
                         height: ceil(measured.height) + inset.height * 2)
        return TextLayout(box: box, string: string, inset: inset, fontSize: fontSize)
    }

    static func drawText(_ a: Annotation, s: CGFloat, in ctx: CGContext) {
        let layout = textLayout(a, s: s)
        ctx.saveGState()
        if a.filled {
            applySoftShadow(ctx, s: s)
            ctx.addPath(roundedRectPath(layout.box, radius: layout.fontSize * 0.32))
            ctx.setFillColor(a.color.cgColor)
            ctx.fillPath()
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
        } else {
            let ds = deviceScale(of: ctx)
            ctx.setShadow(offset: CGSize(width: 0, height: -1 * s * ds),
                          blur: 3 * s * ds,
                          color: CGColor(gray: 0, alpha: 0.35))
        }
        layout.string.draw(at: CGPoint(x: layout.box.minX + layout.inset.width,
                                       y: layout.box.minY + layout.inset.height))
        ctx.restoreGState()
    }

    static func drawStep(_ a: Annotation, s: CGFloat, in ctx: CGContext) {
        guard let center = a.points.first else { return }
        let d = Metrics.stepDiameter(a.size) * s
        let circle = CGRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d)

        ctx.saveGState()
        applySoftShadow(ctx, s: s)
        ctx.setFillColor(a.color.cgColor)
        ctx.fillEllipse(in: circle)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
        ctx.setLineWidth(max(d * 0.07, 1))
        ctx.strokeEllipse(in: circle.insetBy(dx: d * 0.035, dy: d * 0.035))
        ctx.restoreGState()

        let foreground: NSColor = a.color.luminance > 0.7 ? NSColor.black : NSColor.white
        let label = NSAttributedString(string: "\(a.number)",
                                       attributes: [.font: roundedFont(size: d * 0.5, weight: .heavy),
                                                    .foregroundColor: foreground])
        let size = label.size()
        label.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
    }

    static func drawFreehand(_ a: Annotation, s: CGFloat, in ctx: CGContext) {
        guard !a.points.isEmpty else { return }
        let isHighlighter = a.kind == .highlighter
        let width = (isHighlighter ? Metrics.highlighterWidth(a.size) : Metrics.lineWidth(a.size)) * s
        ctx.saveGState()
        if isHighlighter {
            ctx.setBlendMode(.multiply)
            ctx.setStrokeColor(a.color.withAlpha(0.45).cgColor)
        } else {
            ctx.setStrokeColor(a.color.cgColor)
        }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(width)
        ctx.addPath(smoothPath(a.points))
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Lisse un tracé à main levée avec des courbes passant par les milieux des segments.
    static func smoothPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count < 3 {
            for p in points.dropFirst() { path.addLine(to: p) }
            return path
        }
        for i in 1..<(points.count - 1) {
            let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: points[i])
        }
        path.addLine(to: points[points.count - 1])
        return path
    }

    static func roundedFont(size: CGFloat, weight: NSFont.Weight = .bold) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if let descriptor = base.fontDescriptor.withDesign(.rounded),
           let font = NSFont(descriptor: descriptor, size: size) {
            return font
        }
        return base
    }

    // MARK: - Géométrie pour la sélection

    static func bounds(of a: Annotation, scale s: CGFloat) -> CGRect {
        switch a.kind {
        case .text:
            return textLayout(a, s: s).box
        case .step:
            guard let c = a.points.first else { return .zero }
            let d = Metrics.stepDiameter(a.size) * s
            return CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
        case .arrow, .pen, .highlighter:
            guard let first = a.points.first else { return .zero }
            var minX = first.x, minY = first.y, maxX = first.x, maxY = first.y
            for p in a.points {
                minX = min(minX, p.x)
                minY = min(minY, p.y)
                maxX = max(maxX, p.x)
                maxY = max(maxY, p.y)
            }
            let width = a.kind == .highlighter ? Metrics.highlighterWidth(a.size) : Metrics.lineWidth(a.size) * 2
            let pad = width * s / 2
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -pad, dy: -pad)
        default:
            return a.rect.standardized
        }
    }

    /// `interior: false` ne détecte que le contour des formes vides (pour pouvoir dessiner dedans).
    static func hits(_ a: Annotation, _ p: CGPoint, tolerance tol: CGFloat, scale s: CGFloat, interior: Bool = true) -> Bool {
        switch a.kind {
        case .select:
            return false
        case .arrow:
            guard a.points.count >= 2 else { return false }
            let lw = Metrics.lineWidth(a.size) * s
            return segmentDistance(p, a.points[0], a.points[1]) <= tol + max(lw * 1.5, 6 * s)
        case .pen, .highlighter:
            guard let first = a.points.first else { return false }
            let width = (a.kind == .pen ? Metrics.lineWidth(a.size) : Metrics.highlighterWidth(a.size)) * s
            if a.points.count == 1 { return first.distance(to: p) <= tol + width / 2 }
            for i in 1..<a.points.count where segmentDistance(p, a.points[i - 1], a.points[i]) <= tol + width / 2 {
                return true
            }
            return false
        case .step:
            guard let c = a.points.first else { return false }
            return c.distance(to: p) <= Metrics.stepDiameter(a.size) * s / 2 + tol
        case .text:
            return textLayout(a, s: s).box.insetBy(dx: -tol, dy: -tol).contains(p)
        case .rectangle, .roundedRect, .ellipse, .focus, .blur, .pixelate, .redact:
            let r = a.rect.standardized
            let lw = a.kind.isRegion || a.kind == .redact ? 0 : Metrics.lineWidth(a.size) * s
            let margin = tol + lw / 2
            guard r.insetBy(dx: -margin, dy: -margin).contains(p) else { return false }
            if interior || a.kind == .redact || (a.filled && !a.kind.isRegion) { return true }
            let inner = r.insetBy(dx: margin, dy: margin)
            return inner.isNull || !inner.contains(p)
        }
    }
}

/// Coins arrondis d'une capture de fenêtre, mesurés sur l'image : ses coins sont transparents.
enum WindowCorners {
    struct Measure: Equatable {
        /// À 45° dans un coin, distance au bord (sur chaque axe) du premier pixel opaque, en pixels de l'image.
        var depth: CGFloat
        /// Rayon de l'arrondi de la fenêtre, en pixels de l'image (arc de cercle : profondeur = 0,293 × rayon).
        var radius: CGFloat { depth / 0.2929 }
    }

    private static let lock = NSLock()
    /// Dernière mesure : la même image est redessinée sans cesse pendant l'édition.
    private static var last: (image: CGImage, measure: Measure?)?

    /// nil si l'image n'a pas de coins transparents (capture de zone, d'écran, image ordinaire).
    static func measure(_ image: CGImage) -> Measure? {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return nil
        default: break
        }
        lock.lock()
        defer { lock.unlock() }
        if let last, last.image === image { return last.measure }
        let value = compute(image)
        last = (image, value)
        return value
    }

    /// Mesure faite sur les deux coins du haut : on avance en diagonale depuis le sommet jusqu'au premier pixel
    /// opaque. Pour un arc de cercle de rayon R, il se trouve à 0,293 × R du bord, sur chaque axe.
    static func compute(_ image: CGImage) -> Measure? {
        let width = image.width
        let height = image.height
        let side = min(width / 2, height / 2, 160)
        guard side >= 4 else { return nil }
        // Les deux bandes du haut, copiées dans un tampon RGBA dont on lit l'opacité.
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * side)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: side, bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            // Repère de CoreGraphics : y vers le haut. On place le haut de l'image dans le tampon.
            ctx.draw(image, in: CGRect(x: 0, y: CGFloat(side - height), width: CGFloat(width), height: CGFloat(height)))
            return true
        }
        guard drawn else { return nil }
        // Ligne 0 du tampon = première ligne de l'image.
        func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[y * bytesPerRow + x * 4 + 3] }
        // Il faut un coin transparent et un bord opaque, sinon ce n'est pas une fenêtre (image détourée, etc.).
        guard alpha(0, 0) < 26, alpha(width - 1, 0) < 26, alpha(width / 2, side / 2) > 230 else { return nil }
        func depth(fromRight: Bool) -> Int? {
            for i in 0..<side {
                let x = fromRight ? width - 1 - i : i
                if alpha(x, i) >= 128 { return i }
            }
            return nil
        }
        guard let left = depth(fromRight: false), let right = depth(fromRight: true) else { return nil }
        let d = CGFloat(max(left, right))
        guard d >= 1 else { return nil }
        return Measure(depth: d)
    }
}
