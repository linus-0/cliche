import AppKit
import AVFoundation
import AVKit
import CoreImage
import UniformTypeIdentifiers

/// Tout ce qu'il faut pour composer une image de la vidéo, calculé une fois sur le fil principal.
/// Les calques fixes (fond, ombre, annotations, masques) sont pré-rendus ; à chaque image,
/// Core Image recadre la vidéo, la place dans le cadre arrondi et superpose les annotations.
struct VideoRenderPlan {
    /// Pastille de la webcam : où la poser, et les calques préparés pour elle.
    struct CameraOverlay {
        /// Position dans la composition, repère Core Image (origine en bas à gauche).
        let rect: CGRect
        /// Forme de la pastille, en blanc sur noir.
        let mask: CIImage
        /// Ombre portée, dessinée sous l'image de la caméra.
        let shadow: CIImage
        /// Liseré, dessiné par-dessus.
        let ring: CIImage
        let mirrored: Bool
        /// Orientation à appliquer aux images brutes de la caméra.
        let orientation: CGImagePropertyOrientation?
    }

    /// Un calque visible pendant un passage de la vidéo (instants de la vidéo d'origine ; nil : sans limite).
    struct TimedLayer {
        let image: CIImage
        var start: Double?
        var end: Double?

        func isVisible(at time: Double) -> Bool {
            if let start, time < start { return false }
            if let end, time >= end { return false }
            return true
        }
    }

    /// Zone floutée ou pixellisée : son masque, sa force (rayon du flou ou côté des carreaux, en pixels
    /// de la composition), et le passage pendant lequel elle s'applique.
    struct RegionLayer {
        let mask: CIImage
        let strength: CGFloat
        var start: Double?
        var end: Double?

        func isVisible(at time: Double) -> Bool {
            if let start, time < start { return false }
            if let end, time >= end { return false }
            return true
        }
    }

    let renderSize: CGSize
    /// Zone gardée de la vidéo, en pixels de l'image orientée (origine en haut à gauche).
    let crop: CGRect
    /// Position de la vidéo dans la composition, repère Core Image (origine en bas à gauche).
    let imageRectCI: CGRect
    let underlay: CIImage
    /// Ce qui se pose par-dessus la vidéo, de bas en haut : l'assombrissement du focus, puis les annotations.
    let overlays: [TimedLayer]
    let roundMask: CIImage
    /// Zones floutées et pixellisées. Celles qui valent pour toute la vidéo sont regroupées par force.
    let blurs: [RegionLayer]
    let pixels: [RegionLayer]
    /// Vidéo sans montage (ni coupes ni vitesses) : instant de la vidéo d'origine où commence la vidéo exportée.
    let sourceStart: Double
    let orientation: CGImagePropertyOrientation?
    let orientedSize: CGSize
    /// Zooms et curseur d'un enregistrement d'écran (nil pour une vidéo importée).
    let motion: RecordingMotion?
    /// Pastille de la webcam (nil : pas de caméra, ou pastille masquée).
    let camera: CameraOverlay?

