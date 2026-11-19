import AppKit
import Combine
import SwiftUI

// Recadrage à la souris : l'image d'origine entière est affichée, assombrie hors de la zone gardée,
// avec huit poignées à tirer. Le rectangle en cours de réglage vit dans `EditorDocument.cropDraft`,
// en pixels de l'image d'origine (origine en haut à gauche).

// MARK: - Calculs (sans interface)

enum CropMath {
    /// Poignées dans le sens des aiguilles d'une montre, en partant du coin haut gauche.
    enum Handle: Int, CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

        var movesLeft: Bool { self == .topLeft || self == .left || self == .bottomLeft }
        var movesRight: Bool { self == .topRight || self == .right || self == .bottomRight }
        var movesTop: Bool { self == .topLeft || self == .top || self == .topRight }
        var movesBottom: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
        var isCorner: Bool { (movesLeft || movesRight) && (movesTop || movesBottom) }
    }

    /// Plus petit côté gardé, en pixels (le même que `EditorDocument.setCrop`).
    static let minimumSide: CGFloat = 16

    /// Rectangle obtenu en tirant la poignée `handle` de `delta` pixels, sans sortir de l'image.
    /// `keepingAspect` : un coin tiré garde les proportions du rectangle de départ.
    static func resized(_ rect: CGRect, handle: Handle, by delta: CGSize, in image: CGSize,
                        keepingAspect: Bool = false, minimumSide: CGFloat = CropMath.minimumSide) -> CGRect {
        var minX = rect.minX
        var minY = rect.minY
        var maxX = rect.maxX
        var maxY = rect.maxY
        if handle.movesLeft { minX = min(max(0, rect.minX + delta.width), rect.maxX - minimumSide) }
        if handle.movesRight { maxX = max(min(image.width, rect.maxX + delta.width), rect.minX + minimumSide) }
        if handle.movesTop { minY = min(max(0, rect.minY + delta.height), rect.maxY - minimumSide) }
        if handle.movesBottom { maxY = max(min(image.height, rect.maxY + delta.height), rect.minY + minimumSide) }

        if keepingAspect, handle.isCorner, rect.width > 0, rect.height > 0 {
            let aspect = rect.width / rect.height
            // Place disponible depuis le coin qui ne bouge pas.
            let roomX = handle.movesLeft ? rect.maxX : image.width - rect.minX
            let roomY = handle.movesTop ? rect.maxY : image.height - rect.minY
            var width = maxX - minX
            var height = width / aspect
            if height > roomY {
                height = roomY
                width = height * aspect
            }
            if width > roomX {
                width = roomX
                height = width / aspect
            }
            if handle.movesLeft { minX = rect.maxX - width } else { maxX = rect.minX + width }
            if handle.movesTop { minY = rect.maxY - height } else { maxY = rect.minY + height }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Rectangle déplacé de `delta` pixels, sans sortir de l'image.
    static func moved(_ rect: CGRect, by delta: CGSize, in image: CGSize) -> CGRect {
        let x = min(max(0, rect.minX + delta.width), max(0, image.width - rect.width))
        let y = min(max(0, rect.minY + delta.height), max(0, image.height - rect.height))
        return CGRect(x: x, y: y, width: rect.width, height: rect.height)
    }

    /// Rectangle tracé entre deux points, borné à l'image, avec la taille minimale.
    static func traced(from a: CGPoint, to b: CGPoint, in image: CGSize,
                       minimumSide: CGFloat = CropMath.minimumSide) -> CGRect {
        func bounded(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max(0, p.x), image.width), y: min(max(0, p.y), image.height))
        }
        var rect = CGRect(from: bounded(a), to: bounded(b))
        if rect.width < minimumSide { rect.size.width = min(minimumSide, image.width) }
        if rect.height < minimumSide { rect.size.height = min(minimumSide, image.height) }
        return moved(rect, by: .zero, in: image)
    }

    /// Marges à retirer pour ne garder que `rect`, en pixels entiers.
    static func insets(for rect: CGRect, in image: CGSize) -> CropInsets {
        CropInsets(top: max(0, Int(rect.minY.rounded())),
                   left: max(0, Int(rect.minX.rounded())),
                   bottom: max(0, Int((image.height - rect.maxY).rounded())),
                   right: max(0, Int((image.width - rect.maxX).rounded())))
    }

    /// Centre d'une poignée sur le rectangle.
    static func position(of handle: Handle, on rect: CGRect) -> CGPoint {
        let x = handle.movesLeft ? rect.minX : (handle.movesRight ? rect.maxX : rect.midX)
        let y = handle.movesTop ? rect.minY : (handle.movesBottom ? rect.maxY : rect.midY)
        return CGPoint(x: x, y: y)
    }

    /// Poignée sous le point `point`, à `reach` près.
    static func handle(at point: CGPoint, on rect: CGRect, reach: CGFloat) -> Handle? {
        Handle.allCases.first { handle in
            let center = position(of: handle, on: rect)
            return abs(point.x - center.x) <= reach && abs(point.y - center.y) <= reach
        }
    }

    /// Rectangle de la taille voulue, centré comme `rect`, ramené dans les limites (et réduit s'il le faut,
    /// en gardant ses proportions).
    static func resizedAroundCenter(_ rect: CGRect, to size: CGSize, in bounds: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let fit = min(1, bounds.width / size.width, bounds.height / size.height)
        // `fit` garantit qu'on ne dépasse pas : arrondir au plus près ne fait pas sortir des limites (entières).
        let width = min((size.width * fit).rounded(), bounds.width)
        let height = min((size.height * fit).rounded(), bounds.height)
        let placed = CGRect(x: (rect.midX - width / 2).rounded(), y: (rect.midY - height / 2).rounded(),
                            width: width, height: height)
        return moved(placed, by: .zero, in: bounds)
    }

    /// Rectangle aux proportions `ratio` (largeur / hauteur), de même largeur si possible, centré comme `rect`.
    static func withAspect(_ rect: CGRect, ratio: CGFloat, in bounds: CGSize) -> CGRect {
        guard ratio > 0 else { return rect }
        return resizedAroundCenter(rect, to: CGSize(width: rect.width, height: rect.width / ratio), in: bounds)
    }
}

