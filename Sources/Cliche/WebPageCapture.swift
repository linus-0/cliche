import AppKit
import ApplicationServices
import os

enum WebPageCaptureError: Error {
    case noBrowserWindow
    case pageNotFound(appName: String)
    case captureFailed

    var title: String {
        switch self {
        case .noBrowserWindow: return "Aucune fenêtre de navigateur à l'écran"
        case .pageNotFound(let name): return "Page introuvable dans la fenêtre de \(name)"
        case .captureFailed: return "La capture de la page a échoué"
        }
    }

    var detail: String {
        switch self {
        case .noBrowserWindow:
            return "Affiche une fenêtre Chrome (ou Safari, Arc, Brave, Edge, Firefox…) sur cet écran, puis relance la capture."
        case .pageNotFound:
            return """
            Cliché n'a pas réussi à repérer la zone de la page dans cette fenêtre. \
            Vérifie qu'un site est bien affiché, ou utilise « Capturer une zone » à la place.
            """
        case .captureFailed:
            return "macOS n'a pas renvoyé d'image pour cette fenêtre. Vérifie l'autorisation « Enregistrement de l'écran »."
        }
    }
}

/// Capture uniquement la page affichée dans la fenêtre de navigateur la plus en avant :
/// ni onglets, ni barre d'adresse, ni favoris.
///
/// L'API d'accessibilité de macOS donne la position de chaque élément de la fenêtre, donc le rectangle
/// de la page : il reste juste avec ou sans barre de favoris, quel que soit le nombre d'onglets.
/// La fenêtre est ensuite capturée seule (les fenêtres qui la chevauchent n'apparaissent pas),
/// puis rognée à ce rectangle.
enum WebPageCapture {
    private static let log = Logger(subsystem: "fr.cliche.app", category: "page-web")

