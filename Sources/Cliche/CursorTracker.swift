import AppKit
import CoreMedia

/// Suit la souris pendant un enregistrement d'écran : positions (environ 60 fois par seconde),
/// boutons enfoncés et formes du curseur (flèche, main, barre de texte…).
///
/// Tout est daté sur l'horloge hôte, celle des images de ScreenCaptureKit. Une fois la vidéo terminée,
/// `track(from:start:duration:)` ramène ces instants au temps source (0 = première image du fichier).
///
/// À utiliser sur le fil principal : c'est là qu'arrivent les événements de la souris.
@MainActor
final class CursorTracker {
    /// Mesures brutes : mêmes types que la piste finale, mais `t` est en secondes sur l'horloge hôte.
    struct RawTrack {
        var samples: [CursorSample] = []
        var clicks: [CursorClick] = []
        var shapes: [CursorShape] = []
        var shapeChanges: [CursorShapeChange] = []
    }

    /// Délai entre deux relevés de position.
    static let sampleInterval = 1.0 / 60
    /// Délai minimal entre deux relevés de la forme du curseur.
    static let shapeInterval = 0.1
    /// Souris immobile : on garde quand même un point de temps en temps.
    static let stillInterval = 0.5
    /// Garde-fou contre les curseurs animés, qui changent d'image en permanence.
    static let maximumShapes = 64

    /// Zone enregistrée, en coordonnées globales. Elle bouge si on enregistre une fenêtre qu'on déplace.
    private var region: CGRect
    private var raw = RawTrack()
    private var timer: Timer?
    private var monitors: [Any] = []
    /// Dernier relevé laissé de côté parce que la souris n'avait pas bougé.
    private var skippedTime: Double?
    private var lastShapePoll = -Double.infinity
    private var lastFingerprint: UInt64?
    private var shapeIDs: [UInt64: Int] = [:]
    private var currentShape: Int?
    /// Copie des mesures écrite au fil de l'eau, pour survivre à un plantage.
    private let journal: CursorJournal?
    private var lastFlush = -Double.infinity

    /// `journalURL` : fichier où recopier les mesures au fil de l'enregistrement (nil = pas de journal).
    init(region: CGRect, journalURL: URL? = nil) {
        self.region = region
        self.journal = journalURL.flatMap { CursorJournal(url: $0) }
    }

    var isTracking: Bool { timer != nil }

    /// Instant présent sur l'horloge hôte, en secondes.
    nonisolated static func hostTime() -> Double {
        CMClockGetTime(CMClockGetHostTimeClock()).seconds
    }

    // MARK: - Marche / arrêt

    func start() {
        guard timer == nil else { return }
        raw = RawTrack()
        skippedTime = nil
        lastShapePoll = -.infinity
        lastFingerprint = nil
        shapeIDs = [:]
        currentShape = nil

        // Seulement les clics dans les autres apps (moniteur global). Ceux faits dans les fenêtres de Cliché
        // — le pupitre, la pastille de la caméra — ne sont pas dans la vidéo : les noter ferait zoomer sur
        // un bouton invisible à chaque pause et à l'arrêt.
        let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: buttons, handler: { [weak self] event in
            self?.recordClick(event)
        }) {
            monitors.append(global)
        }

