import AppKit
import SwiftUI

// MARK: - Couleur

struct RGBA: Equatable, Codable {
    var r: CGFloat
    var g: CGFloat
    var b: CGFloat
    var a: CGFloat

    init(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(CGFloat((hex >> 16) & 0xFF) / 255,
                  CGFloat((hex >> 8) & 0xFF) / 255,
                  CGFloat(hex & 0xFF) / 255,
                  alpha)
    }

    init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let value = UInt32(s, radix: 16) else { return nil }
        self.init(hex: value)
    }

    init(cgColor: CGColor) {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let converted = cgColor.converted(to: srgb, intent: .defaultIntent, options: nil) ?? cgColor
        let c = converted.components ?? []
        switch c.count {
        case 4...: self.init(c[0], c[1], c[2], c[3])
        case 3: self.init(c[0], c[1], c[2], 1)
        case 2: self.init(c[0], c[0], c[0], c[1])
        case 1: self.init(c[0], c[0], c[0], 1)
        default: self.init(0, 0, 0, 1)
        }
    }

    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var swiftUIColor: Color { Color(.sRGB, red: Double(r), green: Double(g), blue: Double(b), opacity: Double(a)) }
    var luminance: CGFloat { 0.299 * r + 0.587 * g + 0.114 * b }

    func withAlpha(_ value: CGFloat) -> RGBA { RGBA(r, g, b, value) }

    var hexString: String {
        func byte(_ v: CGFloat) -> UInt32 { UInt32(max(0, min(255, (v * 255).rounded()))) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }

    static let annotationPalette: [RGBA] = [
        RGBA(hex: 0xFF3B30), // rouge
        RGBA(hex: 0xFF9500), // orange
        RGBA(hex: 0xFFCC00), // jaune
        RGBA(hex: 0x34C759), // vert
        RGBA(hex: 0x0A84FF), // bleu
        RGBA(hex: 0xAF52DE), // violet
        RGBA(hex: 0x1C1C1E), // noir
        RGBA(hex: 0xFFFFFF)  // blanc
    ]

    /// Couleur du cache opaque.
    static let redaction = RGBA(hex: 0x111111)

    static let backgroundSolids: [RGBA] = [
        RGBA(hex: 0xFFFFFF),
        RGBA(hex: 0xE9E9EE),
        RGBA(hex: 0x1C1C1E)
    ]
}

// MARK: - Outils

enum Tool: String, CaseIterable, Identifiable, Codable {
    case select, rectangle, roundedRect, ellipse, arrow, text, focus, blur, pixelate, redact, step, pen, highlighter

    var id: String { rawValue }

    var label: String {
        switch self {
        case .select: return "Sélection"
        case .rectangle: return "Rectangle"
        case .roundedRect: return "Rectangle arrondi"
        case .ellipse: return "Ellipse"
        case .arrow: return "Flèche"
        case .text: return "Texte"
        case .focus: return "Focus (assombrit le reste)"
        case .blur: return "Flou"
        case .pixelate: return "Pixellisation"
        case .redact: return "Cache opaque"
        case .step: return "Étape numérotée"
        case .pen: return "Crayon"
        case .highlighter: return "Surligneur"
        }
    }

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .rectangle: return "rectangle"
        case .roundedRect: return "app"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .text: return "textformat"
        case .focus: return "viewfinder"
        case .blur: return "drop"
        case .pixelate: return "squareshape.split.3x3"
        case .redact: return "rectangle.fill"
        case .step: return "1.circle"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        }
    }

    /// Raccourci clavier (une lettre) dans l'éditeur.
    var key: String {
        switch self {
        case .select: return "v"
        case .rectangle: return "r"
        case .roundedRect: return "u"
        case .ellipse: return "e"
        case .arrow: return "a"
        case .text: return "t"
        case .focus: return "f"
        case .blur: return "b"
        case .pixelate: return "x"
        case .redact: return "m"
        case .step: return "n"
        case .pen: return "p"
        case .highlighter: return "h"
        }
    }

    /// Zones appliquées directement sur la capture (sous les autres annotations).
    var isRegion: Bool { self == .focus || self == .blur || self == .pixelate }

    /// Annotations définies par un rectangle redimensionnable par ses coins.
    var isRectBased: Bool {
        switch self {
        case .rectangle, .roundedRect, .ellipse, .focus, .blur, .pixelate, .redact: return true
        default: return false
        }
    }

    /// L'annotation utilise la couleur choisie. (Le cache opaque est toujours noir.)
    var usesColor: Bool { self != .select && self != .redact && !isRegion }

    /// L'annotation utilise la taille S / M / L / XL : épaisseur du trait, taille du texte,
    /// ou force du flou et de la pixellisation.
    var usesSize: Bool { self != .select && self != .focus && self != .redact }

    /// « Remplir » a un effet : fond translucide d'une forme, bulle colorée d'un texte.
    var usesFill: Bool {
        switch self {
        case .rectangle, .roundedRect, .ellipse, .text: return true
        default: return false
        }
    }

    /// Ce que règlent les tailles S / M / L / XL pour cet outil.
    var sizeHelp: String {
        switch self {
        case .text: return "Taille du texte"
        case .blur: return "Force du flou"
        case .pixelate: return "Taille des carreaux"
        case .step: return "Taille de la pastille"
        default: return "Épaisseur du trait"
        }
    }

    /// Aide affichée dans la barre du haut quand l'outil n'a aucun réglage.
    var hint: String? {
        switch self {
        case .select: return "Clique sur une annotation pour la déplacer ou changer son style."
        case .focus: return "Trace la zone à garder en lumière : le reste de la capture est assombri."
        case .redact: return "Cache opaque : ce qui est dessous est vraiment masqué, ce qu'un flou ne garantit pas."
        case .text: return "Entrée valide · ⌥↩ va à la ligne"
        default: return nil
        }
    }
}

