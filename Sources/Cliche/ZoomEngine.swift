import CoreGraphics
import Foundation

// Zooms d'un enregistrement d'écran : création automatique à partir des clics, puis trajectoire
// de la « caméra » (échelle et centre de la vue) à chaque instant.
// Temps source en secondes, positions normalisées (voir RecordingModel.swift).

// MARK: - Zooms automatiques

enum AutoZoom {
    /// Avance minimale du zoom sur le premier clic.
    static let minimumLead = 0.3
    /// Durée minimale d'un zoom.
    static let minimumLength = 0.3

    /// Avance du zoom sur le premier clic : assez pour que la vue soit presque arrivée quand il a lieu
    /// (environ 0,4 s avec les réglages d'origine, davantage si l'entrée est lente).
    static func lead(for settings: ZoomSettings) -> Double {
        min(max(minimumLead, 0.6 * settings.easeIn), 1)
    }

    /// Un zoom par groupe de clics rapprochés. Segments triés, sans chevauchement.
    static func segments(clicks: [CursorClick], duration: Double, settings: ZoomSettings) -> [ZoomSegment] {
        guard duration.isFinite, duration >= minimumLength else { return [] }
        let usable = clicks.filter { $0.t >= 0 && $0.t <= duration }.sorted { $0.t < $1.t }

        // Clics séparés de `mergeGap` au plus : même groupe.
        var groups: [(first: CursorClick, last: CursorClick)] = []
        for click in usable {
            if let current = groups.last, click.t - current.last.t <= settings.mergeGap {
                groups[groups.count - 1].last = click
            } else {
                groups.append((click, click))
            }
        }

        // En dessous de cet écart, la vue n'aurait pas le temps de ressortir puis de rentrer proprement.
        let roundTrip = max(settings.easeOut, 0) + max(settings.easeIn, 0)
        let lead = lead(for: settings)
        var result: [ZoomSegment] = []
        for group in groups {
            var start = max(0, group.first.t - lead)
            var end = min(duration, group.last.t + max(settings.hold, 0))
            if end - start < minimumLength {
                end = min(duration, start + minimumLength)
                start = max(0, end - minimumLength)
            }
            if let previous = result.last, start - previous.end < roundTrip || start <= previous.end {
                result[result.count - 1].end = max(previous.end, end)
            } else {
                result.append(ZoomSegment(start: start, end: end, scale: settings.scale, followsCursor: true,
                                          centerX: MotionMath.clamp(group.first.x, 0, 1),
                                          centerY: MotionMath.clamp(group.first.y, 0, 1),
                                          isAutomatic: true))
            }
        }
        return result
    }
}

// MARK: - État de la caméra

struct CameraState: Equatable {
    /// Agrandissement, ≥ 1.
    var scale: Double
    /// Centre visé, normalisé.
    var centerX: Double
    var centerY: Double

    /// Partie de l'image visible : rectangle normalisé de côté 1/scale, toujours contenu dans 0…1.
    var viewport: CGRect {
        let side = 1 / max(scale, 1)
        return CGRect(x: MotionMath.clamp(centerX - side / 2, 0, 1 - side),
                      y: MotionMath.clamp(centerY - side / 2, 0, 1 - side),
                      width: side, height: side)
    }

    static let identity = CameraState(scale: 1, centerX: 0.5, centerY: 0.5)
}

// MARK: - Trajectoire de la caméra

/// Trajectoire de la vue, calculée une fois sur une grille régulière puis lue par interpolation.
///
/// La vue est décrite par son échelle et par un « point d'ancrage » : le point de l'image qui garde
/// la même place relative dans la vue, donc celui vers lequel on zoome. Avec une ancre dans 0…1,
/// la vue reste dans l'image à toutes les échelles et contient toujours la vue du zoom complet :
/// lisser l'échelle et l'ancre séparément ne fait donc jamais sortir la vue, sans aucune butée.
struct CameraPath {
    /// Cadence de la grille, en points par seconde.
    static let sampleRate = 120.0
    /// L'échelle a parcouru 98 % du chemin au bout de `easeIn` (ou `easeOut`).
    private static let settle = 7.5
    /// Zone de confort quand `follow` vaut 0, en fraction de la demi-vue.
    private static let comfortZone = 0.6
    /// Garde-fou : écart maximal entre le curseur et le centre de la vue, en fraction de la demi-vue,
    /// et largeur de la zone où il commence à agir.
    private static let safetyLimit = 0.82
    private static let safetyKnee = 0.18
    private static let safetyFade = 0.25

