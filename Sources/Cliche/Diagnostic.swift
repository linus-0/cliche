import AppKit
import ApplicationServices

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
