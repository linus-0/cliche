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

/// Nombre de pixels de l'appareil par unité de l'espace courant.
/// Sert à garder des ombres identiques à l'écran et à l'export.
func deviceScale(of ctx: CGContext) -> CGFloat {
    let t = ctx.userSpaceToDeviceSpaceTransform
    let determinant = abs(t.a * t.d - t.b * t.c)
    return determinant > 0 ? sqrt(determinant) : 1
}
