import Foundation
import Testing
@testable import Cliche

// MARK: - Outils

/// Générateur pseudo-aléatoire reproductible, valeurs dans −1…1.
private struct Noise {
    var state: UInt64 = 0x2545_F491_4F6C_DD1D

    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) / Double(1 << 53) * 2 - 1
    }
}

/// Piste relevée à 60 mesures par seconde, avec un clic à chacun des instants donnés.
private func makeTrack(duration: Double, clicks: [Double] = [],
                       position: (Double) -> (x: Double, y: Double)) -> CursorTrack {
    var track = CursorTrack()
    for i in 0...Int((duration * 60).rounded()) {
        let t = Double(i) / 60
        let p = position(t)
        track.samples.append(CursorSample(t: t, x: p.x, y: p.y))
    }
    for t in clicks {
        let p = position(t)
        track.clicks.append(CursorClick(t: t, x: p.x, y: p.y))
    }
    return track
}

/// Souris qui se promène sans à-coup dans toute la zone.
private func wander(_ t: Double) -> (x: Double, y: Double) {
    (0.5 + 0.33 * sin(0.9 * t) + 0.1 * sin(2.3 * t + 1), 0.5 + 0.3 * cos(0.7 * t) + 0.1 * sin(3.1 * t))
}

private func pathLength(from start: Double, to end: Double, _ position: (Double) -> CGPoint) -> Double {
    var total = 0.0
    var previous = position(start)
    var t = start
    while t < end {
        t += 1.0 / 240
        let current = position(t)
        total += hypot(current.x - previous.x, current.y - previous.y)
        previous = current
    }
    return total
}

private func inside(_ point: CGPoint, _ rect: CGRect, margin: Double = 1e-9) -> Bool {
    point.x >= rect.minX - margin && point.x <= rect.maxX + margin
        && point.y >= rect.minY - margin && point.y <= rect.maxY + margin
}

/// Instants espacés de 1/120 s.
private func instants(from start: Double, to end: Double) -> [Double] {
    (0...Int(((end - start) * 120).rounded())).map { start + Double($0) / 120 }
}

// MARK: - Zooms automatiques

@Test func clicsProchesRegroupesEnUnSeulZoom() {
    let clicks = [CursorClick(t: 2, x: 0.2, y: 0.3), CursorClick(t: 3.5, x: 0.6, y: 0.7),
                  CursorClick(t: 12, x: 0.9, y: 0.1, button: 1)]
    let segments = AutoZoom.segments(clicks: clicks, duration: 20, settings: ZoomSettings())
    #expect(segments.count == 2)
    guard segments.count == 2 else { return }

    // Début un peu avant le premier clic (0,42 s avec les réglages d'origine), fin = dernier clic + maintien.
    #expect(abs(AutoZoom.lead(for: ZoomSettings()) - 0.42) < 1e-9)
    #expect(abs(segments[0].start - 1.58) < 1e-9)
    #expect(abs(segments[0].end - 5.3) < 1e-9)
    #expect(segments[0].centerX == 0.2 && segments[0].centerY == 0.3)
    #expect(abs(segments[1].start - 11.58) < 1e-9)
    #expect(abs(segments[1].end - 13.8) < 1e-9)
    #expect(segments[1].centerX == 0.9 && segments[1].centerY == 0.1)
    for segment in segments {
        #expect(segment.scale == 2)
        #expect(segment.followsCursor)
        #expect(segment.isAutomatic)
    }

    // L'ordre des clics en entrée ne change rien.
    let shuffled = AutoZoom.segments(clicks: clicks.reversed(), duration: 20, settings: ZoomSettings())
    #expect(shuffled.map(\.start) == segments.map(\.start))
    #expect(shuffled.map(\.end) == segments.map(\.end))
    #expect(shuffled.map(\.centerX) == segments.map(\.centerX))
}

