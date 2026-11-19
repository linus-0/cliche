import AppKit
import AVFoundation
import AVKit
import CoreImage
import UniformTypeIdentifiers

/// Tout ce qu'il faut pour composer une image de la vidéo, calculé une fois sur le fil principal.
/// Les calques fixes (fond, ombre, annotations, masques) sont pré-rendus ; à chaque image,
/// Core Image recadre la vidéo, la place dans le cadre arrondi et superpose les annotations.
struct VideoRenderPlan {
    let renderSize: CGSize
    /// Zone gardée de la vidéo, en pixels de l'image orientée (origine en haut à gauche).
    let crop: CGRect
    /// Position de la vidéo dans la composition, repère Core Image (origine en bas à gauche).
    let imageRectCI: CGRect
    let underlay: CIImage
    let overlay: CIImage
    let roundMask: CIImage
    /// Zones floutées et pixellisées, regroupées par force : un masque et un rayon (ou un côté de carreau) chacune.
    let blurs: [(mask: CIImage, radius: CGFloat)]
    let pixels: [(mask: CIImage, size: CGFloat)]
    let orientation: CGImagePropertyOrientation?
    let orientedSize: CGSize
    /// Zooms et curseur d'un enregistrement d'écran (nil pour une vidéo importée).
    let motion: RecordingMotion?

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

        func layer(_ draw: (CGContext) -> Void) -> CIImage? {
            guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.translateBy(x: 0, y: CGFloat(outH))
            ctx.scaleBy(x: 1, y: -1)
            ctx.scaleBy(x: sx, y: sy)
            ctx.interpolationQuality = .high
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            draw(ctx)
            NSGraphicsContext.restoreGraphicsState()
            return ctx.makeImage().map { CIImage(cgImage: $0) }
        }

        guard let underlay = layer({ Renderer.drawVideoUnderlay(doc, layout: layout, in: $0) }),
              let overlay = layer({ Renderer.drawVideoOverlay(doc, layout: layout, in: $0) }),
              let roundMask = layer({ Renderer.drawMask(doc, layout: layout, in: $0) }) else { return nil }

        let r = layout.imageRect
        let rectCI = CGRect(x: r.minX * sx,
                            y: CGFloat(outH) - r.maxY * sy,
                            width: r.width * sx,
                            height: r.height * sy)
        let crop = doc.cropRect
        let frameScale = rectCI.width / max(crop.width, 1)

        /// Un masque par force utilisée (S, M, L, XL) pour les zones de ce genre.
        func regionMasks(_ kind: Tool) -> [(level: Int, mask: CIImage)] {
            let levels = Set(doc.annotations.filter { $0.kind == kind }.map { Metrics.level($0.size) }).sorted()
            return levels.compactMap { level in
                layer({ Renderer.drawMask(doc, layout: layout, in: $0) { $0.kind == kind && Metrics.level($0.size) == level } })
                    .map { (level, $0) }
            }
        }
        let blurs = regionMasks(.blur).map { (mask: $0.mask, radius: Metrics.blurRadius($0.level) * doc.pixelScale * frameScale) }
        let pixels = regionMasks(.pixelate).map {
            (mask: $0.mask, size: max(2, Metrics.pixelSize($0.level) * doc.pixelScale * frameScale))
        }
        var motion: RecordingMotion?
        if let state = doc.recording, let info = doc.recordingInfo {
            motion = RecordingMotion.make(edit: state.edit, track: state.track, duration: state.duration, info: info,
                                          crop: crop, sourceSize: video.orientedSize, shapes: doc.cursorImages)
        }