        // Mode « common » : les relevés continuent pendant qu'on déroule un menu ou qu'on glisse un curseur.
        let timer = Timer(timeInterval: Self.sampleInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = Self.sampleInterval / 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    /// Arrête le suivi et renvoie les mesures brutes. Sans effet (mêmes mesures) si le suivi est déjà arrêté.
    @discardableResult
    func stop() -> RawTrack {
        guard let timer else { return raw }
        // Un dernier relevé, pour que la piste aille jusqu'à l'instant de l'arrêt.
        recordPosition(at: Self.hostTime(), force: true)
        journal?.flush()
        timer.invalidate()
        self.timer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        return raw
    }

    // MARK: - Relevés

    private func tick() {
        let now = Self.hostTime()
        recordPosition(at: now)
        if now - lastShapePoll >= Self.shapeInterval {
            lastShapePoll = now
            recordShape(at: now)
        }
        if now - lastFlush >= CursorJournal.flushInterval {
            lastFlush = now
            journal?.flush()
        }
    }

    /// Instant (horloge hôte) de la première image de la vidéo : noté dans le journal, il permet
    /// de recaler la piste si l'enregistrement est interrompu.
    func noteFirstFrame(hostTime: Double) {
        journal?.add(.firstFrame(hostTime))
        journal?.flush()
    }

    /// Pauses et débuts des fichiers annexes (son, caméra) : notés eux aussi, pour la même raison.
    func notePause(hostTime: Double) {
        journal?.add(.pause(hostTime))
        journal?.flush()
    }

    func noteResume(hostTime: Double) {
        journal?.add(.resume(hostTime))
        journal?.flush()
    }

    func noteMediaStart(file: String, hostTime: Double) {
        journal?.add(.mediaStart(CursorJournal.MediaStart(file: file, time: hostTime)))
        journal?.flush()
    }

    /// La zone enregistrée a bougé (fenêtre déplacée) : les positions suivantes sont mesurées dans la nouvelle.
    func updateRegion(_ region: CGRect) {
        guard region != self.region, region.width > 0, region.height > 0 else { return }
        self.region = region
    }

    private func append(_ sample: CursorSample) {
        raw.samples.append(sample)
        journal?.add(.sample(sample))
    }

    /// Position de la souris en coordonnées globales (origine en haut à gauche de l'écran principal).
    private static func globalMouseLocation() -> CGPoint {
        // `NSEvent.mouseLocation` est dans le repère Cocoa : origine en bas à gauche de l'écran principal.
        let location = NSEvent.mouseLocation
        let height = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        return CGPoint(x: location.x, y: height - location.y)
    }

    private func normalized(_ point: CGPoint) -> CGPoint {
        guard region.width > 0, region.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: (point.x - region.minX) / region.width, y: (point.y - region.minY) / region.height)
    }

    private func recordPosition(at now: Double, force: Bool = false) {
        let point = normalized(Self.globalMouseLocation())
        guard let last = raw.samples.last else {
            append(CursorSample(t: now, x: point.x, y: point.y))
            return
        }
        guard now > last.t else { return }
        if last.x == point.x && last.y == point.y {
            // Immobile : inutile d'empiler des points identiques.
            if force || now - last.t >= Self.stillInterval {
                append(CursorSample(t: now, x: point.x, y: point.y))
                skippedTime = nil
            } else {
                skippedTime = now
            }
            return
        }
        // La souris repart : on note d'abord qu'elle n'avait pas bougé jusqu'au relevé précédent,
        // sinon l'interpolation la ferait glisser lentement pendant toute la pause.
        if let skipped = skippedTime, skipped > last.t {
            append(CursorSample(t: skipped, x: last.x, y: last.y))
        }
        skippedTime = nil
        append(CursorSample(t: now, x: point.x, y: point.y))
    }

    private func recordClick(_ event: NSEvent) {
        let now = Self.hostTime()
        // L'horodatage de l'événement (secondes depuis le démarrage du Mac) est sur la même horloge
        // et plus juste que l'instant où l'événement nous parvient.
        var time = event.timestamp
        if !(time > now - 1 && time <= now + 0.05) { time = now }
        // `CGEvent.location` est déjà en coordonnées globales.
        let point = normalized(event.cgEvent?.location ?? Self.globalMouseLocation())
        let button: Int
        switch event.type {
        case .leftMouseDown: button = 0
        case .rightMouseDown: button = 1
        default: button = 2
        }
        let click = CursorClick(t: time, x: point.x, y: point.y, button: button)
        raw.clicks.append(click)
        journal?.add(.click(click))
    }

    // MARK: - Forme du curseur