@Test func zoomsTropProchesFusionnes() {
    // Clics trop espacés pour un même groupe (3,5 s > 2,5 s), mais il ne resterait que 1,28 s entre
    // les deux zooms : moins qu'une sortie suivie d'une entrée (0,8 + 0,7 s).
    let close = [CursorClick(t: 2, x: 0.2, y: 0.3), CursorClick(t: 5.5, x: 0.8, y: 0.8)]
    let merged = AutoZoom.segments(clicks: close, duration: 20, settings: ZoomSettings())
    #expect(merged.count == 1)
    #expect(abs((merged.first?.start ?? 0) - 1.58) < 1e-9)
    #expect(abs((merged.first?.end ?? 0) - 7.3) < 1e-9)
    #expect(merged.first?.centerX == 0.2)

    // Un peu plus loin, l'aller-retour a la place de se faire.
    let apart = [CursorClick(t: 2, x: 0.2, y: 0.3), CursorClick(t: 6.2, x: 0.8, y: 0.8)]
    #expect(AutoZoom.segments(clicks: apart, duration: 20, settings: ZoomSettings()).count == 2)

    // Avec des transitions plus courtes, les deux premiers clics donnent aussi deux zooms.
    var quick = ZoomSettings()
    quick.easeIn = 0.3
    quick.easeOut = 0.3
    #expect(AutoZoom.segments(clicks: close, duration: 20, settings: quick).count == 2)
}

@Test func bornesDesZoomsAutomatiques() {
    let settings = ZoomSettings()
    #expect(AutoZoom.segments(clicks: [], duration: 10, settings: settings).isEmpty)
    #expect(AutoZoom.segments(clicks: [CursorClick(t: 1, x: 0.5, y: 0.5)], duration: 0, settings: settings).isEmpty)

    // Clic tout au début, tout à la fin, hors de la zone, et après la fin de la vidéo.
    let edges = AutoZoom.segments(clicks: [CursorClick(t: 0.1, x: -0.2, y: 1.4),
                                           CursorClick(t: 9.95, x: 0.5, y: 0.5),
                                           CursorClick(t: 14, x: 0.5, y: 0.5)],
                                  duration: 10, settings: settings)
    #expect(edges.count == 2)
    #expect(edges.first?.start == 0)
    #expect(edges.first?.centerX == 0 && edges.first?.centerY == 1)
    #expect(edges.last?.end == 10)
    #expect((edges.last.map { $0.end - $0.start } ?? 0) >= 0.3 - 1e-9)

    // Sans maintien et avec une entrée rapide, le zoom garde une durée minimale.
    var brief = settings
    brief.hold = 0
    brief.easeIn = 0.2
    #expect(AutoZoom.lead(for: brief) == 0.3)
    let short = AutoZoom.segments(clicks: [CursorClick(t: 5, x: 0.5, y: 0.5)], duration: 10, settings: brief)
    #expect(short.count == 1)
    #expect((short.first.map { $0.end - $0.start } ?? 0) >= 0.3 - 1e-9)

    // Clics au hasard : segments triés, sans chevauchement, assez longs, assez espacés, dans la vidéo.
    var noise = Noise()
    let random = (0..<200).map { _ in
        CursorClick(t: (noise.next() + 1) * 150, x: noise.next(), y: noise.next())
    }
    let segments = AutoZoom.segments(clicks: random, duration: 290, settings: settings)
    #expect(segments.count > 5)
    for (index, segment) in segments.enumerated() {
        #expect(segment.start >= 0 && segment.end <= 290)
        #expect(segment.end - segment.start >= 0.3 - 1e-9)
        #expect((0...1).contains(segment.centerX) && (0...1).contains(segment.centerY))
        if index > 0 {
            #expect(segment.start - segments[index - 1].end >= settings.easeIn + settings.easeOut - 1e-9)
        }
    }
}

// MARK: - Caméra

@Test func cameraImmobileSansZoom() {
    let segment = ZoomSegment(start: 2, end: 6, scale: 2, followsCursor: false, centerX: 0.3, centerY: 0.6)
    var disabled = ZoomSettings()
    disabled.enabled = false
    let paths = [CameraPath(segments: [], cursor: nil, settings: ZoomSettings(), duration: 10),
                 CameraPath(segments: [segment], cursor: nil, settings: disabled, duration: 10),
                 CameraPath(segments: [segment], cursor: nil, settings: ZoomSettings(), duration: 0)]
    for path in paths {
        for t in [-1.0, 0, 3, 4, 10, 50] {
            #expect(path.state(at: t) == .identity)
            let velocity = path.velocity(at: t)
            #expect(velocity.dx == 0 && velocity.dy == 0 && velocity.zoom == 0)
        }
    }
    #expect(CameraState.identity.viewport == CGRect(x: 0, y: 0, width: 1, height: 1))
}