    /// - Parameter maxSize: (grand côté, petit côté) maximum de la vidéo exportée.
    static func make(_ doc: EditorDocument, maxSize: (CGFloat, CGFloat)) -> VideoRenderPlan? {
        guard let video = doc.video else { return nil }
        let layout = doc.layout()
        let longSide = max(layout.size.width, layout.size.height)
        let shortSide = min(layout.size.width, layout.size.height)
        let k = min(1, maxSize.0 / longSide, maxSize.1 / shortSide)
        // Les encodeurs vidéo exigent des dimensions paires.
        let outW = max(2, Int(layout.size.width * k / 2) * 2)
        let outH = max(2, Int(layout.size.height * k / 2) * 2)
        let sx = CGFloat(outW) / layout.size.width
        let sy = CGFloat(outH) / layout.size.height

        /// Dessine un calque. `box` : la partie de la composition à préparer, en pixels de mise en page
        /// (origine en haut à gauche) ; nil : tout. `detail` : finesse du dessin (2 = deux fois plus de
        /// pixels que la composition, pour un calque qui sera agrandi pendant un zoom).
        func layer(in box: CGRect? = nil, detail: CGFloat = 1, _ draw: (CGContext) -> Void) -> CIImage? {
            let kx = sx * detail
            let ky = sy * detail
            let area = (box ?? CGRect(origin: .zero, size: layout.size)).intersection(CGRect(origin: .zero, size: layout.size))
            guard !area.isNull, area.width > 0, area.height > 0 else { return nil }
            // Bords du calque, en pixels entiers du dessin (à un millième près, pour ne pas ajouter une
            // rangée de pixels à cause d'une erreur d'arrondi).
            let left = (area.minX * kx + 0.001).rounded(.down)
            let top = (area.minY * ky + 0.001).rounded(.down)
            let width = Int((area.maxX * kx - 0.001).rounded(.up) - left)
            let height = Int((area.maxY * ky - 0.001).rounded(.up) - top)
            guard width > 0, height > 0,
                  let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            ctx.translateBy(x: -left, y: -top)
            ctx.scaleBy(x: kx, y: ky)
            ctx.interpolationQuality = .high
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            draw(ctx)
            NSGraphicsContext.restoreGraphicsState()
            guard let image = ctx.makeImage() else { return nil }
            // Remis à l'échelle et à sa place dans la composition (repère Core Image : origine en bas à gauche).
            return CIImage(cgImage: image)
                .transformed(by: CGAffineTransform(scaleX: 1 / detail, y: 1 / detail))
                .transformed(by: CGAffineTransform(translationX: left / detail,
                                                   y: CGFloat(outH) - (top + CGFloat(height)) / detail))
        }

        guard let underlay = layer({ Renderer.drawVideoUnderlay(doc, layout: layout, in: $0) }),
              let roundMask = layer({ Renderer.drawMask(doc, layout: layout, in: $0) }) else { return nil }

        let r = layout.imageRect
        let rectCI = CGRect(x: r.minX * sx,
                            y: CGFloat(outH) - r.maxY * sy,
                            width: r.width * sx,
                            height: r.height * sy)
        let crop = doc.cropRect
        let frameScale = rectCI.width / max(crop.width, 1)
        let annotations = doc.annotations
        let s = doc.pixelScale

        // Pendant un zoom, les annotations grossissent avec l'image : on les prépare plus finement pour
        // qu'elles restent nettes (dans la limite d'une douzaine de millions de pixels par calque).
        var detail: CGFloat = 1
        if let edit = doc.recording?.edit, edit.zoom.enabled, let strongest = edit.segments.map(\.scale).max(), strongest > 1.05 {
            let room = (12_000_000 / CGFloat(outW * outH)).squareRoot()
            detail = max(1, min(CGFloat(strongest), 2, room))
        }

        // Par-dessus la vidéo, de bas en haut : l'assombrissement du focus, puis les annotations.
        var overlays: [TimedLayer] = []
        let focus = annotations.filter { $0.kind == .focus && $0.rect.width != 0 && $0.rect.height != 0 }
        for epoch in Annotation.epochs(of: focus) {
            if let image = layer({ Renderer.drawVideoFocus(epoch.visible, doc: doc, layout: layout, in: $0) }) {
                overlays.append(TimedLayer(image: image, start: epoch.start, end: epoch.end))
            }
        }
        // Les annotations visibles pendant toute la vidéo sont dessinées ensemble ; celles qui ne valent que
        // pour un passage ont chacune leur calque, à leur place dans la pile.
        var run: [Annotation] = []
        func flushRun() {
            guard !run.isEmpty else { return }
            if let image = layer(detail: detail, { Renderer.drawVideoAnnotations(run, doc: doc, layout: layout, in: $0) }) {
                overlays.append(TimedLayer(image: image, start: nil, end: nil))
            }
            run = []
        }
        for annotation in annotations where !annotation.kind.isRegion {
            guard annotation.isTimed else {
                run.append(annotation)
                continue
            }
            flushRun()
            // Seulement la partie de l'image qu'elle occupe (avec de la marge pour son ombre).
            let box = Renderer.bounds(of: annotation, scale: s)
                .offsetBy(dx: r.minX, dy: r.minY)
                .insetBy(dx: -40 * s, dy: -40 * s)
            if let image = layer(in: box, detail: detail, { Renderer.drawVideoAnnotations([annotation], doc: doc, layout: layout, in: $0) }) {
                overlays.append(TimedLayer(image: image, start: annotation.start, end: annotation.end))
            }
        }
        flushRun()

        /// Zones floutées ou pixellisées : un masque par force (S, M, L, XL) pour celles qui valent pour toute
        /// la vidéo, un masque chacune pour celles qui ne valent que pour un passage.
        func regions(_ kind: Tool, strength: (Int) -> CGFloat) -> [RegionLayer] {
            let matching = annotations.filter { $0.kind == kind }
            var result: [RegionLayer] = []
            let levels = Set(matching.filter { !$0.isTimed }.map { Metrics.level($0.size) }).sorted()
            for level in levels {
                let mask = layer { Renderer.drawMask(doc, layout: layout, in: $0) {
                    $0.kind == kind && !$0.isTimed && Metrics.level($0.size) == level
                } }
                if let mask { result.append(RegionLayer(mask: mask, strength: strength(level), start: nil, end: nil)) }
            }
            for annotation in matching where annotation.isTimed {
                let mask = layer { Renderer.drawMask(doc, layout: layout, in: $0) { $0.id == annotation.id } }
                if let mask {
                    result.append(RegionLayer(mask: mask, strength: strength(Metrics.level(annotation.size)),
                                              start: annotation.start, end: annotation.end))
                }
            }
            return result
        }
        let blurs = regions(.blur) { Metrics.blurRadius($0) * s * frameScale }
        let pixels = regions(.pixelate) { max(2, Metrics.pixelSize($0) * s * frameScale) }
        var motion: RecordingMotion?
        if let state = doc.recording, let info = doc.recordingInfo {
            motion = RecordingMotion.make(edit: state.edit, track: state.track, duration: state.duration, info: info,
                                          crop: crop, sourceSize: video.orientedSize, shapes: doc.cursorImages)
        }

        // Pastille de la webcam : dans un coin de la vidéo, un peu en retrait du bord.
        var camera: CameraOverlay?
        if let source = doc.camera, let settings = doc.recording?.edit.camera, settings.visible {
            let box = CameraSettings.box(settings, in: r)
            let side = box.width
            let shape = settings.shape == .circle ? CGPath(ellipseIn: box, transform: nil)
                                                  : roundedRectPath(box, radius: side * 0.22)
            let mask = layer { ctx in
                ctx.setFillColor(CGColor(gray: 0, alpha: 1))
                ctx.fill(CGRect(origin: .zero, size: layout.size))
                ctx.addPath(shape)
                ctx.setFillColor(CGColor(gray: 1, alpha: 1))
                ctx.fillPath()
            }
            let shadow = layer { ctx in
                let ds = deviceScale(of: ctx)
                ctx.setShadow(offset: CGSize(width: 0, height: -side * 0.03 * ds), blur: side * 0.09 * ds,
                              color: CGColor(gray: 0, alpha: 0.45))
                ctx.addPath(shape)
                ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
                ctx.fillPath()
            }
            let ring = layer { ctx in
                ctx.addPath(shape)
                ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
                ctx.setLineWidth(max(side * 0.018, 1.5 / max(sx, 0.01)))
                ctx.strokePath()
            }
            if let mask, let shadow, let ring {
                camera = CameraOverlay(rect: CGRect(x: box.minX * sx, y: CGFloat(outH) - box.maxY * sy,
                                                    width: box.width * sx, height: box.height * sy),
                                       mask: mask, shadow: shadow, ring: ring,
                                       mirrored: settings.mirrored, orientation: source.orientation)
            }
        }

        return VideoRenderPlan(renderSize: CGSize(width: outW, height: outH),
                               crop: crop,
                               imageRectCI: rectCI,
                               underlay: underlay,
                               overlays: overlays,
                               roundMask: roundMask,
                               blurs: blurs,
                               pixels: pixels,
                               sourceStart: doc.recording == nil ? max(0, min(doc.trimStart, video.duration)) : 0,
                               orientation: video.orientation,
                               orientedSize: video.orientedSize,
                               motion: motion,
                               camera: camera)
    }