    /// Relève la forme en vigueur. Échoue en silence : si elle est illisible, la piste n'a pas de formes.
    private func recordShape(at now: Double) {
        guard let cursor = NSCursor.currentSystem else { return }
        let image = cursor.image
        let hotSpot = cursor.hotSpot
        guard let bitmap = Self.bitmap(of: image) else { return }
        let fingerprint = Self.fingerprint(of: bitmap, hotSpot: hotSpot)
        guard fingerprint != lastFingerprint else { return }
        lastFingerprint = fingerprint

        let id: Int
        if let known = shapeIDs[fingerprint] {
            id = known
        } else {
            guard raw.shapes.count < Self.maximumShapes, let png = Self.png(from: bitmap) else { return }
            id = raw.shapes.count
            let shape = CursorShape(id: id, png: png,
                                    width: Double(image.size.width), height: Double(image.size.height),
                                    hotspotX: Double(hotSpot.x), hotspotY: Double(hotSpot.y))
            raw.shapes.append(shape)
            journal?.add(.shape(shape))
            shapeIDs[fingerprint] = id
        }
        if id != currentShape {
            currentShape = id
            let change = CursorShapeChange(t: now, shape: id)
            raw.shapeChanges.append(change)
            journal?.add(.shapeChange(change))
        }
    }

    /// Dessine l'image du curseur dans un bitmap RGBA à sa meilleure définition (Retina comprise).
    private static func bitmap(of image: NSImage) -> CGContext? {
        let size = image.size
        guard size.width >= 1, size.height >= 1, size.width <= 512, size.height <= 512 else { return nil }
        var scale: CGFloat = 1
        for representation in image.representations where representation.pixelsWide > 0 {
            scale = max(scale, CGFloat(representation.pixelsWide) / size.width)
        }
        scale = min(scale.rounded(.up), 4)
        let width = Int((size.width * scale).rounded(.up))
        let height = Int((size.height * scale).rounded(.up))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return context
    }

    /// Empreinte des pixels et du point actif (FNV-1a) : deux curseurs identiques donnent la même.
    private static func fingerprint(of bitmap: CGContext, hotSpot: CGPoint) -> UInt64 {
        let prime: UInt64 = 0x0000_0100_0000_01B3
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        func mix(_ value: UInt64) { hash = (hash ^ value) &* prime }
        mix(UInt64(bitmap.width))
        mix(UInt64(bitmap.height))
        mix(UInt64(bitPattern: Int64((hotSpot.x * 16).rounded())))
        mix(UInt64(bitPattern: Int64((hotSpot.y * 16).rounded())))
        if let data = bitmap.data {
            let pixels = UnsafeRawBufferPointer(start: data, count: bitmap.bytesPerRow * bitmap.height)
                .bindMemory(to: UInt32.self)
            for pixel in pixels { mix(UInt64(pixel)) }
        }
        return hash
    }