    /// Un zoom prêt à simuler.
    private struct Span {
        var start: Double
        var end: Double
        var logScale: Double
        /// Côté de la vue au zoom complet (1/scale).
        var side: Double
        var follows: Bool
        /// Jusque-là, la vue vise le point du clic ; ensuite elle suit la souris.
        var followStart: Double
        var centerX: Double
        var centerY: Double

        var half: Double { side / 2 }

        /// Centre de vue ramené dans l'image, au zoom complet.
        func bounded(_ center: Double) -> Double {
            MotionMath.clamp(center, half, 1 - half)
        }

        /// Ancre qui donne ce centre au zoom complet, et inversement.
        func anchor(center: Double) -> Double { (center - half) / (1 - side) }
        func center(anchor: Double) -> Double { anchor * (1 - side) + half }
    }

    private let step: Double
    /// ln(échelle), ancre x et ancre y sur la grille. Vides s'il n'y a aucun zoom.
    private let zoom: [Double]
    private let anchorX: [Double]
    private let anchorY: [Double]

    init(segments: [ZoomSegment], cursor: CursorPath?, settings: ZoomSettings, duration: Double) {
        let grid = MotionMath.grid(duration: duration, rate: Self.sampleRate)
        step = grid.step
        let followed = cursor.flatMap { $0.isEmpty ? nil : $0 }
        let spans = settings.enabled
            ? Self.spans(from: segments, hasCursor: followed != nil, lead: AutoZoom.lead(for: settings),
                         duration: grid.duration)
            : []
        guard !spans.isEmpty else {
            zoom = []
            anchorX = []
            anchorY = []
            return
        }
        let easeIn = max(settings.easeIn, 0.05)
        let easeOut = max(settings.easeOut, 0.05)

        zoom = Self.simulateZoom(spans, count: grid.count, step: step, easeIn: easeIn, easeOut: easeOut)

        var x = [Double](repeating: 0.5, count: grid.count)
        var y = [Double](repeating: 0.5, count: grid.count)
        Self.aim(spans, cursor: followed, follow: MotionMath.clamp(settings.follow, 0, 1),
                 easeOut: easeOut, step: step, x: &x, y: &y)
        // Lissage sans retard : la vue part un peu avant la souris et s'arrête avec elle.
        let panTime = MotionMath.clamp(0.16 * easeIn, 0.04, 0.3)
        MotionMath.smoothBothWays(&x, timeConstant: panTime, step: step)
        MotionMath.smoothBothWays(&y, timeConstant: panTime, step: step)
        if let followed {
            Self.keepCursorVisible(spans, cursor: followed, step: step, x: &x, y: &y)
        }
        anchorX = x
        anchorY = y
    }

    func state(at t: Double) -> CameraState {
        guard !zoom.isEmpty else { return .identity }
        let logScale = MotionMath.sample(zoom, at: t, step: step)
        guard logScale > 0 else { return .identity }
        let scale = exp(logScale)
        let spread = 1 - 1 / scale
        return CameraState(scale: scale,
                           centerX: 0.5 + (MotionMath.sample(anchorX, at: t, step: step) - 0.5) * spread,
                           centerY: 0.5 + (MotionMath.sample(anchorY, at: t, step: step) - 0.5) * spread)
    }

    /// Vitesse de la vue à l'instant `t` : déplacement du centre du viewport en unités normalisées
    /// par seconde, et vitesse de zoom en d(ln scale)/dt. Sert au flou de mouvement.
    func velocity(at t: Double) -> (dx: Double, dy: Double, zoom: Double) {
        guard !zoom.isEmpty else { return (0, 0, 0) }
        // Différence centrée sur un pas de grille : continue d'un instant à l'autre.
        let before = state(at: t - step / 2)
        let after = state(at: t + step / 2)
        return ((after.centerX - before.centerX) / step,
                (after.centerY - before.centerY) / step,
                (log(after.scale) - log(before.scale)) / step)
    }