    /// Compose une image de la vidéo.
    /// - Parameters:
    ///   - source: image de la vidéo telle que le fichier la contient (pas encore tournée), sauf si
    ///     `sourceIsOriented` est vrai.
    ///   - cameraFrame: image de la webcam au même instant, s'il y en a une.
    ///   - outputTime: instant dans la vidéo montée (sert aux zooms et au curseur d'un enregistrement).
    func compose(_ source: CIImage, camera cameraFrame: CIImage? = nil, at outputTime: Double = 0,
                 sourceIsOriented: Bool = false) -> CIImage {
        var src = source
        if !sourceIsOriented, let orientation {
            src = src.oriented(orientation)
        }
        src = src.transformed(by: CGAffineTransform(translationX: -src.extent.minX, y: -src.extent.minY))

        // Zone de la vidéo affichée à cet instant : tout le recadrage, ou une partie pendant un zoom.
        var region = crop
        var sourceTime = sourceStart + outputTime
        var viewport = CGRect(x: 0, y: 0, width: 1, height: 1)
        if let motion {
            sourceTime = motion.timeline.sourceTime(output: outputTime)
            viewport = motion.camera.state(at: sourceTime).viewport
            region = CGRect(x: crop.minX + viewport.minX * crop.width,
                            y: crop.minY + viewport.minY * crop.height,
                            width: max(viewport.width * crop.width, 1),
                            height: max(viewport.height * crop.height, 1))
        }

        let srcH = src.extent.height
        let cropCI = CGRect(x: region.minX, y: srcH - region.maxY, width: region.width, height: region.height)
        var frame = src.cropped(to: cropCI)
            .transformed(by: CGAffineTransform(translationX: -cropCI.minX, y: -cropCI.minY))
        frame = frame
            .transformed(by: CGAffineTransform(scaleX: imageRectCI.width / region.width, y: imageRectCI.height / region.height))
            .transformed(by: CGAffineTransform(translationX: imageRectCI.minX, y: imageRectCI.minY))
        if let motion {
            frame = motion.decorate(frame, at: sourceTime, viewport: viewport, rect: imageRectCI,
                                    pointSize: motion.pointScale * imageRectCI.width / region.width)
        }

        // Les annotations sont attachées à ce que montre la vidéo : pendant un zoom, elles grossissent et
        // se déplacent avec l'image (un flou reste sur ce qu'il cache, une flèche sur ce qu'elle montre).
        // `toZoom` envoie la partie de la vidéo visible à cet instant sur toute la place de la vidéo.
        let isZoomed = viewport.width < 0.999 || viewport.height < 0.999
        var toZoom = CGAffineTransform.identity
        var magnification: CGFloat = 1
        if isZoomed {
            let visible = CGRect(x: imageRectCI.minX + viewport.minX * imageRectCI.width,
                                 y: imageRectCI.minY + (1 - viewport.maxY) * imageRectCI.height,
                                 width: max(viewport.width * imageRectCI.width, 1),
                                 height: max(viewport.height * imageRectCI.height, 1))
            magnification = imageRectCI.width / visible.width
            toZoom = CGAffineTransform(translationX: -visible.minX, y: -visible.minY)
                .concatenating(CGAffineTransform(scaleX: imageRectCI.width / visible.width,
                                                 y: imageRectCI.height / visible.height))
                .concatenating(CGAffineTransform(translationX: imageRectCI.minX, y: imageRectCI.minY))
        }
        /// Un calque préparé pour la vidéo entière, mis à la place qu'il occupe à cet instant.
        func placed(_ layer: CIImage) -> CIImage {
            isZoomed ? layer.transformed(by: toZoom).cropped(to: imageRectCI) : layer
        }

        // Les zones masquées partent toutes de l'image d'origine : deux zones qui se recouvrent
        // ne se floutent pas l'une l'autre.
        let original = frame
        for blur in blurs where blur.isVisible(at: sourceTime) {
            let blurred = original.clampedToExtent().applyingGaussianBlur(sigma: blur.strength * magnification)
                .cropped(to: imageRectCI)
            frame = blurred.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: frame,
                kCIInputMaskImageKey: placed(blur.mask)
            ]).cropped(to: imageRectCI)
        }
        for pixel in pixels where pixel.isVisible(at: sourceTime) {
            let pixelated = original.clampedToExtent().applyingFilter("CIPixellate", parameters: [
                kCIInputScaleKey: pixel.strength * magnification,
                kCIInputCenterKey: CIVector(x: imageRectCI.minX, y: imageRectCI.maxY)
            ]).cropped(to: imageRectCI)
            frame = pixelated.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: frame,
                kCIInputMaskImageKey: placed(pixel.mask)
            ]).cropped(to: imageRectCI)
        }

        var result = frame.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: underlay,
            kCIInputMaskImageKey: roundMask
        ])
        for overlay in overlays where overlay.isVisible(at: sourceTime) {
            result = placed(overlay.image).composited(over: result)
        }
        if let camera, let cameraFrame {
            result = Self.addCamera(cameraFrame, with: camera, over: result)
        }
        return result.cropped(to: CGRect(origin: .zero, size: renderSize))
    }

    /// Pose l'image de la webcam dans sa pastille : elle la remplit (recadrage centré), avec son ombre et son liseré.
    private static func addCamera(_ frame: CIImage, with camera: CameraOverlay, over background: CIImage) -> CIImage {
        var image = frame
        if let orientation = camera.orientation { image = image.oriented(orientation) }
        if camera.mirrored { image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1)) }
        guard image.extent.width > 0, image.extent.height > 0, !image.extent.isInfinite else { return background }
        let scale = max(camera.rect.width / image.extent.width, camera.rect.height / image.extent.height)
        image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        image = image
            .transformed(by: CGAffineTransform(translationX: camera.rect.midX - image.extent.midX,
                                               y: camera.rect.midY - image.extent.midY))
            .cropped(to: camera.rect)
        let shaped = image.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: camera.shadow.composited(over: background),
            kCIInputMaskImageKey: camera.mask
        ])
        return camera.ring.composited(over: shaped)
    }
}

