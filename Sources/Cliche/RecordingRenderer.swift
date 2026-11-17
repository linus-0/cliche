import AppKit
import CoreImage

/// Image d'un curseur prête à être composée.
struct CursorImage {
    /// Origine en (0, 0).
    let image: CIImage
    /// Taille à l'écran, en points.
    let pointSize: CGSize
    /// Point actif, en points depuis le coin haut gauche.
    let hotspot: CGPoint
}

enum CursorImageLibrary {
    /// Formes vues pendant l'enregistrement. Quand une forme correspond à un curseur standard de macOS,
    /// on reprend l'image du système en haute définition : un curseur agrandi reste net.
    static func images(for track: CursorTrack) -> [Int: CursorImage] {
        var result: [Int: CursorImage] = [:]
        for shape in track.shapes {
            let size = CGSize(width: shape.width, height: shape.height)
            let hotspot = CGPoint(x: shape.hotspotX, y: shape.hotspotY)
            guard size.width > 0, size.height > 0 else { continue }
            if let standard = standardCursor(size: size, hotspot: hotspot), let image = render(standard.image, size: size) {
                result[shape.id] = CursorImage(image: image, pointSize: size, hotspot: hotspot)
            } else if let image = CIImage(data: shape.png) {
                let moved = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
                result[shape.id] = CursorImage(image: moved, pointSize: size, hotspot: hotspot)
            }
        }
        return result
    }

    private static func standardCursor(size: CGSize, hotspot: CGPoint) -> NSCursor? {
        let candidates: [NSCursor] = [.arrow, .pointingHand, .iBeam, .crosshair, .openHand, .closedHand,
                                      .resizeLeftRight, .resizeUpDown, .operationNotAllowed, .contextualMenu]
        return candidates.first { cursor in
            abs(cursor.image.size.width - size.width) < 0.5 && abs(cursor.image.size.height - size.height) < 0.5
                && abs(cursor.hotSpot.x - hotspot.x) < 0.5 && abs(cursor.hotSpot.y - hotspot.y) < 0.5
        }
    }

    /// Dessine l'image à 6 pixels par point.
    private static func render(_ image: NSImage, size: CGSize) -> CIImage? {
        let scale: CGFloat = 6
        let width = Int((size.width * scale).rounded(.up))
        let height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)),
                   from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage().map { CIImage(cgImage: $0) }
    }

    /// Flèche dessinée par Cliché, utilisée quand la forme du curseur n'a pas pu être relevée.
    static let arrow: CursorImage = {
        let size = CGSize(width: 18, height: 26)
        let scale: CGFloat = 8
        let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Repère : points, origine en haut à gauche.
        ctx.translateBy(x: 0, y: size.height * scale)
        ctx.scaleBy(x: scale, y: -scale)
        let tip = CGPoint(x: 3, y: 2.5)
        let outline: [CGPoint] = [
            CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 16.6), CGPoint(x: 3.9, y: 13.0), CGPoint(x: 6.7, y: 19.5),
            CGPoint(x: 9.2, y: 18.4), CGPoint(x: 6.5, y: 12.1), CGPoint(x: 11.8, y: 12.1)
        ]
        let path = CGMutablePath()
        path.addLines(between: outline.map { CGPoint(x: $0.x + tip.x, y: $0.y + tip.y) })
        path.closeSubpath()
        ctx.setShadow(offset: CGSize(width: 0, height: -1 * scale), blur: 2 * scale,
                      color: CGColor(gray: 0, alpha: 0.35))
        ctx.addPath(path)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        ctx.setLineWidth(2.2)
        ctx.setLineJoin(.round)
        ctx.drawPath(using: .fillStroke)
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(path)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fillPath()
        return CursorImage(image: CIImage(cgImage: ctx.makeImage()!), pointSize: size, hotspot: tip)
    }()
}

/// Tout ce qui change d'une image à l'autre dans un enregistrement : cadrage (zooms) et curseur.
/// Caméra et curseur travaillent en positions normalisées dans la zone VISIBLE (après recadrage).
struct RecordingMotion {
    let timeline: ClipTimeline
    let camera: CameraPath
    let cursor: CursorPath
    let cursorSettings: CursorSettings
    let motionBlur: Double
    let shapes: [Int: CursorImage]
    /// Pixels de la vidéo source par point d'écran.
    let pointScale: CGFloat
    let fps: Double

