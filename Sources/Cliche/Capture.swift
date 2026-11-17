import AppKit
import ImageIO
import UniformTypeIdentifiers

struct LoadedImage {
    let image: CGImage
    /// Pixels par point : 2 pour une capture faite sur un écran Retina.
    let pixelScale: CGFloat
}

enum ImageLoader {
    static func load(url: URL) -> LoadedImage? {
        // Le fichier est lu en entier en mémoire : une capture vient d'un fichier temporaire supprimé
        // juste après, et une image décodée à la demande depuis le disque deviendrait transparente.
        guard let data = try? Data(contentsOf: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]

        var image: CGImage?
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if orientation != 1,
           let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue {
            // Photo enregistrée de travers (iPhone…) : on applique la rotation indiquée par le fichier,
            // en demandant une « vignette » de la taille de l'image entière.
            let oriented: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                kCGImageSourceShouldCacheImmediately: true
            ]
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, oriented as CFDictionary)
        }
        if image == nil {
            let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            image = CGImageSourceCreateImageAtIndex(source, 0, options)
        }
        guard let image else { return nil }

        var scale: CGFloat = 1
        if let dpi = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue, dpi > 72 {
            scale = CGFloat(dpi / 72)
        }
        return LoadedImage(image: image, pixelScale: normalized(scale))
    }

    static func fromPasteboard(_ pasteboard: NSPasteboard = .general) -> LoadedImage? {
        // 1. Un fichier image copié dans le Finder
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier]
        ]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
           let url = urls.first,
           let loaded = load(url: url) {
            return loaded
        }
        // 2. Des données image (capture copiée, image copiée depuis une app…)
        guard let picture = NSImage(pasteboard: pasteboard) else { return nil }
        let bitmaps = picture.representations.compactMap { $0 as? NSBitmapImageRep }
        if let best = bitmaps.max(by: { $0.pixelsWide < $1.pixelsWide }), let cgImage = best.cgImage {
            let scale = picture.size.width > 0 ? CGFloat(best.pixelsWide) / picture.size.width : 1
            return LoadedImage(image: cgImage, pixelScale: normalized(scale))
        }
        var rect = CGRect(origin: .zero, size: picture.size)
        guard let cgImage = picture.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        return LoadedImage(image: cgImage, pixelScale: 1)
    }

    static func normalized(_ scale: CGFloat) -> CGFloat {
        let rounded = (scale * 2).rounded() / 2
        return min(max(rounded, 1), 4)
    }
}

enum CaptureMode {
    case area, window, screen
}

/// Utilise l'outil système `screencapture` : sélection native de macOS
/// (Espace pour passer du mode zone au mode fenêtre, Échap pour annuler).
enum ScreenCapture {
    static func run(_ mode: CaptureMode, completion: @escaping (LoadedImage?) -> Void) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cliche-\(UUID().uuidString).png")

        var arguments = ["-x"] // sans bruit d'obturateur
        switch mode {
        case .area:
            arguments += ["-i", "-o"]
        case .window:
            arguments += ["-i", "-w", "-o"] // -o : sans l'ombre système (Cliché ajoute la sienne)
        case .screen:
            arguments += ["-D", String(displayNumberUnderMouse())]
        }
        arguments.append(url.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = arguments
        process.terminationHandler = { _ in
            DispatchQueue.main.async {
                let loaded = ImageLoader.load(url: url)
                try? FileManager.default.removeItem(at: url)
                completion(loaded)
            }
        }
        do {
            try process.run()
        } catch {
            completion(nil)
        }
    }

    /// Numéro d'écran (1 = principal) pour l'écran où se trouve la souris.
    private static func displayNumberUnderMouse() -> Int {
        let mouse = NSEvent.mouseLocation
        let index = NSScreen.screens.firstIndex { NSMouseInRect(mouse, $0.frame, false) } ?? 0
        return index + 1
    }
}