extension CameraSettings {
    /// Marge entre la pastille et le bord de la vidéo, en fraction du petit côté de la vidéo.
    static let margin = 0.035
    static let sizeRange = 0.12...0.45

    /// Carré de la pastille dans le rectangle de la vidéo `rect` (origine en haut à gauche).
    static func box(_ settings: CameraSettings, in rect: CGRect) -> CGRect {
        let shortest = min(rect.width, rect.height)
        let side = CGFloat(min(max(settings.size, sizeRange.lowerBound), sizeRange.upperBound)) * shortest
        let margin = CGFloat(Self.margin) * shortest
        return CGRect(x: settings.corner.isLeft ? rect.minX + margin : rect.maxX - margin - side,
                      y: settings.corner.isTop ? rect.minY + margin : rect.maxY - margin - side,
                      width: side, height: side)
    }
}

enum VideoCodec: Int {
    case h264 = 0
    case hevc = 1

    var preset: String {
        self == .h264 ? AVAssetExportPresetHighestQuality : AVAssetExportPresetHEVCHighestQuality
    }
}

// MARK: - Composition image par image

#if compiler(>=6.0)
/// Réglages des images échangées avec AVFoundation (le type attendu dépend de la version du kit de développement).
typealias PixelBufferAttributes = [String: any Sendable]
#else
typealias PixelBufferAttributes = [String: Any]
#endif