    /// - Parameters:
    ///   - crop: zone gardée de la vidéo, en pixels (origine en haut à gauche).
    ///   - sourceSize: taille de la vidéo, en pixels.
    static func make(edit: RecordingEdit, track: CursorTrack, duration: Double, info: RecordingInfo,
                     crop: CGRect, sourceSize: CGSize, shapes: [Int: CursorImage]) -> RecordingMotion {
        // Passage des positions « image entière » aux positions « zone visible ».
        let kx = sourceSize.width / max(crop.width, 1)
        let ky = sourceSize.height / max(crop.height, 1)
        let ox = crop.minX / max(sourceSize.width, 1)
        let oy = crop.minY / max(sourceSize.height, 1)
        var visible = track
        visible.samples = track.samples.map { CursorSample(t: $0.t, x: ($0.x - ox) * kx, y: ($0.y - oy) * ky) }
        visible.clicks = track.clicks.map { CursorClick(t: $0.t, x: ($0.x - ox) * kx, y: ($0.y - oy) * ky, button: $0.button) }
        let segments = edit.segments.map { segment -> ZoomSegment in
            var moved = segment
            moved.centerX = min(max((segment.centerX - ox) * kx, 0), 1)
            moved.centerY = min(max((segment.centerY - oy) * ky, 0), 1)
            return moved
        }

        let cursor = CursorPath(track: visible, settings: edit.cursor, duration: duration)
        let camera = CameraPath(segments: segments, cursor: cursor.isEmpty ? nil : cursor,
                                settings: edit.zoom, duration: duration)
        return RecordingMotion(timeline: ClipTimeline(clips: edit.clips),
                               camera: camera,
                               cursor: cursor,
                               cursorSettings: edit.cursor,
                               motionBlur: edit.zoom.enabled ? edit.zoom.motionBlur : 0,
                               shapes: shapes,
                               pointScale: CGFloat(max(info.scale, 0.1)),
                               fps: Double(max(info.fps, 1)))
    }

    /// Ajoute le flou de mouvement, les ondes de clic et le curseur sur l'image déjà cadrée.
    /// - Parameters:
    ///   - frame: la vidéo, déjà rognée au `viewport` et placée dans `rect`.
    ///   - rect: position de la vidéo dans la composition (repère Core Image, origine en bas à gauche).
    ///   - viewport: partie visible à cet instant, normalisée dans la zone visible.
    ///   - pointSize: pixels de la composition par point d'écran, zoom compris.
    func decorate(_ frame: CIImage, at t: Double, viewport: CGRect, rect: CGRect, pointSize: CGFloat) -> CIImage {
        var result = frame

        if motionBlur > 0.01 {
            let v = camera.velocity(at: t)
            let dx = v.dx / max(viewport.width, 0.0001) * rect.width
            let dy = v.dy / max(viewport.height, 0.0001) * rect.height
            let pan = (dx * dx + dy * dy).squareRoot() / fps * 0.5 * motionBlur
            if pan > 0.75 {
                result = result.clampedToExtent().applyingFilter("CIMotionBlur", parameters: [
                    kCIInputRadiusKey: min(pan, 60),
                    kCIInputAngleKey: atan2(-dy, dx)
                ]).cropped(to: rect)
            }
            let zoom = abs(v.zoom) / fps * rect.width * 0.25 * motionBlur
            if zoom > 0.75 {
                result = result.clampedToExtent().applyingFilter("CIZoomBlur", parameters: [
                    kCIInputCenterKey: CIVector(x: rect.midX, y: rect.midY),
                    "inputAmount": min(zoom, 30)
                ]).cropped(to: rect)
            }
        }

        guard cursorSettings.visible, !cursor.isEmpty else { return result }

        /// Position normalisée (zone visible) → point de la composition.
        func place(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: rect.minX + (x - viewport.minX) / viewport.width * rect.width,
                    y: rect.maxY - (y - viewport.minY) / viewport.height * rect.height)
        }

        for pulse in cursor.pulses(at: t) {
            let center = place(pulse.x, pulse.y)
            let radius = (10 + 26 * pulse.progress) * pointSize * cursorSettings.clickEffectSize
            let alpha = (1 - pulse.progress) * 0.38
            let disc = CIFilter(name: "CIRadialGradient", parameters: [
                kCIInputCenterKey: CIVector(x: center.x, y: center.y),
                "inputRadius0": radius * 0.82,
                "inputRadius1": radius,
                "inputColor0": CIColor(red: 0.45, green: 0.45, blue: 0.45, alpha: alpha),
                "inputColor1": CIColor(red: 0.45, green: 0.45, blue: 0.45, alpha: 0)
            ])?.outputImage
            if let disc {
                result = disc.cropped(to: rect).composited(over: result)
            }
        }

        let opacity = cursor.opacity(at: t)
        guard opacity > 0.01, let position = cursor.position(at: t) else { return result }
        let shape = cursor.shapeID(at: t).flatMap { shapes[$0] } ?? CursorImageLibrary.arrow
        let k = pointSize * CGFloat(cursorSettings.size * cursor.pressScale(at: t))
        let point = place(position.x, position.y)
        let extent = shape.image.extent
        var image = shape.image
            .transformed(by: CGAffineTransform(scaleX: shape.pointSize.width * k / extent.width,
                                               y: shape.pointSize.height * k / extent.height))
            .transformed(by: CGAffineTransform(translationX: point.x - shape.hotspot.x * k,
                                               y: point.y - (shape.pointSize.height - shape.hotspot.y) * k))
        if opacity < 0.99 {
            image = image.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: opacity)
            ])
        }
        return image.cropped(to: rect).composited(over: result)
    }
}