// MARK: - Vue

final class CropView: NSView {
    let doc: EditorDocument

    private var cancellables = Set<AnyCancellable>()
    /// Points de la vue par pixel de l'image.
    private var displayScale: CGFloat = 1
    private var imageOrigin = CGPoint.zero

    private enum Drag {
        case none
        case handle(CropMath.Handle, start: CGRect, origin: CGPoint)
        case move(start: CGRect, origin: CGPoint)
        case trace(origin: CGPoint)
    }
    private var drag = Drag.none

    init(doc: EditorDocument) {
        self.doc = doc
        super.init(frame: .zero)
        clipsToBounds = true
        doc.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.documentChanged() }
            .store(in: &cancellables)
    }

    private func documentChanged() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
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

    private var imageSize: CGSize { doc.sourceSize }

    private var selection: CGRect {
        get { doc.cropDraft ?? CGRect(origin: .zero, size: imageSize) }
        set { doc.cropDraft = newValue }
    }

    // MARK: Géométrie

    private func updateGeometry() {
        let size = imageSize
        guard size.width > 0, size.height > 0 else { return }
        let margin: CGFloat = 36
        let availableW = max(bounds.width - margin * 2, 40)
        let availableH = max(bounds.height - margin * 2, 40)
        let scale = min(availableW / size.width, availableH / size.height, 1 / doc.pixelScale)
        displayScale = max(scale, 0.02)
        imageOrigin = CGPoint(x: ((bounds.width - size.width * displayScale) / 2).rounded(),
                              y: ((bounds.height - size.height * displayScale) / 2).rounded())
    }

    private func viewRect(_ r: CGRect) -> CGRect {
        CGRect(x: imageOrigin.x + r.minX * displayScale, y: imageOrigin.y + r.minY * displayScale,
               width: r.width * displayScale, height: r.height * displayScale)
    }

    private func imagePoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - imageOrigin.x) / displayScale, y: (p.y - imageOrigin.y) / displayScale)
    }

    // MARK: Dessin

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        updateGeometry()
        NSColor.underPageBackgroundColor.setFill()
        bounds.fill()

        let full = viewRect(CGRect(origin: .zero, size: imageSize))
        ctx.interpolationQuality = .high
        Renderer.drawImage(doc.sourceImage, in: full, ctx: ctx)

        // Ce qui sera retiré est assombri.
        let kept = viewRect(selection)
        let veil = NSBezierPath(rect: full)
        veil.appendRect(kept)
        veil.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.55).setFill()
        veil.fill()

        // Repères aux tiers, discrets.
        NSColor.white.withAlphaComponent(0.28).setStroke()
        for index in 1...2 {
            let fraction = CGFloat(index) / 3
            let vertical = NSBezierPath()
            vertical.move(to: CGPoint(x: (kept.minX + kept.width * fraction).rounded() + 0.5, y: kept.minY))
            vertical.line(to: CGPoint(x: (kept.minX + kept.width * fraction).rounded() + 0.5, y: kept.maxY))
            vertical.lineWidth = 1
            vertical.stroke()
            let horizontal = NSBezierPath()
            horizontal.move(to: CGPoint(x: kept.minX, y: (kept.minY + kept.height * fraction).rounded() + 0.5))
            horizontal.line(to: CGPoint(x: kept.maxX, y: (kept.minY + kept.height * fraction).rounded() + 0.5))
            horizontal.lineWidth = 1
            horizontal.stroke()
        }

        // Cadre : un filet sombre sous un filet blanc, lisible sur n'importe quelle image.
        let outline = NSBezierPath(rect: kept.insetBy(dx: -0.5, dy: -0.5))
        outline.lineWidth = 3
        NSColor.black.withAlphaComponent(0.35).setStroke()
        outline.stroke()
        outline.lineWidth = 1.5
        NSColor.white.setStroke()
        outline.stroke()

        for handle in CropMath.Handle.allCases {
            let center = CropMath.position(of: handle, on: kept)
            let box = CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)
            let path = NSBezierPath(roundedRect: box, xRadius: 2.5, yRadius: 2.5)
            NSColor.white.setFill()
            path.fill()
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
    }

    // MARK: Souris

    private func handle(at point: CGPoint) -> CropMath.Handle? {
        let kept = viewRect(selection)
        return CropMath.Handle.allCases.first { handle in
            let center = CropMath.position(of: handle, on: kept)
            return abs(center.x - point.x) <= 9 && abs(center.y - point.y) <= 9
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        updateGeometry()
        let point = convert(event.locationInWindow, from: nil)
        if let handle = handle(at: point) {
            drag = .handle(handle, start: selection, origin: point)
        } else if viewRect(selection).contains(point) {
            drag = .move(start: selection, origin: point)
        } else {
            // Hors de la zone : on en trace une nouvelle.
            drag = .trace(origin: imagePoint(point))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch drag {
        case .none:
            break
        case let .handle(handle, start, origin):
            let delta = CGSize(width: (point.x - origin.x) / displayScale, height: (point.y - origin.y) / displayScale)
            selection = CropMath.resized(start, handle: handle, by: delta, in: imageSize,
                                         keepingAspect: event.modifierFlags.contains(.shift))
        case let .move(start, origin):
            let delta = CGSize(width: (point.x - origin.x) / displayScale, height: (point.y - origin.y) / displayScale)
            selection = CropMath.moved(start, by: delta, in: imageSize)
        case let .trace(origin):
            let current = imagePoint(point)
            guard abs(current.x - origin.x) * displayScale > 3 || abs(current.y - origin.y) * displayScale > 3 else { return }
            selection = CropMath.traced(from: origin, to: current, in: imageSize)
        }
    }

    override func mouseUp(with event: NSEvent) {
        drag = .none
        // Bords calés sur des pixels entiers.
        let r = selection
        let snapped = CGRect(x: r.minX.rounded(), y: r.minY.rounded(),
                             width: (r.maxX.rounded() - r.minX.rounded()), height: (r.maxY.rounded() - r.minY.rounded()))
        if snapped != r, snapped.width >= CropMath.minimumSide, snapped.height >= CropMath.minimumSide {
            selection = snapped
        }
    }

    override func resetCursorRects() {
        updateGeometry()
        addCursorRect(bounds, cursor: .crosshair)
        let kept = viewRect(selection)
        let inside = kept.intersection(bounds)
        if !inside.isNull, !inside.isEmpty { addCursorRect(inside, cursor: .openHand) }
        for handle in CropMath.Handle.allCases {
            let center = CropMath.position(of: handle, on: kept)
            let box = CGRect(x: center.x - 9, y: center.y - 9, width: 18, height: 18)
            let cursor: NSCursor
            switch handle {
            case .left, .right: cursor = .resizeLeftRight
            case .top, .bottom: cursor = .resizeUpDown
            default: cursor = .crosshair
            }
            addCursorRect(box, cursor: cursor)
        }
    }

    // MARK: Clavier

    /// Flèches : déplacer la zone de 1 pixel (10 avec Maj). Entrée et Échap sont pris par les boutons de la barre.
    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 123: selection = CropMath.moved(selection, by: CGSize(width: -step, height: 0), in: imageSize)
        case 124: selection = CropMath.moved(selection, by: CGSize(width: step, height: 0), in: imageSize)
        case 125: selection = CropMath.moved(selection, by: CGSize(width: 0, height: step), in: imageSize)
        case 126: selection = CropMath.moved(selection, by: CGSize(width: 0, height: -step), in: imageSize)
        default: super.keyDown(with: event)
        }
    }
}

// MARK: - Dans l'éditeur

struct CropRepresentable: NSViewRepresentable {
    let doc: EditorDocument

    func makeNSView(context: Context) -> CropView {
        CropView(doc: doc)
    }

    func updateNSView(_ nsView: CropView, context: Context) {
        nsView.needsDisplay = true
    }
}

/// Remplace la zone de dessin (ou la lecture) le temps de régler le recadrage.
struct CropStage: View {
    @ObservedObject var doc: EditorDocument

    var body: some View {
        VStack(spacing: 0) {
            CropRepresentable(doc: doc)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            Divider()
            HStack(spacing: 12) {
                if let draft = doc.cropDraft {
                    Text("\(Int(draft.width.rounded())) × \(Int(draft.height.rounded())) px")
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                }
                Text("Tire les poignées, déplace la zone, ou trace-en une nouvelle. Maj : garder les proportions.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button("Tout garder") {
                    doc.cropDraft = CGRect(origin: .zero, size: doc.sourceSize)
                }
                .help("Revenir à l'image entière")
                Button("Annuler", role: .cancel) { doc.cancelCropping() }
                    .keyboardShortcut(.cancelAction)
                Button("Recadrer") { doc.applyCropDraft() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
        }
    }
}