/// Consigne donnée au moteur de rendu pour toute la durée de la vidéo : les pistes dont il lui faut
/// les images (l'écran, et la webcam s'il y en a une) et le plan de rendu.
final class RenderInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing: Bool = false
    let containsTweening: Bool = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

    let plan: VideoRenderPlan
    let screenTrackID: CMPersistentTrackID
    let cameraTrackID: CMPersistentTrackID?

    init(timeRange: CMTimeRange, plan: VideoRenderPlan, screenTrackID: CMPersistentTrackID,
         cameraTrackID: CMPersistentTrackID?) {
        self.timeRange = timeRange
        self.plan = plan
        self.screenTrackID = screenTrackID
        self.cameraTrackID = cameraTrackID
        var tracks = [NSNumber(value: screenTrackID) as NSValue]
        if let cameraTrackID { tracks.append(NSNumber(value: cameraTrackID) as NSValue) }
        requiredSourceTrackIDs = tracks
    }
}

/// Moteur de rendu : pour chaque image de la vidéo montée, il reçoit l'image de l'écran (et celle de
/// la webcam) et rend la composition décrite par le plan. Le même moteur sert à la lecture dans
/// l'éditeur, à l'export MP4 et au GIF : ce qu'on voit est ce qu'on exporte.
final class RenderCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    /// Les images composées sont écrites en Rec. 709, l'espace de couleurs annoncé pour la vidéo.
    /// On prend celui que le système associe lui-même à une image vidéo marquée Rec. 709 : c'est avec
    /// lui que la vidéo exportée sera relue, les couleurs font donc l'aller-retour sans changer.
    /// (`CGColorSpace.itur_709` n'a pas la même courbe : les couleurs ressortiraient trop claires.)
    static let outputSpace: CGColorSpace = {
        let attachments = [
            kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
            kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ] as CFDictionary
        return CVImageBufferCreateColorSpaceFromAttachments(attachments)?.takeRetainedValue()
            ?? CGColorSpace(name: CGColorSpace.itur_709)
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
    }()
    private static let context = CIContext(options: [.cacheIntermediates: false])

    private static let pixelBufferAttributes: PixelBufferAttributes = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey as String: true
    ]

    var sourcePixelBufferAttributes: PixelBufferAttributes? { Self.pixelBufferAttributes }
    var requiredPixelBufferAttributesForRenderContext: PixelBufferAttributes { Self.pixelBufferAttributes }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? RenderInstruction,
              let screen = request.sourceFrame(byTrackID: instruction.screenTrackID),
              let output = request.renderContext.newPixelBuffer() else {
            request.finish(with: VideoError.compositionFailed)
            return
        }
        let plan = instruction.plan
        var camera: CIImage?
        if let id = instruction.cameraTrackID, let frame = request.sourceFrame(byTrackID: id) {
            camera = CIImage(cvPixelBuffer: frame)
        }
        var image = plan.compose(CIImage(cvPixelBuffer: screen), camera: camera, at: request.compositionTime.seconds)

        // En principe l'image demandée a la taille du plan ; sinon (aperçu réduit) on met à l'échelle.
        let width = CGFloat(CVPixelBufferGetWidth(output))
        let height = CGFloat(CVPixelBufferGetHeight(output))
        if abs(width - plan.renderSize.width) > 0.5 || abs(height - plan.renderSize.height) > 0.5 {
            image = image.transformed(by: CGAffineTransform(scaleX: width / plan.renderSize.width,
                                                            y: height / plan.renderSize.height))
        }
        Self.context.render(image, to: output, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                            colorSpace: Self.outputSpace)
        request.finish(withComposedVideoFrame: output)
    }

    func cancelAllPendingVideoCompositionRequests() {}
}