    private static func png(from bitmap: CGContext) -> Data? {
        guard let image = bitmap.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    // MARK: - Passage au temps source

    /// Ramène les mesures brutes au temps source : `start` est l'instant (horloge hôte) de la première image
    /// de la vidéo, `duration` la durée du fichier. Ce qui précède la première image ou dépasse la durée est
    /// jeté ; on garde toutefois une position à t = 0 et la forme en vigueur à cet instant.
    ///
    /// `pauses` : les pauses de l'enregistrement. Ce que la souris a fait pendant une pause est jeté, et la
    /// suite est avancée d'autant, comme dans la vidéo.
    nonisolated static func track(from raw: RawTrack, start: Double, duration: Double,
                                  pauses: PauseTimeline) -> CursorTrack {
        guard !pauses.pauses.isEmpty || pauses.isPaused || pauses.isStopped else {
            return track(from: raw, start: start, duration: duration)
        }
        var kept = RawTrack()
        kept.shapes = raw.shapes
        kept.samples = raw.samples.compactMap { sample in
            pauses.shift(at: sample.t).map { CursorSample(t: sample.t - $0, x: sample.x, y: sample.y) }
        }
        // Souris immobile avant la pause, déplacée pendant : sans repère de chaque côté de la coupe, le
        // curseur glisserait lentement d'un endroit à l'autre au lieu de sauter.
        let whole = CursorTrack(samples: raw.samples.sorted { $0.t < $1.t })
        for pause in pauses.pauses {
            let cut = pauses.recordingTime(pause.start)
            if let before = whole.rawPosition(at: pause.start) {
                kept.samples.append(CursorSample(t: cut - 0.004, x: Double(before.x), y: Double(before.y)))
            }
            if let after = whole.rawPosition(at: pause.end) {
                kept.samples.append(CursorSample(t: cut - 0.001, x: Double(after.x), y: Double(after.y)))
            }
        }
        kept.samples.sort { $0.t < $1.t }
        kept.clicks = raw.clicks.compactMap { click in
            pauses.shift(at: click.t).map { CursorClick(t: click.t - $0, x: click.x, y: click.y, button: click.button) }
        }
        // Une forme de curseur prise pendant une pause vaut à partir de la reprise : de plusieurs
        // changements pendant la même pause, seul le dernier compte.
        for change in raw.shapeChanges.sorted(by: { $0.t < $1.t }) {
            let moved = CursorShapeChange(t: pauses.recordingTime(change.t), shape: change.shape)
            if let last = kept.shapeChanges.last, last.t == moved.t {
                kept.shapeChanges[kept.shapeChanges.count - 1] = moved
            } else {
                kept.shapeChanges.append(moved)
            }
        }
        return track(from: kept, start: pauses.recordingTime(start), duration: duration)
    }

    nonisolated static func track(from raw: RawTrack, start: Double, duration: Double) -> CursorTrack {
        let end = max(duration, 0)
        var track = CursorTrack()

        // Positions.
        let samples = raw.samples
            .map { CursorSample(t: $0.t - start, x: $0.x, y: $0.y) }
            .sorted { $0.t < $1.t }
        if let last = samples.last {
            let whole = CursorTrack(samples: samples)
            func sample(at t: Double) -> CursorSample? {
                whole.rawPosition(at: t).map { CursorSample(t: t, x: Double($0.x), y: Double($0.y)) }
            }
            if let first = sample(at: 0) { track.samples.append(first) }
            track.samples += samples.filter { $0.t > 0 && $0.t < end }
            if end > 0, last.t >= end, let final = sample(at: end) { track.samples.append(final) }
        }

        // Clics : ceux faits hors de la zone enregistrée ne sont pas dans l'image, inutile d'y zoomer.
        track.clicks = raw.clicks
            .map { CursorClick(t: $0.t - start, x: $0.x, y: $0.y, button: $0.button) }
            .filter { $0.t >= 0 && $0.t <= end && (0...1).contains($0.x) && (0...1).contains($0.y) }
            .sorted { $0.t < $1.t }

        // Formes : celle en vigueur à la première image passe à t = 0.
        let changes = raw.shapeChanges
            .map { CursorShapeChange(t: $0.t - start, shape: $0.shape) }
            .sorted { $0.t < $1.t }
        var kept: [CursorShapeChange] = []
        if let initial = changes.last(where: { $0.t <= 0 }) ?? changes.first {
            kept.append(CursorShapeChange(t: 0, shape: initial.shape))
        }
        for change in changes where change.t > 0 && change.t <= end && change.shape != kept.last?.shape {
            kept.append(change)
        }

        // On ne garde que les formes vues pendant la vidéo, renumérotées : l'identifiant d'une forme
        // est aussi sa place dans le tableau.
        var newIDs: [Int: Int] = [:]
        for change in kept where newIDs[change.shape] == nil {
            guard let shape = raw.shapes.first(where: { $0.id == change.shape }) else { continue }
            var renumbered = shape
            renumbered.id = track.shapes.count
            newIDs[change.shape] = renumbered.id
            track.shapes.append(renumbered)
        }
        for change in kept {
            guard let id = newIDs[change.shape], id != track.shapeChanges.last?.shape else { continue }
            track.shapeChanges.append(CursorShapeChange(t: change.t, shape: id))
        }
        return track
    }
}