// MARK: - Annotation

struct Annotation: Identifiable, Equatable, Codable {
    var id = UUID()
    var kind: Tool
    /// Formes et zones : rectangle. Texte : seule l'origine (coin haut-gauche) compte.
    var rect: CGRect = .zero
    /// Flèche : [départ, pointe]. Crayon / surligneur : tracé. Étape : [centre].
    var points: [CGPoint] = []
    var color: RGBA
    var size: Int
    var filled: Bool
    var text: String = ""
    var number: Int = 0
    /// Sur une vidéo : instants entre lesquels l'annotation est visible, en secondes de la vidéo d'origine
    /// (avant coupes et changements de vitesse). nil : depuis le début / jusqu'à la fin.
    var start: Double?
    var end: Double?

    mutating func translate(dx: CGFloat, dy: CGFloat) {
        rect = rect.offsetBy(dx: dx, dy: dy)
        points = points.map { $0.offsetBy(dx: dx, dy: dy) }
    }

    /// Vrai si l'annotation n'est visible que pendant un passage de la vidéo.
    var isTimed: Bool { start != nil || end != nil }

    /// Vrai si l'annotation est visible à l'instant `time` de la vidéo d'origine.
    func isVisible(at time: Double) -> Bool {
        if let start, time < start { return false }
        if let end, time >= end { return false }
        return true
    }

    /// Plus court passage pendant lequel une annotation peut être visible, en secondes.
    static let minimumDuration = 0.1

    /// Passages pendant lesquels l'ensemble des annotations visibles ne change pas, avec cet ensemble
    /// (les passages où aucune n'est visible sont omis). Sans annotation limitée dans le temps : un seul
    /// passage, toute la vidéo.
    static func epochs(of annotations: [Annotation]) -> [(start: Double?, end: Double?, visible: [Annotation])] {
        guard !annotations.isEmpty else { return [] }
        let times = Set(annotations.flatMap { [$0.start, $0.end].compactMap { $0 } }).sorted()
        guard !times.isEmpty else { return [(nil, nil, annotations)] }
        let bounds: [Double?] = [nil] + times.map { Optional($0) } + [nil]
        var result: [(start: Double?, end: Double?, visible: [Annotation])] = []
        for index in 0..<(bounds.count - 1) {
            let start = bounds[index]
            let end = bounds[index + 1]
            // Un instant pris à l'intérieur du passage.
            let sample: Double
            switch (start, end) {
            case (let start?, let end?): sample = (start + end) / 2
            case (let start?, nil): sample = start + 1
            case (nil, let end?): sample = end - 1
            case (nil, nil): sample = 0
            }
            let visible = annotations.filter { $0.isVisible(at: sample) }
            if !visible.isEmpty { result.append((start, end, visible)) }
        }
        return result
    }
}

/// Tailles en points ; multipliées par l'échelle de la capture (2 sur un écran Retina).
enum Metrics {
    private static func pick(_ values: [CGFloat], _ level: Int) -> CGFloat {
        values[max(0, min(values.count - 1, level))]
    }