/// Vidéo montée, prête à être lue ou exportée.
struct RenderComposition {
    let composition: AVMutableComposition
    let videoComposition: AVMutableVideoComposition
    /// Volume de chaque piste son (nil : pas de son).
    let audioMix: AVAudioMix?
    /// Ce qui oblige à reprendre la lecture depuis une nouvelle vidéo quand ça change.
    let structure: Structure

    struct Structure: Equatable {
        var clips: [Clip] = []
        var renderSize = CGSize.zero
        var hasCamera = false
        /// Genre de chaque bande son du montage (`AudioTrackKind`), dans l'ordre des pistes.
        var audio: [String] = []

        var audioTracks: Int { audio.count }
    }
}

enum VideoRenderer {
    static let exportMaxSize: (CGFloat, CGFloat) = (3840, 2160)
    static let previewMaxSize: (CGFloat, CGFloat) = (1920, 1200)

    /// Vidéo découpée (début / fin, passages, vitesses, son, webcam) + composition image par image.
    static func makeComposition(_ doc: EditorDocument, maxSize: (CGFloat, CGFloat)) throws -> RenderComposition {
        guard let video = doc.video, let plan = VideoRenderPlan.make(doc, maxSize: maxSize) else {
            throw VideoError.compositionFailed
        }
        // Passages gardés : un seul (début → fin) pour une vidéo importée, ceux du montage pour un enregistrement.
        var clips: [Clip]
        if let state = doc.recording {
            clips = state.edit.clips
        } else {
            let start = max(0, min(doc.trimStart, video.duration))
            clips = [Clip(start: start, end: max(start + 0.05, min(doc.trimEnd, video.duration)))]
        }
        clips = clips.filter { $0.end - $0.start > 0.01 }
        guard !clips.isEmpty else { throw VideoError.compositionFailed }

        let composition = AVMutableComposition()
        // L'orientation de la vidéo (téléphone tenu debout…) est appliquée par le moteur de rendu.
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw VideoError.compositionFailed
        }