@Test func echelleAtteintePuisRetourALIdentite() {
    let segment = ZoomSegment(start: 2, end: 6, scale: 2, followsCursor: false, centerX: 0.3, centerY: 0.6)
    let path = CameraPath(segments: [segment], cursor: nil, settings: ZoomSettings(), duration: 12)

    // Avant le zoom : rien ne bouge.
    #expect(path.state(at: 0) == .identity)
    #expect(path.state(at: 2) == .identity)

    // L'entrée dure `easeIn` : l'échelle monte sans jamais redescendre ni dépasser.
    var previous = 1.0
    for t in instants(from: 2, to: 6) {
        let scale = path.state(at: t).scale
        #expect(scale >= previous - 1e-12)
        #expect(scale <= 2 + 1e-9)
        previous = scale
    }
    #expect(path.state(at: 2.35).scale > 1.3)
    #expect(path.state(at: 2.7).scale > 1.95)

    // Au milieu : échelle et centre demandés.
    let middle = path.state(at: 4)
    #expect(abs(middle.scale - 2) < 0.001)
    #expect(abs(middle.centerX - 0.3) < 0.001)
    #expect(abs(middle.centerY - 0.6) < 0.001)
    #expect(abs(middle.viewport.minX - 0.05) < 0.001)
    #expect(abs(middle.viewport.width - 0.5) < 0.001)

    // La sortie commence à la fin du segment et dure `easeOut`.
    #expect(abs(path.state(at: 6).scale - 2) < 0.001)
    #expect(path.state(at: 6.4).scale < 1.6)
    #expect(path.state(at: 6.8).scale < 1.03)
    #expect(path.state(at: 10) == .identity)
    #expect(path.state(at: 99) == .identity)
}

@Test func cameraSansSautNiRuptureDeVitesse() {
    let track = makeTrack(duration: 30, clicks: [2.3, 8.3, 20.3], position: wander)
    let cursor = CursorPath(track: track, settings: CursorSettings(), duration: 30)
    let segments = [
        ZoomSegment(start: 2, end: 5, scale: 2, centerX: wander(2.3).x, centerY: wander(2.3).y),
        // Commence pendant la sortie du précédent, avec une autre échelle et un centre fixe.
        ZoomSegment(start: 5.3, end: 8, scale: 3, followsCursor: false, centerX: 0.9, centerY: 0.1),
        // Collé au précédent.
        ZoomSegment(start: 8, end: 10, scale: 1.5, centerX: wander(8.3).x, centerY: wander(8.3).y),
        // Très court, dans un coin : interrompu avant d'avoir fini d'entrer.
        ZoomSegment(start: 14, end: 14.3, scale: 4, followsCursor: false, centerX: 0, centerY: 0),
        ZoomSegment(start: 20, end: 29.9, scale: 2.5, centerX: wander(20.3).x, centerY: wander(20.3).y)
    ]
    let path = CameraPath(segments: segments, cursor: cursor, settings: ZoomSettings(), duration: 30)

    var maxScaleStep = 0.0
    var maxCenterStep = 0.0
    var maxSpeed = 0.0
    var maxZoomSpeed = 0.0
    var maxSpeedStep = 0.0
    var maxZoomSpeedStep = 0.0
    // Jusqu'à la fin du dernier zoom (ensuite la vidéo s'arrête en pleine sortie).
    let times = instants(from: -1, to: 29.9)
    var previous = path.state(at: times[0])
    var previousVelocity = path.velocity(at: times[0])
    for t in times.dropFirst() {
        let state = path.state(at: t)
        let velocity = path.velocity(at: t)
        maxScaleStep = max(maxScaleStep, abs(log(state.scale) - log(previous.scale)))
        maxCenterStep = max(maxCenterStep, hypot(state.centerX - previous.centerX, state.centerY - previous.centerY))
        maxSpeed = max(maxSpeed, hypot(velocity.dx, velocity.dy))
        maxZoomSpeed = max(maxZoomSpeed, abs(velocity.zoom))
        maxSpeedStep = max(maxSpeedStep, hypot(velocity.dx - previousVelocity.dx, velocity.dy - previousVelocity.dy))
        maxZoomSpeedStep = max(maxZoomSpeedStep, abs(velocity.zoom - previousVelocity.zoom))
        previous = state
        previousVelocity = velocity
    }

    // Jamais de saut : en 1/120 s, la vue ne bouge que d'un petit pas (ici le pire cas, un zoom ×4
    // vers un coin)…
    #expect(maxScaleStep < 0.05)
    #expect(maxCenterStep < 0.025)
    // … et jamais de rupture : la vitesse elle-même ne change que d'une petite fraction de sa valeur
    // maximale. Une rupture franche (départ ou arrêt net) donnerait un écart de l'ordre de cette valeur.
    #expect(maxSpeed > 0.2 && maxZoomSpeed > 1)
    #expect(maxSpeedStep < 0.15 * maxSpeed)
    #expect(maxZoomSpeedStep < 0.15 * maxZoomSpeed)
}