    // MARK: Calculs internes

    /// Zooms utilisables : triés, sans chevauchement, bornés à la durée.
    private static func spans(from segments: [ZoomSegment], hasCursor: Bool, lead: Double,
                              duration: Double) -> [Span] {
        var result: [Span] = []
        for segment in segments.sorted(by: { $0.start < $1.start }) {
            guard segment.scale.isFinite, segment.scale > 1.001 else { continue }
            let start = max(segment.start, result.last?.end ?? 0, 0)
            let end = min(segment.end, duration)
            guard end > start else { continue }
            let side = 1 / min(segment.scale, 100)
            var span = Span(start: start, end: end, logScale: -log(side), side: side,
                            follows: segment.followsCursor && hasCursor,
                            followStart: min(start + lead, end),
                            centerX: 0.5, centerY: 0.5)
            span.centerX = span.bounded(segment.centerX.isFinite ? segment.centerX : 0.5)
            span.centerY = span.bounded(segment.centerY.isFinite ? segment.centerY : 0.5)
            result.append(span)
        }
        return result
    }

    /// Premier point de la grille situé à l'instant `t` ou après.
    private static func index(_ t: Double, step: Double, count: Int) -> Int {
        min(max(Int((min(max(t, 0), Double(count) * step) / step).rounded(.up)), 0), count)
    }

    /// Échelle (en logarithme) au fil du temps : trois filtres du premier ordre en cascade poursuivent
    /// l'échelle du zoom en cours (ou 1 hors zoom). Vitesse et accélération restent continues,
    /// même quand un zoom en interrompt un autre, et l'échelle ne dépasse jamais sa cible.
    private static func simulateZoom(_ spans: [Span], count: Int, step: Double,
                                     easeIn: Double, easeOut: Double) -> [Double] {
        var values = [Double](repeating: 0, count: count)
        let rateIn = settle / easeIn
        let rateOut = settle / easeOut
        // La cadence elle-même change en douceur, sinon la vitesse sauterait quand un zoom
        // commence pendant la sortie du précédent.
        let rateBlend = 1 - exp(-step / 0.08)
        var rate = rateIn
        var gain = 1 - exp(-rate * step)
        var s1 = 0.0
        var s2 = 0.0
        var s3 = 0.0
        var current = 0
        values.withUnsafeMutableBufferPointer { buffer in
            for i in 0..<count {
                buffer[i] = s3
                let t = Double(i) * step
                while current < spans.count, spans[current].end <= t { current += 1 }
                let inside = current < spans.count && spans[current].start <= t
                let target = inside ? spans[current].logScale : 0
                let wanted = inside ? rateIn : rateOut
                if rate != wanted {
                    let resting = abs(s1 - s3) < 1e-9 && abs(s2 - s3) < 1e-9
                    rate = resting || abs(wanted - rate) < 1e-6 ? wanted : rate + (wanted - rate) * rateBlend
                    gain = 1 - exp(-rate * step)
                }
                s1 += (target - s1) * gain
                s2 += (s1 - s2) * gain
                s3 += (s2 - s3) * gain
                // Fin de la sortie : retour exact à l'identité (écart invisible, un millionième).
                if !inside, s1 < 1e-6, s2 < 1e-6, s3 < 1e-6 {
                    s1 = 0
                    s2 = 0
                    s3 = 0
                }
            }
        }
        return values
    }