        // Webcam : une deuxième piste vidéo, que le moteur de rendu pose en pastille.
        var cameraTrack: AVMutableCompositionTrack?
        if plan.camera != nil, doc.camera != nil {
            cameraTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        }
        let cameraOffset = CMTime(seconds: doc.recordingInfo?.cameraOffset ?? 0, preferredTimescale: 600)

        // Son : une piste par bande son, sauf celles dont le volume est à zéro.
        var audioTracks: [(source: Soundtrack, track: AVMutableCompositionTrack, volume: Double)] = []
        if !doc.muted {
            for soundtrack in doc.soundtracks {
                let volume = doc.audioVolume(for: soundtrack)
                guard volume > 0.001,
                      let track = composition.addMutableTrack(withMediaType: .audio,
                                                              preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                audioTracks.append((soundtrack, track, volume))
            }
        }

        var cursor = CMTime.zero
        for clip in clips {
            let range = CMTimeRange(start: CMTime(seconds: clip.start, preferredTimescale: 600),
                                    end: CMTime(seconds: min(clip.end, video.duration), preferredTimescale: 600))
            try videoTrack.insertTimeRange(range, of: video.videoTrack, at: cursor)
            for audio in audioTracks {
                // Le fichier de la bande son commence `offset` après la vidéo ; il peut aussi finir un peu
                // avant elle : on prend ce qu'il a.
                let offset = CMTime(seconds: audio.source.offset, preferredTimescale: 48_000)
                let wanted = CMTimeRange(start: range.start - offset, duration: range.duration)
                let available = wanted.intersection(audio.source.timeRange)
                if available.duration > .zero {
                    try audio.track.insertTimeRange(available, of: audio.source.track,
                                                    at: cursor + (available.start - wanted.start))
                }
            }
            if let cameraTrack, let camera = doc.camera {
                // Le fichier de la caméra commence `cameraOffset` après celui de l'écran.
                let wanted = CMTimeRange(start: range.start - cameraOffset, duration: range.duration)
                let limits = CMTimeRange(start: .zero, duration: CMTime(seconds: camera.duration, preferredTimescale: 600))
                let available = wanted.intersection(limits)
                if available.duration > .zero {
                    try cameraTrack.insertTimeRange(available, of: camera.videoTrack,
                                                    at: cursor + (available.start - wanted.start))
                }
            }
            var length = range.duration
            if abs(clip.speed - 1) > 0.001 {
                // Accéléré ou ralenti : le passage est étiré sur sa nouvelle durée (toutes les pistes à la fois).
                let scaled = CMTime(seconds: range.duration.seconds / clip.speed, preferredTimescale: 600)
                composition.scaleTimeRange(CMTimeRange(start: cursor, duration: range.duration), toDuration: scaled)
                length = scaled
            }
            cursor = cursor + length
        }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = RenderCompositor.self
        videoComposition.renderSize = plan.renderSize
        if let info = doc.recordingInfo {
            videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(min(max(info.fps, 1), 120)))
        } else {
            let rate = video.frameRate > 0 ? Double(video.frameRate.rounded()) : 30
            videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(min(max(rate, 1), 120)))
        }
        // Les images composées sont rendues en Rec. 709 (voir `RenderCompositor`) : on l'annonce.
        videoComposition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        videoComposition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        videoComposition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        videoComposition.instructions = [
            RenderInstruction(timeRange: CMTimeRange(start: .zero, duration: CMTimeMaximum(cursor, composition.duration)),
                              plan: plan, screenTrackID: videoTrack.trackID, cameraTrackID: cameraTrack?.trackID)
        ]

        var audioMix: AVMutableAudioMix?
        if !audioTracks.isEmpty {
            let mix = AVMutableAudioMix()
            mix.inputParameters = audioTracks.map { audio -> AVAudioMixInputParameters in
                let parameters = AVMutableAudioMixInputParameters(track: audio.track)
                parameters.setVolume(Float(audio.volume), at: .zero)
                // Passage accéléré ou ralenti : les voix gardent leur hauteur.
                parameters.audioTimePitchAlgorithm = .spectral
                return parameters
            }
            audioMix = mix
        }

        let structure = RenderComposition.Structure(clips: clips, renderSize: plan.renderSize,
                                                    hasCamera: cameraTrack != nil, audio: audioTracks.map { $0.source.kind })
        return RenderComposition(composition: composition, videoComposition: videoComposition,
                                 audioMix: audioMix, structure: structure)
    }

    /// Exporte en MP4. `progress` et `completion` sont appelés sur le fil principal.
    /// - Returns: la session en cours ; `cancelExport()` l'interrompt (`completion` reçoit alors `VideoError.cancelled`).
    @discardableResult
    static func export(_ doc: EditorDocument,
                       to url: URL,
                       codec: VideoCodec,
                       size: VideoExportSize = .maximum,
                       progress: @escaping (Double) -> Void,
                       completion: @escaping (Error?) -> Void) -> AVAssetExportSession? {
        do {
            let rendered = try makeComposition(doc, maxSize: size.maxSize)
            guard let session = AVAssetExportSession(asset: rendered.composition, presetName: codec.preset) else {
                throw VideoError.exportFailed("format non pris en charge sur ce Mac")
            }
            try? FileManager.default.removeItem(at: url)
            session.outputURL = url
            session.outputFileType = .mp4
            session.videoComposition = rendered.videoComposition
            session.audioMix = rendered.audioMix
            session.audioTimePitchAlgorithm = .spectral
            session.shouldOptimizeForNetworkUse = true

            let timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { _ in
                progress(Double(session.progress))
            }
            session.exportAsynchronously {
                DispatchQueue.main.async {
                    timer.invalidate()
                    switch session.status {
                    case .completed:
                        progress(1)
                        completion(nil)
                    case .cancelled:
                        try? FileManager.default.removeItem(at: url) // fichier incomplet
                        completion(VideoError.cancelled)
                    default:
                        try? FileManager.default.removeItem(at: url)
                        completion(session.error ?? VideoError.exportFailed("erreur inconnue"))
                    }
                }
            }
            return session
        } catch {
            completion(error)
            return nil
        }
    }
}