@Test func transitionDirecteEntreDeuxZooms() {
    let segments = [
        ZoomSegment(start: 1, end: 4, scale: 2, followsCursor: false, centerX: 0.2, centerY: 0.2),
        ZoomSegment(start: 4.3, end: 8, scale: 2, followsCursor: false, centerX: 0.8, centerY: 0.7)
    ]
    let path = CameraPath(segments: segments, cursor: nil, settings: ZoomSettings(), duration: 12)
    #expect(abs(path.state(at: 3).centerX - 0.25) < 0.002) // centre borné : la vue ne sort pas de l'image
    #expect(abs(path.state(at: 7).centerX - 0.75) < 0.002)
    #expect(abs(path.state(at: 7).centerY - 0.7) < 0.002)

    // Le second commence pendant la sortie du premier : on ne repasse pas par la vue entière.
    let lowest = instants(from: 4, to: 5).map { path.state(at: $0).scale }.min() ?? 0
    #expect(lowest > 1.15 && lowest < 1.9)

    // Avec assez de temps entre les deux, on y repasse.
    let apart = [segments[0], ZoomSegment(start: 9, end: 11, scale: 2, followsCursor: false, centerX: 0.8, centerY: 0.7)]
    let relaxed = CameraPath(segments: apart, cursor: nil, settings: ZoomSettings(), duration: 12)
    #expect(relaxed.state(at: 8.5) == .identity)
}

@Test func viewportToujoursDansLImage() {
    #expect(CameraState(scale: 4, centerX: 0, centerY: 1).viewport == CGRect(x: 0, y: 0.75, width: 0.25, height: 0.25))
    #expect(CameraState(scale: 0.5, centerX: 3, centerY: -3).viewport == CGRect(x: 0, y: 0, width: 1, height: 1))

    // Souris qui sort largement de la zone, centres demandés hors de l'image.
    let track = makeTrack(duration: 20, clicks: [1.3, 11.3]) { t in
        (0.5 + 0.9 * sin(1.3 * t), 0.5 + 0.9 * cos(0.8 * t))
    }
    var settings = ZoomSettings()
    for follow in [0.0, 0.5, 1.0] {
        settings.follow = follow
        let cursor = CursorPath(track: track, settings: CursorSettings(), duration: 20)
        let segments = [
            ZoomSegment(start: 1, end: 6, scale: 3, centerX: 1.4, centerY: -0.3),
            ZoomSegment(start: 7, end: 9, scale: 2, followsCursor: false, centerX: -1, centerY: 2),
            ZoomSegment(start: 11, end: 19.5, scale: 1.3, centerX: 0.5, centerY: 0.5)
        ]
        let path = CameraPath(segments: segments, cursor: cursor, settings: settings, duration: 20)
        for t in instants(from: -0.5, to: 20.5) {
            let state = path.state(at: t)
            let viewport = state.viewport
            #expect(state.scale >= 1 && state.scale <= 3 + 1e-9)
            #expect(viewport.minX >= 0 && viewport.minY >= 0 && viewport.maxX <= 1 + 1e-12 && viewport.maxY <= 1 + 1e-12)
            #expect(abs(viewport.width - 1 / state.scale) < 1e-12)
            // Le centre annoncé est bien celui de la partie visible.
            #expect(abs(viewport.midX - state.centerX) < 1e-9 && abs(viewport.midY - state.centerY) < 1e-9)
        }
    }
}

