import CoreGraphics
import Foundation

// Curseur redessiné au montage : trajectoire lissée, opacité, forme et effets de clic.
// Tout est calculé une fois à la création, puis lu par interpolation.
// Temps source en secondes, positions normalisées (voir RecordingModel.swift).

/// Petits outils de calcul communs au curseur et à la caméra.
enum MotionMath {
    /// Courbe en S : 0 avant 0, 1 après 1, départ et arrivée sans à-coup.
    static func smoothstep(_ x: Double) -> Double {
        let u = min(max(x, 0), 1)
        return u * u * (3 - 2 * u)
    }

    static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        min(max(value, low), high)
    }

    /// Nombre d'éléments dont le temps est ≤ `t`, dans un tableau trié par temps.
    static func count<Element>(in items: [Element], upTo t: Double, time: (Element) -> Double) -> Int {
        var low = 0
        var high = items.count
        while low < high {
            let middle = (low + high) / 2
            if time(items[middle]) <= t { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// Grille régulière couvrant 0…`duration` : nombre de points et pas, en secondes.
    static func grid(duration: Double, rate: Double) -> (count: Int, step: Double, duration: Double) {
        let length = duration.isFinite && duration > 0 ? duration : 0
        // Au-delà de quelques heures, on élargit le pas plutôt que d'allonger la grille.
        let intervals = max(1, min(Int((length * rate).rounded(.up)), 2_000_000))
        let step = max(length / Double(intervals), 1 / rate)
        return (intervals + 1, step, length)
    }

    /// Valeur interpolée à l'instant `t` dans un tableau échantillonné tous les `step`.
    static func sample(_ values: [Double], at t: Double, step: Double) -> Double {
        let last = values.count - 1
        let position = t.isNaN ? 0 : min(max(t / step, 0), Double(last))
        let index = min(Int(position), max(last - 1, 0))
        let fraction = position - Double(index)
        let next = min(index + 1, last)
        return values[index] + (values[next] - values[index]) * fraction
    }

    /// Passe-bas à phase nulle : un filtre du premier ordre appliqué dans un sens puis dans l'autre,
    /// `passes` fois. Le résultat est lissé sans être retardé. Avant le début et après la fin,
    /// le signal est supposé immobile.
    static func smoothBothWays(_ values: inout [Double], timeConstant: Double, step: Double, passes: Int = 2) {
        guard values.count > 1, timeConstant > 0, step > 0 else { return }
        let k = 1 - exp(-step / timeConstant)
        values.withUnsafeMutableBufferPointer { buffer in
            let last = buffer.count - 1
            for _ in 0..<passes {
                let endValue = buffer[last]
                var state = buffer[0]
                for i in 0...last {
                    state += (buffer[i] - state) * k
                    buffer[i] = state
                }
                // État qu'aurait le filtre retour s'il arrivait de l'infini sur un signal immobile.
                state = (state + endValue) / 2
                var i = last
                while i >= 0 {
                    state += (buffer[i] - state) * k
                    buffer[i] = state
                    i -= 1
                }
            }
        }
    }
}

/// Onde affichée autour d'un clic.
struct ClickPulse: Equatable {
    /// Position normalisée du clic.
    var x: Double
    var y: Double
    /// 0 (vient d'avoir lieu) … 1 (l'onde a fini).
    var progress: Double
}

struct CursorPath {
    /// Cadence de la grille de positions lissées, en points par seconde.
    static let sampleRate = 120.0
    /// Constante de temps du lissage quand `smoothing` vaut 1, en secondes.
    static let maximumTimeConstant = 0.25
    /// Durée d'une onde de clic.
    static let pulseDuration = 0.45
    /// Taille du curseur au moment du clic.
    static let pressedScale = 0.85
    /// Le curseur rétrécit juste avant le clic, puis reprend sa taille.
    static let pressAttack = 0.05
    static let pressRelease = 0.2
    /// Fondus du curseur qui disparaît à l'arrêt.
    static let fadeOutDuration = 0.25
    static let fadeInDuration = 0.12
    /// Déplacement (normalisé) en dessous duquel la souris est considérée comme immobile.
    static let idleTolerance = 0.002
    /// Lissage gardé tout près d'un clic : juste de quoi gommer le tremblement.
    private static let lightTimeConstant = 0.03
    /// Durée du raccord qui amène le curseur exactement sur la cible cliquée.
    private static let correctionWindow = 0.12

    /// Petit décalage ajouté autour d'un clic pour que le curseur passe exactement sur la cible.
    private struct Correction {
        var t: Double
        var dx: Double
        var dy: Double
    }

    /// Période sans mouvement ni clic, une fois le délai écoulé. `end` : instant où la souris rebouge.
    private struct IdlePeriod {
        var start: Double
        var end: Double
    }

    private let raw: CursorTrack
    private let clicks: [CursorClick]
    private let shapeChanges: [CursorShapeChange]
    private let settings: CursorSettings
    private let step: Double
    /// Positions lissées sur la grille ; vides si le lissage est nul (on lit alors la piste brute).
    private let gridX: [Double]
    private let gridY: [Double]
    private let corrections: [Correction]
    private let idlePeriods: [IdlePeriod]

    init(track: CursorTrack, settings: CursorSettings, duration: Double) {
        self.settings = settings
        raw = CursorTrack(samples: track.samples)
        clicks = track.clicks.filter { $0.t.isFinite }.sorted { $0.t < $1.t }
        shapeChanges = track.shapeChanges.sorted { $0.t < $1.t }

        let grid = MotionMath.grid(duration: duration, rate: Self.sampleRate)
        step = grid.step
        let timeConstant = Self.maximumTimeConstant * MotionMath.clamp(settings.smoothing, 0, 1)

        if track.samples.isEmpty || timeConstant <= 0 {
            gridX = []
            gridY = []
            corrections = []
        } else {
            var xs = [Double](repeating: 0, count: grid.count)
            var ys = [Double](repeating: 0, count: grid.count)
            Self.resample(track.samples, step: step, x: &xs, y: &ys)
            var lightX = xs
            var lightY = ys
            // Deux allers-retours de constante τ/√2 : même largeur qu'un seul de constante τ,
            // mais un noyau plus rond qui gomme mieux le tremblement de la main.
            let perPass = timeConstant / 2.0.squareRoot()
            MotionMath.smoothBothWays(&xs, timeConstant: perPass, step: step)
            MotionMath.smoothBothWays(&ys, timeConstant: perPass, step: step)

            // Le lissage arrondit les virages et ferait passer le curseur à côté de ce qu'on clique.
            // Autour de chaque clic, on revient donc progressivement vers la trajectoire réelle
            // (à peine lissée) : le curseur arrive sur la cible et y reste, sans la dépasser.
            let light = Self.lightTimeConstant / 2.0.squareRoot()
            if !clicks.isEmpty, light < perPass {
                MotionMath.smoothBothWays(&lightX, timeConstant: light, step: step)
                MotionMath.smoothBothWays(&lightY, timeConstant: light, step: step)
                let window = 0.15 + 1.5 * timeConstant
                // Part de la trajectoire lissée gardée à chaque instant (1 loin de tout clic, 0 au clic).
                var kept = [Double](repeating: 1, count: grid.count)
                for click in clicks {
                    let from = max(click.t - window, 0)
                    let to = min(click.t + window, Double(grid.count - 1) * step)
                    guard from <= to else { continue }
                    let first = Int((from / step).rounded(.up))
                    let last = min(Int(to / step), grid.count - 1)
                    guard first <= last else { continue }
                    for i in first...last {
                        kept[i] *= MotionMath.smoothstep(abs(Double(i) * step - click.t) / window)
                    }
                }
                for i in 0..<grid.count where kept[i] < 1 {
                    xs[i] = lightX[i] + (xs[i] - lightX[i]) * kept[i]
                    ys[i] = lightY[i] + (ys[i] - lightY[i]) * kept[i]
                }
            }
            gridX = xs
            gridY = ys

            // Dernier écart (infime) entre la grille et la position brute à l'instant exact du clic.
            var list: [Correction] = []
            for click in clicks {
                if let previous = list.last, click.t - previous.t < 0.001 { continue }
                guard let target = raw.rawPosition(at: click.t) else { continue }
                let smoothX = MotionMath.sample(xs, at: click.t, step: step)
                let smoothY = MotionMath.sample(ys, at: click.t, step: step)
                list.append(Correction(t: click.t, dx: target.x - smoothX, dy: target.y - smoothY))
            }
            corrections = list
        }

        if settings.visible, settings.hideWhenIdle, !track.samples.isEmpty {
            idlePeriods = Self.idlePeriods(samples: track.samples, clicks: clicks,
                                           delay: max(settings.idleDelay, Self.fadeInDuration))
        } else {
            idlePeriods = []
        }
    }

    /// Aucune position enregistrée.
    var isEmpty: Bool { raw.samples.isEmpty }

    /// Position lissée, normalisée ; nil si la piste est vide.
    func position(at t: Double) -> CGPoint? {
        guard !isEmpty else { return nil }
        guard !gridX.isEmpty else { return raw.rawPosition(at: t) }
        let offset = correction(at: t)
        return CGPoint(x: MotionMath.sample(gridX, at: t, step: step) + offset.dx,
                       y: MotionMath.sample(gridY, at: t, step: step) + offset.dy)
    }

    /// Opacité du curseur, de 0 à 1.
    func opacity(at t: Double) -> Double {
        guard settings.visible, !isEmpty else { return 0 }
        let index = MotionMath.count(in: idlePeriods, upTo: t) { $0.start } - 1
        guard index >= 0 else { return 1 }
        let period = idlePeriods[index]
        let hidden: Double
        if t <= period.end {
            hidden = MotionMath.smoothstep((t - period.start) / Self.fadeOutDuration)
        } else {
            // La souris a rebougé : on repart de l'opacité atteinte, sans saut.
            hidden = MotionMath.smoothstep((period.end - period.start) / Self.fadeOutDuration)
                * (1 - MotionMath.smoothstep((t - period.end) / Self.fadeInDuration))
        }
        return 1 - hidden
    }

    /// Forme en vigueur à l'instant `t` ; nil avant le premier changement de forme.
    func shapeID(at t: Double) -> Int? {
        let index = MotionMath.count(in: shapeChanges, upTo: t) { $0.t } - 1
        return index >= 0 ? shapeChanges[index].shape : nil
    }

    /// Ondes de clic en cours, de la plus ancienne à la plus récente.
    func pulses(at t: Double) -> [ClickPulse] {
        guard settings.clickEffect else { return [] }
        var result: [ClickPulse] = []
        var index = MotionMath.count(in: clicks, upTo: t - Self.pulseDuration) { $0.t }
        while index < clicks.count, clicks[index].t <= t {
            let click = clicks[index]
            result.append(ClickPulse(x: click.x, y: click.y, progress: (t - click.t) / Self.pulseDuration))
            index += 1
        }
        return result
    }

    /// 1 normalement ; le curseur rétrécit au moment d'un clic puis reprend sa taille en douceur.
    func pressScale(at t: Double) -> Double {
        var pressed = 0.0
        var index = MotionMath.count(in: clicks, upTo: t - Self.pressRelease) { $0.t }
        while index < clicks.count, clicks[index].t <= t + Self.pressAttack {
            let elapsed = t - clicks[index].t
            let amount = elapsed < 0
                ? MotionMath.smoothstep(1 + elapsed / Self.pressAttack)
                : 1 - MotionMath.smoothstep(elapsed / Self.pressRelease)
            pressed = max(pressed, amount)
            index += 1
        }
        return 1 - (1 - Self.pressedScale) * pressed
    }

    // MARK: Calculs internes

    /// Positions brutes relevées sur la grille (interpolées entre deux mesures).
    private static func resample(_ samples: [CursorSample], step: Double, x: inout [Double], y: inout [Double]) {
        var j = 0
        for i in 0..<x.count {
            let t = Double(i) * step
            while j + 1 < samples.count, samples[j + 1].t <= t { j += 1 }
            let a = samples[j]
            if t <= a.t || j + 1 >= samples.count {
                x[i] = a.x
                y[i] = a.y
            } else {
                let b = samples[j + 1]
                let k = b.t > a.t ? (t - a.t) / (b.t - a.t) : 0
                x[i] = a.x + (b.x - a.x) * k
                y[i] = a.y + (b.y - a.y) * k
            }
        }
    }

    /// Décalage à ajouter à la grille : celui du clic à l'instant du clic, puis fondu vers zéro
    /// de part et d'autre (ou vers celui du clic voisin s'il est proche).
    private func correction(at t: Double) -> (dx: Double, dy: Double) {
        guard !corrections.isEmpty else { return (0, 0) }
        let after = MotionMath.count(in: corrections, upTo: t) { $0.t }
        var dx = 0.0
        var dy = 0.0
        if after > 0 {
            let current = corrections[after - 1]
            let window = after < corrections.count
                ? min(Self.correctionWindow, corrections[after].t - current.t) : Self.correctionWindow
            let weight = 1 - MotionMath.smoothstep((t - current.t) / window)
            dx += current.dx * weight
            dy += current.dy * weight
        }
        if after < corrections.count {
            let next = corrections[after]
            let window = after > 0
                ? min(Self.correctionWindow, next.t - corrections[after - 1].t) : Self.correctionWindow
            let weight = 1 - MotionMath.smoothstep((next.t - t) / window)
            dx += next.dx * weight
            dy += next.dy * weight
        }
        return (dx, dy)
    }

    /// Périodes où le curseur doit disparaître : `delay` secondes après le dernier mouvement ou clic,
    /// jusqu'au mouvement ou clic suivant.
    private static func idlePeriods(samples: [CursorSample], clicks: [CursorClick], delay: Double) -> [IdlePeriod] {
        var periods: [IdlePeriod] = []
        var lastActivity = samples[0].t
        func activity(at t: Double) {
            if t - lastActivity > delay {
                periods.append(IdlePeriod(start: lastActivity + delay, end: t))
            }
            lastActivity = max(lastActivity, t)
        }

        // Un mouvement compte dès que la souris s'écarte assez de l'endroit où elle s'était arrêtée :
        // une dérive lente finit par compter, un tremblement sur place jamais.
        var restX = samples[0].x
        var restY = samples[0].y
        var clickIndex = 0
        for sample in samples {
            while clickIndex < clicks.count, clicks[clickIndex].t <= sample.t {
                activity(at: clicks[clickIndex].t)
                clickIndex += 1
            }
            if hypot(sample.x - restX, sample.y - restY) > idleTolerance {
                activity(at: sample.t)
                restX = sample.x
                restY = sample.y
            }
        }
        while clickIndex < clicks.count {
            activity(at: clicks[clickIndex].t)
            clickIndex += 1
        }
        periods.append(IdlePeriod(start: lastActivity + delay, end: .infinity))
        return periods
    }
}