        return VideoRenderPlan(renderSize: CGSize(width: outW, height: outH),
                               crop: crop,
                               imageRectCI: rectCI,
                               underlay: underlay,
                               overlay: overlay,
                               roundMask: roundMask,
                               blurs: blurs,
                               pixels: pixels,
                               orientation: video.orientation,
                               orientedSize: video.orientedSize,
                               motion: motion)
    }

    /// Compose une image de la vidéo.
    /// - Parameter outputTime: instant dans la vidéo montée (sert aux zooms et au curseur d'un enregistrement).
    func compose(_ source: CIImage, at outputTime: Double = 0) -> CIImage {
        var src = source
        // Selon la version de macOS, l'image arrive déjà tournée ou non : on vérifie à la taille.
        if let orientation,
           abs(src.extent.width - orientedSize.width) > 1 || abs(src.extent.height - orientedSize.height) > 1 {
            src = src.oriented(orientation)
        }
        src = src.transformed(by: CGAffineTransform(translationX: -src.extent.minX, y: -src.extent.minY))

        // Zone de la vidéo affichée à cet instant : tout le recadrage, ou une partie pendant un zoom.
        var region = crop
        var sourceTime = 0.0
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

        // Les zones masquées partent toutes de l'image d'origine : deux zones qui se recouvrent
        // ne se floutent pas l'une l'autre.
        let original = frame
        for blur in blurs {
            let blurred = original.clampedToExtent().applyingGaussianBlur(sigma: blur.radius).cropped(to: imageRectCI)
            frame = blurred.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: frame,
                kCIInputMaskImageKey: blur.mask
            ]).cropped(to: imageRectCI)
        }
        for pixel in pixels {
            let pixelated = original.clampedToExtent().applyingFilter("CIPixellate", parameters: [
                kCIInputScaleKey: pixel.size,
                kCIInputCenterKey: CIVector(x: imageRectCI.minX, y: imageRectCI.maxY)
            ]).cropped(to: imageRectCI)
            frame = pixelated.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: frame,
                kCIInputMaskImageKey: pixel.mask
            ]).cropped(to: imageRectCI)
        }

        let framed = frame.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: underlay,
            kCIInputMaskImageKey: roundMask
        ])
        return overlay.composited(over: framed).cropped(to: CGRect(origin: .zero, size: renderSize))
    }
}

enum VideoCodec: Int {
    case h264 = 0
    case hevc = 1

    var preset: String {
        self == .h264 ? AVAssetExportPresetHighestQuality : AVAssetExportPresetHEVCHighestQuality
    }
}

enum VideoRenderer {
    static let exportMaxSize: (CGFloat, CGFloat) = (3840, 2160)
    static let previewMaxSize: (CGFloat, CGFloat) = (1920, 1200)

    /// Vidéo découpée (début / fin, son) + composition image par image.
    static func makeComposition(_ doc: EditorDocument, maxSize: (CGFloat, CGFloat)) throws
        -> (AVMutableComposition, AVMutableVideoComposition) {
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
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw VideoError.compositionFailed
        }
        videoTrack.preferredTransform = video.transform
        let audioTracks: [(AVAssetTrack, AVMutableCompositionTrack)] = doc.muted ? [] : video.audioTracks.compactMap { source in
            composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                .map { (source, $0) }
        }

        var cursor = CMTime.zero
        for clip in clips {
            let range = CMTimeRange(start: CMTime(seconds: clip.start, preferredTimescale: 600),
                                    end: CMTime(seconds: min(clip.end, video.duration), preferredTimescale: 600))
            try videoTrack.insertTimeRange(range, of: video.videoTrack, at: cursor)
            for (source, track) in audioTracks {
                try track.insertTimeRange(range, of: source, at: cursor)
            }
            var length = range.duration
            if abs(clip.speed - 1) > 0.001 {
                // Accéléré ou ralenti : le passage est étiré sur sa nouvelle durée.
                let scaled = CMTime(seconds: range.duration.seconds / clip.speed, preferredTimescale: 600)
                composition.scaleTimeRange(CMTimeRange(start: cursor, duration: range.duration), toDuration: scaled)
                length = scaled
            }
            cursor = cursor + length
        }

        let videoComposition = AVMutableVideoComposition(asset: composition) { request in
            request.finish(with: plan.compose(request.sourceImage, at: request.compositionTime.seconds), context: nil)
        }
        videoComposition.renderSize = plan.renderSize
        if let info = doc.recordingInfo {
            videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, info.fps)))
        } else if video.frameRate > 0 {
            videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, video.frameRate.rounded())))
        }
        return (composition, videoComposition)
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
            let (composition, videoComposition) = try makeComposition(doc, maxSize: size.maxSize)
            guard let session = AVAssetExportSession(asset: composition, presetName: codec.preset) else {
                throw VideoError.exportFailed("format non pris en charge sur ce Mac")
            }
            try? FileManager.default.removeItem(at: url)
            session.outputURL = url
            session.outputFileType = .mp4
            session.videoComposition = videoComposition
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
            let (composition, videoComposition) = try VideoRenderer.makeComposition(doc, maxSize: VideoRenderer.previewMaxSize)
            let item = AVPlayerItem(asset: composition)
            item.videoComposition = videoComposition
            let controller = VideoPreviewController(item: item, size: videoComposition.renderSize)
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
