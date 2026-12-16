import CoreGraphics
import Foundation

extension CGPoint {
    func offsetBy(dx: CGFloat, dy: CGFloat) -> CGPoint {
        CGPoint(x: x + dx, y: y + dy)
    }

    func distance(to other: CGPoint) -> CGFloat {
        hypot(other.x - x, other.y - y)
    }
}

extension CGRect {
    /// Rectangle normalisé défini par deux coins opposés.
    init(from a: CGPoint, to b: CGPoint) {
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// Coins dans l'ordre : haut-gauche, haut-droite, bas-droite, bas-gauche (repère avec y vers le bas).
    var cornerPoints: [CGPoint] {
        [
            CGPoint(x: minX, y: minY),
            CGPoint(x: maxX, y: minY),
            CGPoint(x: maxX, y: maxY),
            CGPoint(x: minX, y: maxY)
        ]
    }
}

/// Distance d'un point à un segment [a, b].
func segmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x
    let dy = b.y - a.y
    let lengthSquared = dx * dx + dy * dy
    if lengthSquared == 0 {
        return hypot(p.x - a.x, p.y - a.y)
    }
    var t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared
    t = max(0, min(1, t))
    return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
}

/// Chemin de rectangle arrondi qui ne plante jamais (rayon borné à la taille du rectangle).
func roundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    let r = rect.standardized
    let clamped = max(0, min(radius, r.width / 2, r.height / 2))
    if clamped <= 0.01 {
        return CGPath(rect: r, transform: nil)
    }
    return CGPath(roundedRect: r, cornerWidth: clamped, cornerHeight: clamped, transform: nil)
}

/// Rapport entre l'étendue d'un coin continu et son rayon : la courbe commence à 1,528 × r du sommet.
let continuousCornerReach: CGFloat = 1.52866483

/// Rectangle aux coins continus (« squircle »), comme les icônes et les fenêtres d'Apple : la courbure
/// s'installe progressivement au lieu de commencer d'un coup, ce qui donne un arrondi plus doux.
/// À rayon égal, le coin est aussi profond qu'un arc de cercle (à 45°), mais il s'étend plus loin sur les bords.
/// Le rayon est borné pour que deux coins ne se chevauchent jamais.
func continuousRoundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    let b = rect.standardized
    let r = max(0, min(radius, min(b.width, b.height) / (2 * continuousCornerReach)))
    guard r > 0.01 else { return CGPath(rect: b, transform: nil) }
    let path = CGMutablePath()
    // Un coin, décrit pour le coin haut-droit dans un repère où x part du sommet vers l'intérieur le long du
    // bord horizontal et y le long du bord vertical. `point(a, b)` le place sur le coin voulu.
    func corner(_ point: (CGFloat, CGFloat) -> CGPoint) {
        path.addLine(to: point(continuousCornerReach * r, 0))
        path.addCurve(to: point(0.63149399 * r, 0.07491100 * r),
                      control1: point(1.08849296 * r, 0), control2: point(0.86840694 * r, 0))
        path.addCurve(to: point(0.07491100 * r, 0.63149399 * r),
                      control1: point(0.37282392 * r, 0.16905899 * r), control2: point(0.16905899 * r, 0.37282392 * r))
        path.addCurve(to: point(0, continuousCornerReach * r),
                      control1: point(0, 0.86840694 * r), control2: point(0, 1.08849296 * r))
    }
    path.move(to: CGPoint(x: b.minX + continuousCornerReach * r, y: b.minY))
    corner { a, c in CGPoint(x: b.maxX - a, y: b.minY + c) }   // haut droit (minY = haut si y vers le bas)
    corner { a, c in CGPoint(x: b.maxX - c, y: b.maxY - a) }   // bas droit
    corner { a, c in CGPoint(x: b.minX + a, y: b.maxY - c) }   // bas gauche
    corner { a, c in CGPoint(x: b.minX + c, y: b.minY + a) }   // haut gauche
    path.closeSubpath()
    return path
}

/// Nombre de pixels de l'appareil par unité de l'espace courant.
/// Sert à garder des ombres identiques à l'écran et à l'export.
func deviceScale(of ctx: CGContext) -> CGFloat {
    let t = ctx.userSpaceToDeviceSpaceTransform
    let determinant = abs(t.a * t.d - t.b * t.c)
    return determinant > 0 ? sqrt(determinant) : 1
}