// MARK: - Aperçu de la vidéo finale

final class VideoPreviewController: NSWindowController, NSWindowDelegate {
    private static var open: [VideoPreviewController] = []
    private let player: AVPlayer
    private var loopObserver: NSObjectProtocol?

    static func show(_ doc: EditorDocument) {
        do {
            let rendered = try VideoRenderer.makeComposition(doc, maxSize: VideoRenderer.previewMaxSize)
            let item = AVPlayerItem(asset: rendered.composition)
            item.videoComposition = rendered.videoComposition
            item.audioMix = rendered.audioMix
            item.audioTimePitchAlgorithm = .spectral
            let controller = VideoPreviewController(item: item, size: rendered.videoComposition.renderSize)
            open.append(controller)
            controller.showWindow(nil)
            controller.window?.makeKeyAndOrderFront(nil)
            controller.player.play()
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private init(item: AVPlayerItem, size: CGSize) {
        player = AVPlayer(playerItem: item)
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let scale = min(1, screen.width * 0.8 / size.width, screen.height * 0.8 / size.height)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered,
                              defer: false)
        window.title = "Aperçu de la vidéo"
        window.isReleasedWhenClosed = false
        window.contentAspectRatio = size
        let playerView = AVPlayerView()
        playerView.player = player
        playerView.controlsStyle = .floating
        window.contentView = playerView
        window.center()
        super.init(window: window)
        window.delegate = self

        loopObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                              object: item,
                                                              queue: .main) { [weak self] _ in
            self?.player.seek(to: .zero)
            self?.player.play()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func windowWillClose(_ notification: Notification) {
        player.pause()
        if let loopObserver { NotificationCenter.default.removeObserver(loopObserver) }
        DispatchQueue.main.async { Self.open.removeAll { $0 === self } }
    }
}