@Test(arguments: [0.0, 0.5, 1.0])
func laVueGardeLeCurseurVisible(follow: Double) throws {
    // Promenade, puis un geste très brusque à 14 s (toute la largeur en un dixième de seconde).
    func position(_ t: Double) -> (x: Double, y: Double) {
        let p = wander(t)
        let flick = 0.5 * min(max((t - 14) / 0.1, 0), 1)
        return (min(max(p.x * 0.5 + flick, 0), 1), p.y)
    }
    let track = makeTrack(duration: 20, clicks: [2], position: position)
    var settings = ZoomSettings()
    settings.follow = follow
    for smoothing in [0.0, 0.5] {
        var cursorSettings = CursorSettings()
        cursorSettings.smoothing = smoothing
        let cursor = CursorPath(track: track, settings: cursorSettings, duration: 20)
        let segments = AutoZoom.segments(clicks: track.clicks, duration: 20, settings: settings)
        var segment = try #require(segments.first)
        segment.end = 19
        let path = CameraPath(segments: [segment], cursor: cursor, settings: settings, duration: 20)

        // Du clic à la fin du zoom, le curseur est dans la partie visible.
        for t in instants(from: 2, to: 19) {
            let point = try #require(cursor.position(at: t))
            #expect(inside(point, path.state(at: t).viewport), "curseur hors de la vue à \(t) s")
        }
        // Au moment du clic, la vue vise le point cliqué.
        let atClick = path.state(at: 2.6)
        #expect(abs(atClick.centerX - max(position(2).x, 0.25)) < 0.05)

        if follow == 1 {
            // La vue reste centrée sur le curseur (hors geste brusque et hors bords de l'image).
            for t in instants(from: 4, to: 13) {
                let point = try #require(cursor.position(at: t))
                let state = path.state(at: t)
                if point.x > 0.3 && point.x < 0.7 { #expect(abs(state.centerX - point.x) < 0.04) }
                if point.y > 0.3 && point.y < 0.7 { #expect(abs(state.centerY - point.y) < 0.04) }
            }
        }
    }
}

@Test func sansSuiviLaVueAttendQueLeCurseurApprocheDuBord() {
    // Petits mouvements autour du point cliqué, puis départ franc vers la droite à 8 s.
    func position(_ t: Double) -> (x: Double, y: Double) {
        let drift = 0.4 * MotionMath.smoothstep((t - 8) / 1.5)
        return (0.4 + 0.04 * sin(2 * t) + drift, 0.5 + 0.04 * cos(1.7 * t))
    }
    let track = makeTrack(duration: 14, clicks: [2], position: position)
    let cursor = CursorPath(track: track, settings: CursorSettings(), duration: 14)
    let segment = ZoomSegment(start: 1.58, end: 13, scale: 2, centerX: position(2).x, centerY: position(2).y)

    var settings = ZoomSettings()
    settings.follow = 0
    let still = CameraPath(segments: [segment], cursor: cursor, settings: settings, duration: 14)
    let reference = still.state(at: 3)
    for t in instants(from: 3, to: 7) {
        let state = still.state(at: t)
        #expect(abs(state.centerX - reference.centerX) < 0.002 && abs(state.centerY - reference.centerY) < 0.002)
    }
    // Quand le curseur part pour de bon, la vue finit par le suivre.
    #expect(still.state(at: 11).centerX > reference.centerX + 0.15)

    // Avec un suivi complet, la vue accompagne même les petits mouvements.
    settings.follow = 1
    let close = CameraPath(segments: [segment], cursor: cursor, settings: settings, duration: 14)
    let centers = instants(from: 3, to: 7).map { close.state(at: $0).centerX }
    #expect((centers.max() ?? 0) - (centers.min() ?? 0) > 0.04)
}

@Test func suiviSansCurseurCommeUnZoomFixe() {
    let following = ZoomSegment(start: 1, end: 5, scale: 2.5, followsCursor: true, centerX: 0.7, centerY: 0.2)
    var fixed = following
    fixed.followsCursor = false
    let empty = CursorPath(track: .empty, settings: CursorSettings(), duration: 8)
    let reference = CameraPath(segments: [fixed], cursor: nil, settings: ZoomSettings(), duration: 8)
    let withoutCursor = CameraPath(segments: [following], cursor: nil, settings: ZoomSettings(), duration: 8)
    let withEmptyCursor = CameraPath(segments: [following], cursor: empty, settings: ZoomSettings(), duration: 8)
    for t in instants(from: 0, to: 8) {
        #expect(withoutCursor.state(at: t) == reference.state(at: t))
        #expect(withEmptyCursor.state(at: t) == reference.state(at: t))
    }
    #expect(abs(reference.state(at: 3).centerX - 0.7) < 0.001)
}

// MARK: - Curseur

@Test func pisteVide() {
    let path = CursorPath(track: .empty, settings: CursorSettings(), duration: 10)
    #expect(path.isEmpty)
    #expect(path.position(at: 1) == nil)
    #expect(path.opacity(at: 1) == 0)
    #expect(path.shapeID(at: 1) == nil)
    #expect(path.pulses(at: 1).isEmpty)
    #expect(path.pressScale(at: 1) == 1)
}

@Test func lissageNulTrajectoireBrute() throws {
    var noise = Noise()
    let track = makeTrack(duration: 5, clicks: [1, 2.5]) { t in
        (0.5 + 0.3 * sin(2 * t) + 0.01 * noise.next(), 0.5 + 0.3 * cos(3 * t) + 0.01 * noise.next())
    }
    var settings = CursorSettings()
    settings.smoothing = 0
    let path = CursorPath(track: track, settings: settings, duration: 5)
    #expect(!path.isEmpty)
    for t in instants(from: -0.5, to: 5.5) {
        #expect(path.position(at: t) == track.rawPosition(at: t))
    }
}

@Test(arguments: [0.2, 0.5, 1.0])
func curseurLisseSurLaCibleAuMomentDuClic(smoothing: Double) throws {
    // Allers-retours rapides avec clic à chaque demi-tour, là où le lissage arrondit le plus,
    // plus un double-clic et un tremblement de la main.
    var noise = Noise()
    func target(_ t: Double) -> (x: Double, y: Double) {
        let phase = t.truncatingRemainder(dividingBy: 2)
        let x = phase < 1 ? 0.1 + 0.8 * phase : 0.9 - 0.8 * (phase - 1)
        return (x, 0.5 + 0.3 * sin(2.5 * t))
    }
    let clicks = [1.0, 2.0, 3.0, 3.18, 5.0, 6.013]
    let track = makeTrack(duration: 8, clicks: clicks) { t in
        let p = target(t)
        return (p.x + 0.004 * noise.next(), p.y + 0.004 * noise.next())
    }
    var settings = CursorSettings()
    settings.smoothing = smoothing
    let path = CursorPath(track: track, settings: settings, duration: 8)

    for click in track.clicks {
        let raw = try #require(track.rawPosition(at: click.t))
        let smooth = try #require(path.position(at: click.t))
        #expect(hypot(smooth.x - raw.x, smooth.y - raw.y) < 0.01)
        #expect(hypot(smooth.x - click.x, smooth.y - click.y) < 0.01)
    }

    // Ailleurs la trajectoire est bien lissée : elle s'écarte de la brute dans les virages sans clic…
    let corner = try #require(path.position(at: 4))
    #expect(abs(corner.x - target(4).x) > 0.01)
    // … et ne fait jamais de saut, même autour des clics.
    var previous = try #require(path.position(at: 0))
    for t in instants(from: 0, to: 8).dropFirst() {
        let current = try #require(path.position(at: t))
        #expect(hypot(current.x - previous.x, current.y - previous.y) < 0.02)
        previous = current
    }
}

@Test func trajectoireLisseePlusCourteQueLaBrute() throws {
    var noise = Noise()
    let track = makeTrack(duration: 10) { t in
        let p = wander(t)
        return (p.x + 0.006 * noise.next(), p.y + 0.006 * noise.next())
    }
    func length(smoothing: Double) -> Double {
        var settings = CursorSettings()
        settings.smoothing = smoothing
        let path = CursorPath(track: track, settings: settings, duration: 10)
        return pathLength(from: 0, to: 10) { path.position(at: $0) ?? .zero }
    }
    let ideal = pathLength(from: 0, to: 10) { CGPoint(x: wander($0).x, y: wander($0).y) }
    let raw = length(smoothing: 0)
    let half = length(smoothing: 0.5)
    let full = length(smoothing: 1)
    #expect(raw > ideal * 1.3)   // le tremblement allonge beaucoup le trajet brut
    #expect(half < raw * 0.7)
    #expect(full <= half)
    #expect(half < ideal * 1.1)  // le lissage retrouve à peu près le geste voulu
    #expect(half > ideal * 0.7)  // sans l'écraser

    // Le lissage ne décale pas la trajectoire dans le temps (pas de retard).
    var settings = CursorSettings()
    settings.smoothing = 0.5
    let path = CursorPath(track: track, settings: settings, duration: 10)
    for t in stride(from: 1.0, through: 9.0, by: 0.25) {
        let point = try #require(path.position(at: t))
        #expect(hypot(point.x - wander(t).x, point.y - wander(t).y) < 0.02)
    }
}

@Test func opaciteDuCurseurALArret() {
    // Mouvement jusqu'à 1 s, arrêt, clic à 5 s, puis la souris repart à 9 s.
    func position(_ t: Double) -> (x: Double, y: Double) {
        if t < 1 { return (0.2 + 0.3 * t, 0.5) }
        if t < 9 { return (0.5, 0.5) }
        return (0.5 + 0.2 * (t - 9), 0.5)
    }
    let track = makeTrack(duration: 10, clicks: [5], position: position)
    var settings = CursorSettings()
    settings.hideWhenIdle = true
    settings.idleDelay = 2
    let path = CursorPath(track: track, settings: settings, duration: 10)

    #expect(path.opacity(at: 0) == 1)
    #expect(path.opacity(at: 0.5) == 1)
    #expect(path.opacity(at: 2.9) == 1)            // 2 s après le dernier mouvement : encore là
    #expect(abs(path.opacity(at: 3.125) - 0.5) < 0.05) // milieu du fondu
    #expect(path.opacity(at: 3.4) == 0)
    #expect(path.opacity(at: 4.9) == 0)
    #expect(path.opacity(at: 5.2) == 1)            // le clic le fait réapparaître, vite
    #expect(path.opacity(at: 6.9) == 1)
    #expect(path.opacity(at: 7.5) == 0)
    #expect(path.opacity(at: 9.3) == 1)            // la souris rebouge
    // Fondus sans saut.
    var previous = path.opacity(at: 0)
    for t in instants(from: 0, to: 10).dropFirst() {
        let current = path.opacity(at: t)
        #expect((0...1).contains(current))
        #expect(abs(current - previous) < 0.12)
        previous = current
    }

    settings.hideWhenIdle = false
    let always = CursorPath(track: track, settings: settings, duration: 10)
    #expect(always.opacity(at: 4) == 1)

    settings.hideWhenIdle = true
    settings.visible = false
    let hidden = CursorPath(track: track, settings: settings, duration: 10)
    #expect(hidden.opacity(at: 0.5) == 0)
}

@Test func ondesDeClicEtPression() {
    var track = makeTrack(duration: 10) { _ in (0.5, 0.5) }
    track.clicks = [CursorClick(t: 2, x: 0.3, y: 0.4), CursorClick(t: 2.2, x: 0.35, y: 0.4),
                    CursorClick(t: 6, x: 0.8, y: 0.1, button: 1)]
    let path = CursorPath(track: track, settings: CursorSettings(), duration: 10)

    #expect(path.pulses(at: 1.99).isEmpty)
    #expect(path.pulses(at: 2) == [ClickPulse(x: 0.3, y: 0.4, progress: 0)])
    let one = path.pulses(at: 2.1)
    #expect(one.count == 1)
    #expect(abs((one.first?.progress ?? 0) - 0.1 / 0.45) < 1e-9)
    // Deux clics rapprochés : deux ondes en même temps, la plus ancienne d'abord.
    let two = path.pulses(at: 2.3)
    #expect(two.map(\.x) == [0.3, 0.35])
    #expect((two.first?.progress ?? 0) > (two.last?.progress ?? 1))
    #expect(path.pulses(at: 2.5).map(\.x) == [0.35])
    #expect(path.pulses(at: 2.7).isEmpty)
    #expect(path.pulses(at: 6.44).count == 1)
    #expect((path.pulses(at: 6.44).first?.progress ?? 0) < 1)

    // Pression : 0,85 au moment du clic, retour à 1 en 0,2 s, sans saut.
    #expect(path.pressScale(at: 1) == 1)
    #expect(path.pressScale(at: 5.9) == 1)
    #expect(abs(path.pressScale(at: 6) - 0.85) < 1e-9)
    #expect(path.pressScale(at: 6.1) > 0.9 && path.pressScale(at: 6.1) < 1)
    #expect(path.pressScale(at: 6.2) == 1)
    var previous = path.pressScale(at: 1)
    for t in instants(from: 1, to: 7).dropFirst() {
        let current = path.pressScale(at: t)
        #expect(current >= 0.85 - 1e-9 && current <= 1)
        #expect(abs(current - previous) < 0.04)
        previous = current
    }

    var settings = CursorSettings()
    settings.clickEffect = false
    let plain = CursorPath(track: track, settings: settings, duration: 10)
    #expect(plain.pulses(at: 2.1).isEmpty)
}

@Test func formeDuCurseurEnVigueur() {
    var track = makeTrack(duration: 5) { _ in (0.5, 0.5) }
    track.shapeChanges = [CursorShapeChange(t: 1, shape: 7), CursorShapeChange(t: 3, shape: 2)]
    let path = CursorPath(track: track, settings: CursorSettings(), duration: 5)
    #expect(path.shapeID(at: 0.5) == nil)
    #expect(path.shapeID(at: 1) == 7)
    #expect(path.shapeID(at: 2.99) == 7)
    #expect(path.shapeID(at: 3) == 2)
    #expect(path.shapeID(at: 100) == 2)
}

// MARK: - Déterminisme et temps de calcul

@Test func memesEntreesMemesResultats() {
    var noise = Noise()
    let track = makeTrack(duration: 30, clicks: [2, 3, 9, 20, 21.5]) { t in
        let p = wander(t)
        return (p.x + 0.003 * noise.next(), p.y + 0.003 * noise.next())
    }
    let segments = AutoZoom.segments(clicks: track.clicks, duration: 30, settings: ZoomSettings())
    #expect(segments.count == 3)

    func build() -> (CursorPath, CameraPath) {
        let cursor = CursorPath(track: track, settings: CursorSettings(), duration: 30)
        return (cursor, CameraPath(segments: segments, cursor: cursor, settings: ZoomSettings(), duration: 30))
    }
    let (firstCursor, firstCamera) = build()
    let (secondCursor, secondCamera) = build()
    for t in stride(from: -1.0, through: 31.0, by: 0.0137) {
        #expect(firstCursor.position(at: t) == secondCursor.position(at: t))
        #expect(firstCamera.state(at: t) == secondCamera.state(at: t))
        #expect(firstCamera.state(at: t) == firstCamera.state(at: t))
        #expect(firstCamera.velocity(at: t) == secondCamera.velocity(at: t))
    }
}

@Test func calculRapideSurDixMinutes() {
    let duration = 600.0
    var noise = Noise()
    let clicks = (0..<150).map { _ in (noise.next() + 1) * 299 }.sorted()
    let track = makeTrack(duration: duration, clicks: clicks) { t in
        let p = wander(t)
        return (p.x + 0.002 * noise.next(), p.y + 0.002 * noise.next())
    }
    #expect(track.samples.count == 36_001)

    let clock = ContinuousClock()
    var segments: [ZoomSegment] = []
    var cursor = CursorPath(track: .empty, settings: CursorSettings(), duration: 0)
    var camera = CameraPath(segments: [], cursor: nil, settings: ZoomSettings(), duration: 0)
    let building = clock.measure {
        segments = AutoZoom.segments(clicks: track.clicks, duration: duration, settings: ZoomSettings())
        cursor = CursorPath(track: track, settings: CursorSettings(), duration: duration)
        camera = CameraPath(segments: segments, cursor: cursor, settings: ZoomSettings(), duration: duration)
    }
    #expect(segments.count > 20)

    // Lecture image par image (60 par seconde) de toute la vidéo.
    var zoomed = 0
    let reading = clock.measure {
        for frame in 0..<36_000 {
            let t = Double(frame) / 60
            if camera.state(at: t).scale > 1.5 { zoomed += 1 }
            _ = cursor.position(at: t)
            _ = cursor.opacity(at: t)
            _ = cursor.pulses(at: t)
        }
    }
    #expect(zoomed > 3_000)

    // Les tests tournent sans optimisation : on vérifie seulement l'ordre de grandeur
    // (quelques dizaines de millisecondes une fois optimisé).
    #expect(building < .seconds(2))
    #expect(reading < .seconds(2))
}