    static let browserBundleIDs: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "org.chromium.Chromium", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "org.mozilla.firefox"
    ]

    /// `completion` est appelé sur le fil principal.
    static func run(completion: @escaping (Result<LoadedImage, WebPageCaptureError>) -> Void) {
        var browsers: [pid_t: String] = [:]
        for app in NSWorkspace.shared.runningApplications
        where browserBundleIDs.contains(app.bundleIdentifier ?? "") {
            browsers[app.processIdentifier] = app.localizedName ?? "ce navigateur"
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = capture(browsers: browsers)
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Où se trouve la page, sans la capturer : sert à enregistrer une vidéo de la page seule.
    struct Location {
        let windowID: CGWindowID
        /// Cadre de la fenêtre et partie visible de la page, en coordonnées globales (origine en haut à gauche).
        let windowFrame: CGRect
        let viewport: CGRect
    }

    /// `completion` est appelé sur le fil principal.
    static func locate(completion: @escaping (Result<Location, WebPageCaptureError>) -> Void) {
        var browsers: [pid_t: String] = [:]
        for app in NSWorkspace.shared.runningApplications
        where browserBundleIDs.contains(app.bundleIdentifier ?? "") {
            browsers[app.processIdentifier] = app.localizedName ?? "ce navigateur"
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = findTarget(browsers: browsers).map {
                Location(windowID: $0.windowID, windowFrame: $0.windowFrame, viewport: $0.viewport)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    // MARK: - Déroulé

    private struct Target {
        let windowID: CGWindowID
        let windowFrame: CGRect
        /// Partie visible de la page, en coordonnées d'écran (origine en haut à gauche).
        let viewport: CGRect
    }

    private static func capture(browsers: [pid_t: String]) -> Result<LoadedImage, WebPageCaptureError> {
        let target: Target
        switch findTarget(browsers: browsers) {
        case .success(let found): target = found
        case .failure(let error): return .failure(error)
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cliche-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -x : sans bruit. -o : sans l'ombre, l'image fait donc exactement la taille de la fenêtre.
        process.arguments = ["-x", "-o", "-l", String(target.windowID), url.path]
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return .failure(.captureFailed)
        }
        guard let window = ImageLoader.load(url: url) else { return .failure(.captureFailed) }

        let imageSize = CGSize(width: window.image.width, height: window.image.height)
        guard let crop = cropRect(viewport: target.viewport, window: target.windowFrame, imageSize: imageSize),
              let page = window.image.cropping(to: crop) else {
            return .failure(.captureFailed)
        }
        log.notice("Image \(window.image.width)x\(window.image.height) px, rognée à \(describe(crop), privacy: .public)")
        // Les fenêtres macOS ont des coins arrondis : ceux du bas de la page sortent transparents.
        let reach = Int((40 * window.pixelScale).rounded())
        let squared = fillTransparentCorners(page, reach: reach)
        return .success(LoadedImage(image: squared, pixelScale: window.pixelScale))
    }

    // MARK: - Recherche de la fenêtre et de la page

    private struct BrowserWindow {
        let appName: String
        let pid: pid_t
        let windowID: CGWindowID
        let frame: CGRect
        let element: AXUIElement
    }

    /// Parcourt les fenêtres de l'avant vers l'arrière et renvoie la première fenêtre de navigateur.
    private static func frontBrowserWindow(browsers: [pid_t: String]) -> BrowserWindow? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard !browsers.isEmpty,
              let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        var axWindows: [pid_t: [(element: AXUIElement, frame: CGRect)]] = [:]

        for info in windows {
            guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let appName = browsers[pid],
                  (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsInfo),
                  frame.width >= 200, frame.height >= 150 else { continue }

            if axWindows[pid] == nil {
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 1.5)
                var value: AnyObject?
                AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
                axWindows[pid] = ((value as? [AXUIElement]) ?? []).compactMap { element in
                    node(element)?.frame.map { (element, $0) }
                }
            }
            // Les bulles et autres mini-fenêtres du navigateur n'ont pas de fenêtre d'accessibilité : on les saute.
            guard let match = axWindows[pid]?.first(where: { sameFrame($0.frame, frame) }) else { continue }
            return BrowserWindow(appName: appName, pid: pid, windowID: number, frame: frame, element: match.element)
        }
        return nil
    }

    private static func findTarget(browsers: [pid_t: String]) -> Result<Target, WebPageCaptureError> {
        guard let window = frontBrowserWindow(browsers: browsers) else { return .failure(.noBrowserWindow) }
        let frame = window.frame

        var search = Search()
        explore(window.element, parent: nil, depth: 0, into: &search)
        let host = hostArea(among: search.containers, in: frame)
        log.notice("""
        \(window.appName, privacy: .public) : fenêtre \(describe(frame), privacy: .public), \
        \(search.visited) éléments, page \(search.page.map(describe) ?? "absente", privacy: .public), \
        zone vide \(host.map(describe) ?? "absente", privacy: .public), \
        zone de défilement \(search.scrollArea.map(describe) ?? "absente", privacy: .public)
        """)

        let viewport = (search.page ?? host ?? search.scrollArea)?.intersection(frame) ?? .null
        guard !viewport.isNull, viewport.width >= 50, viewport.height >= 50 else {
            return .failure(.pageNotFound(appName: window.appName))
        }
        return .success(Target(windowID: window.windowID, windowFrame: frame, viewport: viewport))
    }

    // MARK: - Diagnostic

    /// Arbre d'accessibilité de la fenêtre de navigateur la plus en avant : rôles et cadres seulement,
    /// jamais de titre ni de texte. Sert à comprendre pourquoi une page n'est pas trouvée.
    static func diagnosticTree(browsers: [pid_t: String], maxNodes: Int = 400) -> String {
        guard let window = frontBrowserWindow(browsers: browsers) else { return "aucune fenêtre de navigateur\n" }
        var lines = ["\(window.appName) : fenêtre \(describe(window.frame))"]
        let app = AXUIElementCreateApplication(window.pid)
        for name in ["AXEnhancedUserInterface", "AXManualAccessibility"] {
            var value: AnyObject?
            let status = AXUIElementCopyAttributeValue(app, name as CFString, &value)
            lines.append("\(name) = \(value.map { "\($0)" } ?? "—") (code \(status.rawValue))")
        }
        var count = 0
        func walk(_ element: AXUIElement, depth: Int) {
            guard count < maxNodes, depth <= 40, let current = node(element) else { return }
            count += 1
            var subrole: AnyObject?
            AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
            let indent = String(repeating: "  ", count: depth)
            lines.append("\(indent)\(current.role)\((subrole as? String).map { "/" + $0 } ?? "") "
                         + "\(current.frame.map(describe) ?? "sans cadre") [\(current.children.count)]")
            guard current.role != "AXWebArea" else { return }
            for child in current.children { walk(child, depth: depth + 1) }
        }
        walk(window.element, depth: 0)
        return lines.joined(separator: "\n") + "\n"
    }

    private struct Search {
        var visited = 0
        /// Plus grande page web trouvée (partie visible).
        var page: CGRect?
        /// Solution de repli : plus grande zone de défilement.
        var scrollArea: CGRect?
        /// Zones qui ne contiennent aucun bouton, onglet ni champ : voir `hostArea`.
        var containers: [CGRect] = []
    }

    /// Rôles de simples conteneurs, sans rien de l'interface du navigateur.
    private static let containerRoles: Set<String> = [kAXGroupRole, kAXScrollAreaRole, kAXUnknownRole, "AXWebArea", ""]

    /// Explore l'élément et ses descendants. Renvoie vrai s'ils ne sont faits que de conteneurs.
    @discardableResult
    private static func explore(_ element: AXUIElement, parent: Node?, depth: Int, into search: inout Search) -> Bool {
        guard depth <= 40, search.visited < 6000 else { return false }
        guard let current = node(element) else { return true }
        search.visited += 1

        if current.role == "AXWebArea" {
            // La page elle-même peut annoncer la taille du document entier ; la zone de défilement
            // qui l'héberge (Safari) correspond toujours à la partie visible.
            var rect = current.frame
            if let parent, parent.role == kAXScrollAreaRole, let host = parent.frame { rect = host }
            if let rect, area(rect) > area(search.page) { search.page = rect }
            return true // inutile de descendre dans le contenu du site
        }
        if current.role == kAXScrollAreaRole, let frame = current.frame, area(frame) > area(search.scrollArea) {
            search.scrollArea = frame
        }
        var plain = containerRoles.contains(current.role)
        for child in current.children where !explore(child, parent: current, depth: depth + 1, into: &search) {
            plain = false
        }
        if plain, let frame = current.frame { search.containers.append(frame) }
        return plain
    }

    /// Chrome et ses cousins ne décrivent le contenu d'une page que si un outil d'accessibilité le leur
    /// demande. Sans cela, la page apparaît comme une zone vide, alors que tout le reste de la fenêtre
    /// (onglets, barre d'adresse, favoris) contient des boutons. La page est donc la plus grande zone
    /// sans aucun bouton ; on la resserre ensuite tant qu'une zone du même genre en occupe plus de la moitié
    /// (ce qui écarte un trait de séparation, ou des DevTools ancrés sur le côté).
    static func hostArea(among areas: [CGRect], in window: CGRect) -> CGRect? {
        guard var best = areas.max(by: { area($0) < area($1) }) else { return nil }
        while let inner = areas
            .filter({ area($0) < area(best) - 1 && area($0) >= area(best) / 2
                      && best.insetBy(dx: -2, dy: -2).contains($0) })
            .max(by: { area($0) < area($1) }) {
            best = inner
        }
        // Trop petit pour être une page : mieux vaut un message clair qu'une capture fausse.
        guard best.height >= 100, area(best) >= area(window) / 5 else { return nil }
        return best
    }

    private struct Node {
        let role: String
        let frame: CGRect?
        let children: [AXUIElement]
    }

    /// Lit rôle, position, taille et enfants en un seul aller-retour avec l'app.
    private static func node(_ element: AXUIElement) -> Node? {
        let names = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(rawValue: 0),
                                                     &values) == .success,
              let items = values as? [AnyObject], items.count == 4 else { return nil }

        var frame: CGRect?
        var origin = CGPoint.zero
        var size = CGSize.zero
        if let position = axValue(items[1], .cgPoint), let extent = axValue(items[2], .cgSize),
           AXValueGetValue(position, .cgPoint, &origin), AXValueGetValue(extent, .cgSize, &size),
           size.width > 0, size.height > 0 {
            frame = CGRect(origin: origin, size: size)
        }
        return Node(role: items[0] as? String ?? "",
                    frame: frame,
                    children: (items[3] as? [AXUIElement]) ?? [])
    }

    private static func axValue(_ object: AnyObject, _ type: AXValueType) -> AXValue? {
        guard CFGetTypeID(object) == AXValueGetTypeID() else { return nil }
        let value = unsafeBitCast(object, to: AXValue.self)
        return AXValueGetType(value) == type ? value : nil
    }

    private static func area(_ rect: CGRect?) -> CGFloat {
        guard let rect else { return 0 }
        return rect.width * rect.height
    }

    private static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2
            && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    private static func describe(_ rect: CGRect) -> String {
        "\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height))"
    }

    // MARK: - Image

    /// Rectangle de la page dans l'image de la fenêtre, en pixels (origine en haut à gauche).
    /// `viewport` et `window` sont en points d'écran ; l'image peut être en 1× ou en 2×.
    static func cropRect(viewport: CGRect, window: CGRect, imageSize: CGSize) -> CGRect? {
        guard window.width > 0, window.height > 0 else { return nil }
        let sx = imageSize.width / window.width
        let sy = imageSize.height / window.height
        let left = ((viewport.minX - window.minX) * sx).rounded()
        let top = ((viewport.minY - window.minY) * sy).rounded()
        let right = ((viewport.maxX - window.minX) * sx).rounded()
        let bottom = ((viewport.maxY - window.minY) * sy).rounded()
        let rect = CGRect(x: left, y: top, width: right - left, height: bottom - top)
            .intersection(CGRect(origin: .zero, size: imageSize))
        guard !rect.isNull, rect.width >= 16, rect.height >= 16 else { return nil }
        return rect
    }

    /// Comble les coins transparents en prolongeant, ligne par ligne, le premier pixel opaque.
    /// - Parameter reach: distance maximale au bord, en pixels, sur laquelle un coin est corrigé.
    static func fillTransparentCorners(_ image: CGImage, reach: Int) -> CGImage {
        let width = image.width
        let height = image.height
        guard width >= 4, height >= 4, reach > 0 else { return image }

        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        var space = srgb
        if let imageSpace = image.colorSpace, imageSpace.model == .rgb { space = imageSpace }
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: bitmapInfo)
            ?? CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: srgb, bitmapInfo: bitmapInfo)
        guard let ctx = context else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = ctx.data else { return image }

        let bytesPerRow = ctx.bytesPerRow
        let pixels = data.bindMemory(to: UInt8.self, capacity: bytesPerRow * height)
        let reachX = min(reach, width / 2)
        let reachY = min(reach, height / 2)
        var changed = false

        /// Remplit la suite de pixels non opaques qui part du bord `edge` dans la direction `step`.
        func fill(row: UnsafeMutablePointer<UInt8>, edge: Int, step: Int) {
            var count = 0
            while count < reachX, row[(edge + count * step) * 4 + 3] < 255 { count += 1 }
            guard count > 0 else { return }
            let source = (edge + count * step) * 4
            // Au-delà de `reachX` ce n'est plus un coin arrondi : l'image est réellement transparente.
            guard row[source + 3] == 255 else { return }
            for i in 0..<count {
                let target = (edge + i * step) * 4
                for channel in 0..<4 { row[target + channel] = row[source + channel] }
            }
            changed = true
        }

        for y in Array(0..<reachY) + Array((height - reachY)..<height) {
            let row = pixels + y * bytesPerRow
            fill(row: row, edge: 0, step: 1)
            fill(row: row, edge: width - 1, step: -1)
        }
        return changed ? (ctx.makeImage() ?? image) : image
    }
}