    static func lineWidth(_ level: Int) -> CGFloat { pick([2, 4, 6, 10], level) }
    static func fontSize(_ level: Int) -> CGFloat { pick([16, 24, 36, 54], level) }
    static func stepDiameter(_ level: Int) -> CGFloat { pick([22, 30, 40, 56], level) }
    static func highlighterWidth(_ level: Int) -> CGFloat { pick([12, 18, 26, 36], level) }
    /// Rayon du flou et côté des carreaux de la pixellisation, selon la force choisie.
    static func blurRadius(_ level: Int) -> CGFloat { pick([8, 16, 28, 44], level) }
    static func pixelSize(_ level: Int) -> CGFloat { pick([6, 12, 20, 32], level) }
    /// Niveau ramené entre 0 (S) et 3 (XL).
    static func level(_ value: Int) -> Int { max(0, min(3, value)) }
}

// MARK: - Fond & cadre

enum Background: Equatable {
    case transparent
    case gradient(Int)
    case solid(RGBA)
    case image

    var storageString: String {
        switch self {
        case .transparent: return "transparent"
        case .gradient(let index): return "gradient:\(index)"
        case .solid(let color): return "solid:\(color.hexString)"
        case .image: return "image"
        }
    }

    init(storage: String) {
        if storage == "transparent" {
            self = .transparent
        } else if storage == "image" {
            self = .image
        } else if storage.hasPrefix("gradient:"), let index = Int(storage.dropFirst(9)), GradientPreset.all.indices.contains(index) {
            self = .gradient(index)
        } else if storage.hasPrefix("solid:"), let color = RGBA(hexString: String(storage.dropFirst(6))) {
            self = .solid(color)
        } else {
            self = .gradient(0)
        }
    }
}

/// Enregistré sous la même forme que dans les réglages : « gradient:3 », « solid:#1C1C1E »…
extension Background: Codable {
    init(from decoder: Decoder) throws {
        self.init(storage: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(storageString)
    }
}

/// Réglages du cadre autour de la capture.
struct FrameStyle: Equatable, Codable {
    var background: Background = .gradient(0)
    /// Image de fond perso (identifiant dans `BackgroundLibrary`), quand `background` vaut `.image`.
    var backgroundImageID: String?
    /// Marge autour de la capture, en points.
    var padding: Double = 64
    var cornerRadius: Double = 12
    /// Force de l'ombre, de 0 à 1.
    var shadow: Double = 0.5
    var aspect: AspectPreset = .auto
}

struct GradientPreset {
    let name: String
    let colors: [RGBA]

    static let all: [GradientPreset] = [
        GradientPreset(name: "Aurore", colors: [RGBA(hex: 0xFF9A8B), RGBA(hex: 0xFF6A88), RGBA(hex: 0xFF99AC)]),
        GradientPreset(name: "Lavande", colors: [RGBA(hex: 0xA18CD1), RGBA(hex: 0xFBC2EB)]),
        GradientPreset(name: "Océan", colors: [RGBA(hex: 0x4FACFE), RGBA(hex: 0x00F2FE)]),
        GradientPreset(name: "Menthe", colors: [RGBA(hex: 0x84FAB0), RGBA(hex: 0x8FD3F4)]),
        GradientPreset(name: "Pêche", colors: [RGBA(hex: 0xFFECD2), RGBA(hex: 0xFCB69F)]),
        GradientPreset(name: "Coucher de soleil", colors: [RGBA(hex: 0xFA709A), RGBA(hex: 0xFEE140)]),
        GradientPreset(name: "Violet électrique", colors: [RGBA(hex: 0x7F00FF), RGBA(hex: 0xE100FF)]),
        GradientPreset(name: "Ciel", colors: [RGBA(hex: 0xA1C4FD), RGBA(hex: 0xC2E9FB)]),
        GradientPreset(name: "Indigo", colors: [RGBA(hex: 0x667EEA), RGBA(hex: 0x764BA2)]),
        GradientPreset(name: "Forêt", colors: [RGBA(hex: 0x134E5E), RGBA(hex: 0x71B280)]),
        GradientPreset(name: "Nuit", colors: [RGBA(hex: 0x0F2027), RGBA(hex: 0x203A43), RGBA(hex: 0x2C5364)]),
        GradientPreset(name: "Graphite", colors: [RGBA(hex: 0x4B4B4B), RGBA(hex: 0x111111)])
    ]
}

enum AspectPreset: String, CaseIterable, Identifiable, Codable {
    case auto, wide, classic, square, photo, portrait

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Automatique"
        case .wide: return "16:9 — Paysage"
        case .classic: return "4:3"
        case .square: return "1:1 — Carré"
        case .photo: return "3:2"
        case .portrait: return "9:16 — Story"
        }
    }

    var ratio: CGFloat? {
        switch self {
        case .auto: return nil
        case .wide: return 16.0 / 9.0
        case .classic: return 4.0 / 3.0
        case .square: return 1
        case .photo: return 3.0 / 2.0
        case .portrait: return 9.0 / 16.0
        }
    }
}