    /// Ancre visée à chaque instant, avant lissage. Dans un zoom : le point du clic, puis la souris
    /// gardée dans la zone de confort. Entre deux zooms : l'ancre du précédent, puis celle du suivant.
    private static func aim(_ spans: [Span], cursor: CursorPath?, follow: Double, easeOut: Double,
                            step: Double, x: inout [Double], y: inout [Double]) {
        let count = x.count
        var filled = 0
        var heldX = 0.5
        var heldY = 0.5
        for (number, span) in spans.enumerated() {
            // On change de cible quand la vue est la moins zoomée : au milieu du temps de repos,
            // ou au début du zoom suivant s'il arrive pendant la sortie.
            var switchIndex = 0
            if number > 0 {
                let previous = spans[number - 1]
                let switchTime = min((previous.end + easeOut + span.start) / 2, span.start)
                switchIndex = max(index(switchTime, step: step, count: count), filled)
            }
            for i in filled..<switchIndex {
                x[i] = heldX
                y[i] = heldY
            }
            let first = max(index(span.start, step: step, count: count), switchIndex)
            let last = max(index(span.end, step: step, count: count), first)
            var centerX = span.centerX
            var centerY = span.centerY
            heldX = span.anchor(center: centerX)
            heldY = span.anchor(center: centerY)
            for i in switchIndex..<first {
                x[i] = heldX
                y[i] = heldY
            }
            // À 0, la vue ne bouge que si la souris sort de la zone ; à 1, la zone est réduite à un point.
            let zone = (1 - follow) * comfortZone * span.half
            for i in first..<last {
                let t = Double(i) * step
                if span.follows, t >= span.followStart, let position = cursor?.position(at: t) {
                    let cursorX = MotionMath.clamp(position.x, 0, 1)
                    let cursorY = MotionMath.clamp(position.y, 0, 1)
                    centerX = span.bounded(MotionMath.clamp(centerX, cursorX - zone, cursorX + zone))
                    centerY = span.bounded(MotionMath.clamp(centerY, cursorY - zone, cursorY + zone))
                }
                x[i] = span.anchor(center: centerX)
                y[i] = span.anchor(center: centerY)
            }
            heldX = span.anchor(center: centerX)
            heldY = span.anchor(center: centerY)
            filled = last
        }
        for i in filled..<count {
            x[i] = heldX
            y[i] = heldY
        }
    }

    /// Garde-fou après lissage : si la souris file plus vite que la vue, on rapproche la vue juste
    /// assez pour que le curseur reste visible. La correction démarre progressivement (pas de rupture
    /// de vitesse) et n'agit pas tant que le curseur est loin du bord de la vue.
    private static func keepCursorVisible(_ spans: [Span], cursor: CursorPath, step: Double,
                                          x: inout [Double], y: inout [Double]) {
        let count = x.count
        for (number, span) in spans.enumerated() where span.follows {
            let nextStart = number + 1 < spans.count ? spans[number + 1].start : Double.infinity
            let fadeEnd = min(span.end + safetyFade, nextStart)
            let limit = safetyLimit * span.half
            let knee = safetyKnee * span.half

            func corrected(_ anchor: Double, _ cursor: Double) -> Double {
                let center = span.center(anchor: anchor)
                // Près d'un bord de l'image, c'est le bord qui arrête la vue : pas de contrainte de ce côté.
                let low = min(cursor - limit, 1 - span.half)
                let high = max(cursor + limit, span.half)
                var moved = center + softExcess(low - center, knee: knee)
                moved -= softExcess(moved - high, knee: knee)
                return span.anchor(center: span.bounded(moved))
            }

            let first = index(span.followStart, step: step, count: count)
            let last = index(fadeEnd, step: step, count: count)
            guard first < last else { continue }
            for i in first..<last {
                let t = Double(i) * step
                guard let position = cursor.position(at: t) else { break }
                let weight = MotionMath.smoothstep((t - span.followStart) / safetyFade)
                    * (1 - MotionMath.smoothstep((t - (fadeEnd - safetyFade)) / safetyFade))
                x[i] += (corrected(x[i], MotionMath.clamp(position.x, 0, 1)) - x[i]) * weight
                y[i] += (corrected(y[i], MotionMath.clamp(position.y, 0, 1)) - y[i]) * weight
            }
        }
    }

    /// Dépassement « adouci » : 0 tant que `x` ≤ −knee, `x` au-delà de +knee, raccord arrondi entre les deux.
    private static func softExcess(_ x: Double, knee: Double) -> Double {
        if x <= -knee { return 0 }
        if x >= knee { return x }
        return (x + knee) * (x + knee) / (4 * knee)
    }
}
