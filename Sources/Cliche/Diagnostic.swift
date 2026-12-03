import AppKit
import ApplicationServices
import AVFoundation
import CoreImage
import ImageIO

/// Auto-diagnostic, lancé par `Cliché --diagnostic <fichier>` : l'app vérifie elle-même ses autorisations,
/// la capture d'écran, l'affichage de l'éditeur et ce qu'elle voit dans la fenêtre du navigateur,
/// écrit un rapport texte puis quitte. Aucune image n'est conservée : seulement des mesures.
enum Diagnostic {
    static var outputURL: URL? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--diagnostic"), index + 1 < arguments.count else { return nil }
        return URL(fileURLWithPath: arguments[index + 1])
    }

    @MainActor
    static func run(to url: URL) async {
        var report = ["Diagnostic Cliché"]
        func save() { try? report.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8) }

        report.append("Accessibilité : \(AXIsProcessTrusted() ? "accordée" : "refusée")")
        report.append("Enregistrement de l'écran : \(CGPreflightScreenCaptureAccess() ? "accordé" : "refusé")")

        // `--video-seulement` : ne teste que l'enregistrement vidéo (pas de fenêtres d'essai).
        if !CommandLine.arguments.contains("--video-seulement") {
            // 1. Capture d'un rectangle au centre de chaque écran.
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            for (index, screen) in NSScreen.screens.enumerated() {
                let frame = screen.frame
                report.append("Écran \(index + 1) : \(Int(frame.minX)),\(Int(frame.minY)) "
                              + "\(Int(frame.width))x\(Int(frame.height)), échelle \(screen.backingScaleFactor)")
                // screencapture -R attend des coordonnées dont l'origine est en haut à gauche de l'écran principal.
                let rect = CGRect(x: frame.midX - 200, y: primaryHeight - frame.midY - 150, width: 400, height: 300)
                let argument = "\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))"
                report.append("  capture -R \(argument) : " + (await captureStats(["-x", "-R", argument])))
                report.append("  capture -D \(index + 1) : " + (await captureStats(["-x", "-D", String(index + 1)])))
                save()
            }

            // 2. L'éditeur affiche-t-il une image ? On ouvre sur chaque écran une image rouge, puis une vraie
            //    capture de cet écran, et on photographie la fenêtre.
            for (index, screen) in NSScreen.screens.enumerated() {
                var documents: [(String, EditorDocument)] = [
                    ("image rouge", EditorDocument(image: solidImage(width: 1600, height: 1000),
                                                   pixelScale: screen.backingScaleFactor))
                ]
                if let real = await capture(["-x", "-D", String(index + 1)]) {
                    let image = real.image
                    report.append("Capture de l'écran \(index + 1) : \(image.bitsPerComponent) bits/composante, "
                                  + "\(image.bitsPerPixel) bits/pixel, alpha \(image.alphaInfo.rawValue), "
                                  + "info \(image.bitmapInfo.rawValue), espace \(image.colorSpace?.name as String? ?? "?")")
                    documents.append(("vraie capture", EditorDocument(image: image, pixelScale: real.pixelScale)))
                }
                for (label, doc) in documents {
                    let controller = EditorWindowController(document: doc)
                    guard let window = controller.window else { continue }
                    let visible = screen.visibleFrame
                    window.setFrameOrigin(NSPoint(x: visible.midX - window.frame.width / 2,
                                                  y: visible.midY - window.frame.height / 2))
                    controller.showWindow(nil)
                    window.orderFrontRegardless()
                    try? await Task.sleep(nanoseconds: 900_000_000)
                    let stats = await captureStats(["-x", "-o", "-l", String(window.windowNumber)])
                    report.append("Éditeur sur l'écran \(index + 1), \(label) (échelle \(window.backingScaleFactor), "
                                  + "fond \(doc.background)) : " + stats)
                    window.close()
                    save()
                }
            }

            // 3. Ce que l'accessibilité montre de la fenêtre du navigateur.
            var browsers: [pid_t: String] = [:]
            for app in NSWorkspace.shared.runningApplications
            where WebPageCapture.browserBundleIDs.contains(app.bundleIdentifier ?? "") {
                browsers[app.processIdentifier] = app.localizedName ?? "navigateur"
            }
            let tree = await Task.detached { WebPageCapture.diagnosticTree(browsers: browsers) }.value
            report.append("--- Fenêtre du navigateur")
            report.append(tree)
            save()

            // 4. Le mode « page web » de bout en bout.
            let result = await withCheckedContinuation { continuation in
                WebPageCapture.run { continuation.resume(returning: $0) }
            }
            switch result {
            case .success(let page):
                report.append("Page web : " + describe(page.image) + ", échelle \(page.pixelScale)")
            case .failure(let error):
                report.append("Page web : échec — \(error.title)")
            }
            save()

        }

        // 5. Enregistrement vidéo : la capture seule, puis toute la chaîne jusqu'à l'export.
        report.append("--- Enregistrement vidéo")
        report += await RecordingSelfTest.run()
        save()
        report.append("--- Pause, son et caméra")
        report += await mediaRecording()
        save()
        report += await recordingPipeline()
        save()
        report.append(await webPageRecording())
        save()

        // `--photo-editeur <fichier.png>` : enregistre un petit coin de l'écran, ouvre l'éditeur dessus
        // et photographie sa fenêtre, pour contrôler la mise en page. Seul cas où une image est gardée.
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--photo-editeur"), index + 1 < arguments.count {
            report.append(await editorSnapshot(to: URL(fileURLWithPath: arguments[index + 1])))
            save()
        }
    }

    /// Enregistre l'écran principal 2,5 s, puis vérifie le montage : zooms automatiques, image composée
    /// avec curseur, export MP4 et GIF. Des clics fictifs sont ajoutés pour déclencher un zoom.
    @MainActor
    private static func recordingPipeline() async -> [String] {
        var lines: [String] = []
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cliche-diag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            let recorder = ScreenRecorder(target: .display(CGMainDisplayID()), folder: folder)
            try await recorder.start()
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            let result = try await recorder.stop()
            lines.append("Chaîne : enregistré \(result.info.pixelWidth)x\(result.info.pixelHeight) px, "
                         + "\(String(format: "%.2f", result.info.duration)) s, \(result.track.samples.count) positions, "
                         + "\(result.track.shapes.count) forme(s) de curseur")

            var track = result.track
            if track.samples.isEmpty {
                track.samples = [CursorSample(t: 0, x: 0.3, y: 0.3), CursorSample(t: result.info.duration, x: 0.6, y: 0.5)]
            }
            let spot = track.rawPosition(at: 0.6) ?? CGPoint(x: 0.4, y: 0.4)
            track.clicks = [CursorClick(t: 0.6, x: spot.x, y: spot.y), CursorClick(t: 1.0, x: spot.x, y: spot.y)]

            let (video, firstFrame) = try await VideoSource.load(url: result.videoURL)
            let doc = EditorDocument(video: video, firstFrame: firstFrame, info: result.info, track: track, folder: nil)
            guard let state = doc.recording, let plan = VideoRenderPlan.make(doc, maxSize: VideoRenderer.previewMaxSize),
                  let motion = plan.motion else {
                return lines + ["Chaîne : échec — montage impossible"]
            }
            let middle = min(1.4, video.duration * 0.6)
            lines.append("Chaîne : \(state.edit.segments.count) zoom(s) automatique(s), "
                         + "agrandissement ×\(String(format: "%.2f", motion.camera.state(at: middle).scale)) à \(String(format: "%.1f", middle)) s")

            if let frame = await video.frame(at: middle) {
                let composed = plan.compose(CIImage(cgImage: frame), at: middle, sourceIsOriented: true)
                let rect = CGRect(origin: .zero, size: plan.renderSize)
                if let image = CIContext().createCGImage(composed, from: rect) {
                    lines.append("Chaîne : image composée " + describe(image))
                } else {
                    lines.append("Chaîne : échec — image composée illisible")
                }
            }

            // Une coupe au milieu et un passage accéléré, pour exercer le montage à l'export.
            state.splitClip(atOutput: video.duration * 0.5)
            if let last = state.edit.clips.last { state.setClipSpeed(last.id, speed: 2) }

            let movie = folder.appendingPathComponent("export.mp4")
            let movieError: Error? = await withCheckedContinuation { continuation in
                VideoExporter.export(doc, to: movie, codec: .h264, progress: { _ in },
                                     completion: { continuation.resume(returning: $0) })
            }
            if let movieError {
                lines.append("Chaîne : export MP4 en échec — \(movieError.localizedDescription)")
            } else {
                let duration = (try? await AVURLAsset(url: movie).load(.duration).seconds) ?? 0
                let size = (try? movie.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                lines.append("Chaîne : export MP4 \(String(format: "%.2f", duration)) s "
                             + "(attendu \(String(format: "%.2f", state.outputDuration)) s), \(size / 1024) Ko")
            }

            let gif = folder.appendingPathComponent("export.gif")
            let gifError: Error? = await withCheckedContinuation { continuation in
                GIFExporter.export(doc, to: gif, quality: .net, progress: { _ in }, completion: { continuation.resume(returning: $0) })
            }
            if let gifError {
                lines.append("Chaîne : export GIF en échec — \(gifError.localizedDescription)")
            } else {
                let count = CGImageSourceCreateWithURL(gif as CFURL, nil).map { CGImageSourceGetCount($0) } ?? 0
                let size = (try? gif.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                lines.append("Chaîne : export GIF \(count) images, \(size / 1024) Ko")
            }
        } catch {
            lines.append("Chaîne : échec — \(error.localizedDescription)")
        }
        return lines
    }

    /// Enregistre l'écran principal quatre secondes, dont une de pause, avec le son du Mac et — s'ils sont
    /// autorisés — le micro et la caméra ; puis vérifie les fichiers obtenus, leur durée, leur décalage,
    /// et l'export de l'ensemble. Rien n'est gardé : le dossier est supprimé à la fin.
    @MainActor
    private static func mediaRecording() async -> [String] {
        var lines: [String] = []
        func seconds(_ value: Double) -> String { String(format: "%.2f s", value) }

        // Ce qui est autorisé et branché. Sans autorisation, on ne demande rien : le test se fait sans.
        var microphone: AVCaptureDevice?
        var camera: AVCaptureDevice?
        for (type, label) in [(AVMediaType.audio, "Micro"), (AVMediaType.video, "Caméra")] {
            let devices = type == .audio ? MediaDevices.microphones() : MediaDevices.cameras()
            let names = devices.map { "« \($0.localizedName) »" }.joined(separator: ", ")
            guard MediaPermission.isGranted(type) else {
                lines.append("\(label) : pas autorisé (non testé) ; appareils vus : \(devices.isEmpty ? "aucun" : names)")
                continue
            }
            let chosen = type == .audio ? MediaDevices.microphone(id: nil) : MediaDevices.camera(id: nil)
            if type == .audio { microphone = chosen } else { camera = chosen }
            lines.append("\(label) : autorisé ; appareils : \(devices.isEmpty ? "aucun" : names) ; "
                         + "utilisé : \(chosen.map { "« \($0.localizedName) »" } ?? "aucun")")
        }

        var media: MediaCapture?
        if microphone != nil || camera != nil {
            do {
                let capture = try MediaCapture(microphone: microphone, camera: camera)
                await capture.start()
                media = capture
            } catch {
                lines.append("PROBLÈME — micro / caméra impossibles à mettre en route : \(error.localizedDescription)")
            }
        }
        defer { media?.stop() }
        let options = RecordingOptions(systemAudio: true, microphone: media?.hasMicrophone ?? false,
                                       camera: media?.hasCamera ?? false)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cliche-diag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            let recorder = ScreenRecorder(target: .display(CGMainDisplayID()), folder: folder, options: options, media: media)
            try await recorder.start()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let paused = recorder.pause()
            let counterAtPause = recorder.elapsed
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let counterDuringPause = recorder.elapsed
            let resumed = recorder.resume()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let result = try await recorder.stop()

            // Quatre secondes écoulées, dont une de pause : la vidéo doit en durer trois.
            let duration = result.info.duration
            let frozen = abs(counterDuringPause - counterAtPause) < 0.15
            let line = "Pause : vidéo de \(seconds(duration)) pour 4 s écoulées dont 1 s de pause (attendu : environ 3 s) ; "
                + "pause \(paused ? "acceptée" : "REFUSÉE"), reprise \(resumed ? "acceptée" : "REFUSÉE"), "
                + "compteur \(frozen ? "arrêté" : "NON arrêté") pendant la pause"
            lines.append(paused && resumed && frozen && abs(duration - 3) < 0.5 ? line : "PROBLÈME — " + line)

            // Les bandes son : chacune dans son fichier, de la durée de la vidéo, calée à quelques centièmes.
            var expected = [AudioTrackKind.system]
            if options.microphone { expected.append(AudioTrackKind.microphone) }
            for kind in expected {
                let name = AudioTrackKind.title(kind)
                guard let file = result.info.audio?.first(where: { $0.kind == kind }) else {
                    lines.append("PROBLÈME — \(name) : aucun fichier son n'a été écrit")
                    continue
                }
                guard let sound = await soundSummary(folder.appendingPathComponent(file.file)) else {
                    lines.append("PROBLÈME — \(name) : \(file.file) est illisible")
                    continue
                }
                let line = "\(name) : \(file.file), \(seconds(sound.duration)), décalage \(seconds(file.offset)), "
                    + "niveau maximal \(String(format: "%.3f", sound.peak))"
                    + (sound.peak < 0.0005 ? " (silence : normal si rien ne jouait ou si personne ne parlait)" : "")
                lines.append(abs(sound.duration - duration) < 0.6 && abs(file.offset) < 0.5 ? line : "PROBLÈME — " + line)
            }

            // La caméra.
            if options.camera {
                if let offset = result.info.cameraOffset,
                   let (video, _) = try? await VideoSource.load(url: folder.appendingPathComponent(RecordingFiles.camera)) {
                    let line = "Caméra : \(RecordingFiles.camera), \(Int(video.orientedSize.width)) × \(Int(video.orientedSize.height)) px, "
                        + "\(seconds(video.duration)), \(Int(video.frameRate.rounded())) images/s, décalage \(seconds(offset))"
                    lines.append(abs(video.duration - duration) < 0.8 && abs(offset) < 1 ? line : "PROBLÈME — " + line)
                } else {
                    lines.append("PROBLÈME — Caméra : aucun fichier vidéo lisible n'a été écrit")
                }
            }

            // Toute la chaîne : ouverture dans l'éditeur (webcam et bandes son comprises), puis export.
            let doc = try await EditorDocument.recording(in: result.folder)
            lines.append("Éditeur : \(doc.soundtracks.count) bande(s) son, caméra \(doc.camera == nil ? "absente" : "présente")")
            let movie = folder.appendingPathComponent("export.mp4")
            let failure: Error? = await withCheckedContinuation { continuation in
                VideoExporter.export(doc, to: movie, codec: .h264, size: .p1080, progress: { _ in },
                                     completion: { continuation.resume(returning: $0) })
            }
            if let failure {
                lines.append("PROBLÈME — export avec le son : \(failure.localizedDescription)")
            } else {
                let asset = AVURLAsset(url: movie)
                let exported = (try? await asset.load(.duration).seconds) ?? 0
                let tracks = (try? await asset.loadTracks(withMediaType: .audio).count) ?? 0
                let size = (try? movie.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let line = "Export avec le son : \(seconds(exported)), \(tracks) piste(s) son, \(size / 1024) Ko"
                lines.append(tracks >= 1 && abs(exported - duration) < 0.3 ? line : "PROBLÈME — " + line)
            }
        } catch {
            lines.append("PROBLÈME — enregistrement avec pause et son : \(error.localizedDescription)")
        }
        return lines
    }

    /// Durée et plus grande amplitude (de 0 à 1) de la piste son d'un fichier ; nil s'il n'en a pas de lisible.
    private static func soundSummary(_ url: URL) async -> (duration: Double, peak: Float)? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let range = try? await track.load(.timeRange),
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        var peak: Float = 0
        while let sample = output.copyNextSampleBuffer() {
            guard let block = sample.dataBuffer else { continue }
            var values = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size)
            guard !values.isEmpty else { continue }
            let status = values.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
            }
            if status == noErr { peak = max(peak, values.map { abs($0) }.max() ?? 0) }
        }
        return (range.duration.seconds, peak)
    }

    /// Enregistre 1,5 s de la page du navigateur le plus en avant et vérifie la taille de la vidéo.
    @MainActor
    private static func webPageRecording() async -> String {
        let located = await withCheckedContinuation { continuation in
            WebPageCapture.locate { continuation.resume(returning: $0) }
        }
        guard case .success(let page) = located else { return "Vidéo de la page web : aucune page repérée" }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cliche-diag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            let recorder = ScreenRecorder(target: .window(windowID: page.windowID, frame: page.windowFrame,
                                                          crop: page.viewport), folder: folder)
            try await recorder.start()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let result = try await recorder.stop()
            let (video, firstFrame) = try await VideoSource.load(url: result.videoURL)
            return "Vidéo de la page web : zone \(Int(page.viewport.width))x\(Int(page.viewport.height)) points, "
                + "vidéo \(result.info.pixelWidth)x\(result.info.pixelHeight) px, "
                + "\(String(format: "%.2f", video.duration)) s, première image " + describe(firstFrame)
        } catch {
            return "Vidéo de la page web : échec — \(error.localizedDescription)"
        }
    }

    @MainActor
    private static func editorSnapshot(to url: URL) async -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cliche-diag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            let display = CGMainDisplayID()
            let origin = CGDisplayBounds(display).origin
            let area = CGRect(x: origin.x, y: origin.y, width: 640, height: 400)
            let recorder = ScreenRecorder(target: .area(displayID: display, rect: area), folder: folder)
            try await recorder.start()
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            let result = try await recorder.stop()
            var track = result.track
            track.samples = [CursorSample(t: 0, x: 0.2, y: 0.3), CursorSample(t: 1, x: 0.45, y: 0.5),
                             CursorSample(t: result.info.duration, x: 0.7, y: 0.6)]
            track.clicks = [CursorClick(t: 1.0, x: 0.45, y: 0.5), CursorClick(t: 1.3, x: 0.45, y: 0.5)]
            let (video, firstFrame) = try await VideoSource.load(url: result.videoURL)
            let doc = EditorDocument(video: video, firstFrame: firstFrame, info: result.info, track: track, folder: nil)
            doc.recording?.splitClip(atOutput: 2.2)
            if let last = doc.recording?.edit.clips.last { doc.recording?.setClipSpeed(last.id, speed: 2) }
            doc.recording?.selectedSegmentID = doc.recording?.edit.segments.first?.id
            let controller = EditorWindowController(document: doc)
            guard let window = controller.window else { return "Photo de l'éditeur : pas de fenêtre" }
            controller.showWindow(nil)
            window.orderFrontRegardless()
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            doc.recording?.seek(toOutput: 1.25)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l", String(window.windowNumber), url.path]
            try process.run()
            process.waitUntilExit()
            window.close()
            return "Photo de l'éditeur : \(url.lastPathComponent)"
        } catch {
            return "Photo de l'éditeur : échec — \(error.localizedDescription)"
        }
    }

    /// Lance screencapture et renvoie l'image obtenue ; le fichier est supprimé aussitôt.
    private static func capture(_ arguments: [String]) async -> LoadedImage? {
        await Task.detached { () -> LoadedImage? in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("cliche-diag-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: url) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = arguments + [url.path]
            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                return nil
            }
            return ImageLoader.load(url: url)
        }.value
    }

    /// Décrit l'image obtenue (taille, transparence, part de rouge et de damier).
    private static func captureStats(_ arguments: [String]) async -> String {
        guard let loaded = await capture(arguments) else { return "aucune image" }
        return describe(loaded.image) + ", échelle \(loaded.pixelScale)"
    }

    private static func describe(_ image: CGImage) -> String {
        let width = image.width
        let height = image.height
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = { ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height)); return ctx.data }()
        else { return "\(width)x\(height) px, illisible" }
        let pixels = data.bindMemory(to: UInt8.self, capacity: ctx.bytesPerRow * height)
        var samples = 0, transparent = 0, red = 0, checker = 0
        var colors = Set<UInt32>()
        for y in stride(from: 0, to: height, by: 4) {
            for x in stride(from: 0, to: width, by: 4) {
                let p = pixels + y * ctx.bytesPerRow + x * 4
                samples += 1
                if p[3] < 8 { transparent += 1 }
                if p[3] > 200, p[0] > 200, p[1] < 80, p[2] < 80 { red += 1 }
                if p[0] == p[1], p[1] == p[2], abs(Int(p[0]) - 240) <= 2 || abs(Int(p[0]) - 209) <= 2 { checker += 1 }
                if colors.count < 5000 {
                    colors.insert(UInt32(p[0] >> 3) << 16 | UInt32(p[1] >> 3) << 8 | UInt32(p[2] >> 3))
                }
            }
        }
        func percent(_ n: Int) -> Int { samples > 0 ? n * 100 / samples : 0 }
        return "\(width)x\(height) px, \(percent(transparent)) % transparent, \(percent(red)) % rouge, \(percent(checker)) % damier, "
            + "\(colors.count) couleurs"
    }

    private static func solidImage(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }
}
