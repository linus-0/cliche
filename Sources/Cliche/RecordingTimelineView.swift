import AppKit
import SwiftUI

// Ligne de temps du montage d'un enregistrement : barre de commandes, règle graduée,
// piste des passages, piste des zooms et tête de lecture.
//
// Tout est placé en temps de SORTIE : x = temps de sortie × points par seconde. Par défaut toute
// la vidéo montée tient dans la largeur disponible ; on peut agrandir la ligne de temps (pincement,
// ⌘ + défilement, réglette) et la faire défiler pour travailler finement sur une longue vidéo.

// MARK: - Formats d'affichage (virgule décimale)

enum RecordingUIFormat {
    /// « 2,0 » : nombre à virgule, quels que soient les réglages régionaux.
    static func decimal(_ value: Double, digits: Int = 1) -> String {
        String(format: "%.\(digits)f", value).replacingOccurrences(of: ".", with: ",")
    }

    /// « ×2,0 » : force d'un zoom, taille du curseur.
    static func factor(_ value: Double) -> String {
        "×" + decimal(value)
    }

    /// « ×2 », « ×1,5 », « ×0,5 » : vitesse de lecture.
    static func speed(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        if rounded == rounded.rounded() { return "×\(Int(rounded))" }
        var text = decimal(rounded, digits: 2)
        if text.hasSuffix("0") { text.removeLast() }
        return "×" + text
    }

    /// « 0,7 s »
    static func seconds(_ value: Double) -> String {
        decimal(value) + " s"
    }

    /// « 50 % »
    static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded())) %"
    }

    /// « 0:03,5 » : minutes, secondes et dixièmes.
    static func time(_ seconds: Double) -> String {
        formatTime(seconds)
    }

    /// Durée courte d'un passage : « 3,2 s » en dessous d'une minute, « 1:05,0 » au-delà.
    static func duration(_ value: Double) -> String {
        value < 60 ? seconds(value) : time(value)
    }
}

// MARK: - Calculs de la ligne de temps (sans interface)

enum TimelineMath {
    /// Bords d'un zoom en temps de sortie. Un bord coupé est ramené au bord gardé le plus proche ;
    /// nil si le zoom est entièrement hors des passages gardés.
    static func zoomOutputRange(_ segment: ZoomSegment, in timeline: ClipTimeline) -> ClosedRange<Double>? {
        guard timeline.clips.contains(where: { $0.start < segment.end && $0.end > segment.start }) else { return nil }
        let start = timeline.outputTime(source: segment.start) ?? timeline.nearestOutputTime(source: segment.start)
        let end = timeline.outputTime(source: segment.end) ?? timeline.nearestOutputTime(source: segment.end)
        guard end > start else { return nil }
        return start...end
    }

    /// Plage libre (temps source) dans laquelle un zoom peut bouger sans toucher ses voisins.
    static func freeRange(for segment: ZoomSegment, among segments: [ZoomSegment], duration: Double) -> ClosedRange<Double> {
        let middle = (segment.start + segment.end) / 2
        var lower = 0.0
        var upper = duration
        for other in segments where other.id != segment.id {
            if other.end <= middle { lower = max(lower, other.end) }
            if other.start >= middle { upper = min(upper, other.start) }
        }
        return lower...max(lower, upper)
    }

    /// Zoom déplacé de `delta` secondes de sortie : sa durée à l'écran est gardée.
    /// Renvoie les nouveaux bords en temps source, ou nil s'il n'y a pas la place.
    static func movedZoom(outputStart: Double, outputEnd: Double, delta: Double,
                          timeline: ClipTimeline, free: ClosedRange<Double>) -> (start: Double, end: Double)? {
        let minimum = RecordingEditorState.minimumZoomLength
        let bounds = outputBounds(of: free, in: timeline)
        let length = max(0, outputEnd - outputStart)
        // Contre un voisin ou un bout de la vidéo, le zoom bute sans rétrécir.
        let newStart = max(min(outputStart + delta, bounds.upperBound - length), bounds.lowerBound)
        let newEnd = min(newStart + length, bounds.upperBound)
        var start = max(timeline.sourceTime(output: newStart), free.lowerBound)
        var end = min(sourceTime(outputEnd: newEnd, in: timeline), free.upperBound)
        if end - start < minimum {
            end = min(start + minimum, free.upperBound)
            start = max(free.lowerBound, min(start, end - minimum))
        }
        guard end - start >= minimum - 0.0001 else { return nil }
        return (start, end)
    }

    /// Nouveau début (temps source) d'un zoom dont on tire le bord gauche de `delta` secondes de sortie.
    static func resizedZoomStart(outputStart: Double, outputEnd: Double, sourceEnd: Double, delta: Double,
                                 timeline: ClipTimeline, free: ClosedRange<Double>) -> Double? {
        let minimum = RecordingEditorState.minimumZoomLength
        let bounds = outputBounds(of: free, in: timeline)
        let newOutput = min(max(outputStart + delta, bounds.lowerBound), outputEnd)
        let start = max(free.lowerBound, min(timeline.sourceTime(output: newOutput), sourceEnd - minimum))
        guard sourceEnd - start >= minimum - 0.0001 else { return nil }
        return start
    }

    /// Nouvelle fin (temps source) d'un zoom dont on tire le bord droit de `delta` secondes de sortie.
    static func resizedZoomEnd(outputStart: Double, outputEnd: Double, sourceStart: Double, delta: Double,
                               timeline: ClipTimeline, free: ClosedRange<Double>) -> Double? {
        let minimum = RecordingEditorState.minimumZoomLength
        let bounds = outputBounds(of: free, in: timeline)
        let newOutput = max(min(outputEnd + delta, bounds.upperBound), outputStart)
        let end = min(free.upperBound, max(sourceTime(outputEnd: newOutput, in: timeline), sourceStart + minimum))
        guard end - sourceStart >= minimum - 0.0001 else { return nil }
        return end
    }

    /// Plage libre d'un zoom, ramenée en temps de sortie (une borne coupée va au bord gardé le plus proche).
    static func outputBounds(of free: ClosedRange<Double>, in timeline: ClipTimeline) -> ClosedRange<Double> {
        let lower = min(max(timeline.nearestOutputTime(source: free.lowerBound), 0), timeline.outputDuration)
        let upper = min(max(timeline.nearestOutputTime(source: free.upperBound), lower), timeline.outputDuration)
        return lower...max(lower, upper)
    }

    /// Temps source d'une FIN de bloc placée à l'instant de sortie `time`. À la jonction de deux passages,
    /// c'est la fin du premier (et non le début du suivant, comme `sourceTime(output:)`), pour que le bloc
    /// n'englobe pas la partie coupée entre les deux.
    static func sourceTime(outputEnd time: Double, in timeline: ClipTimeline) -> Double {
        guard !timeline.clips.isEmpty else { return 0 }
        var index = 0
        for candidate in timeline.clips.indices where time > timeline.outputStarts[candidate] + 0.000001 {
            index = candidate
        }
        let clip = timeline.clips[index]
        let local = max(0, time - timeline.outputStarts[index]) * clip.speed
        return min(clip.start + local, clip.end)
    }

    /// Pas de la règle : écart entre deux libellés (en secondes) et nombre de petites graduations entre eux.
    static func rulerStep(pointsPerSecond: Double, minimumSpacing: Double = 64) -> (major: Double, divisions: Int) {
        let steps: [(Double, Int)] = [
            (0.1, 2), (0.2, 2), (0.5, 5), (1, 2), (2, 2), (5, 5), (10, 2), (15, 3), (30, 3),
            (60, 4), (120, 4), (300, 5), (600, 2), (900, 3), (1800, 3), (3600, 4)
        ]
        guard pointsPerSecond > 0 else { return (1, 2) }
        for (major, divisions) in steps where major * pointsPerSecond >= minimumSpacing {
            return (major, divisions)
        }
        var major = 7200.0
        while major * pointsPerSecond < minimumSpacing { major *= 2 }
        return (major, 2)
    }

    /// Libellé d'une graduation : « 0:05 », ou « 0:00,5 » quand le pas est inférieur à la seconde.
    static func rulerLabel(_ time: Double, step: Double) -> String {
        if step < 1 { return RecordingUIFormat.time(time) }
        let total = Int(time.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Échelle : temps de sortie ↔ points

struct TimelineScale {
    /// Largeur visible, en points.
    let width: CGFloat
    /// Durée (temps de sortie) de toute la ligne de temps.
    let duration: Double
    /// 1 = toute la durée tient dans la largeur ; 4 = on en voit un quart.
    var zoom = 1.0
    /// Début de la partie visible, en fraction de la durée.
    var scroll = 0.0
    /// Décalage du contenu, en secondes (pendant qu'on rogne le début d'un passage).
    var shift = 0.0

    var pointsPerSecond: Double {
        duration > 0 && width > 0 ? Double(width) * max(zoom, 1) / duration : 0
    }

    /// Premier instant visible, au bord gauche.
    var visibleStart: Double { scroll * duration }

    func x(_ time: Double) -> CGFloat {
        CGFloat((time + shift - visibleStart) * pointsPerSecond)
    }

    func length(_ seconds: Double) -> CGFloat {
        CGFloat(max(0, seconds) * pointsPerSecond)
    }

    func time(atX x: CGFloat) -> Double {
        let scale = pointsPerSecond
        return scale > 0 ? Double(x) / scale - shift + visibleStart : 0
    }
}

private enum TimelineMetrics {
    static let bar: CGFloat = 40
    static let top: CGFloat = 4
    static let ruler: CGFloat = 24
    static let clipTrack: CGFloat = 42
    static let gap: CGFloat = 6
    static let zoomTrack: CGFloat = 32
    /// Sous les pistes : la barre de défilement (visible quand la ligne de temps est agrandie) et un peu d'air.
    static let scrollbar: CGFloat = 6
    static let bottom: CGFloat = 10
    static let side: CGFloat = 14

    static let clipY = ruler
    static let zoomY = ruler + clipTrack + gap
    static let tracks = ruler + clipTrack + gap + zoomTrack
    static let total = bar + top + tracks + bottom
}

/// Geste en cours sur un bloc (passage ou zoom), avec les valeurs relevées à son début.
private struct BlockDrag {
    enum Kind {
        case clipStart, clipBody, clipEnd
        case zoomStart, zoomBody, zoomEnd
    }

    let id: UUID
    let kind: Kind
    /// Échelle au début du geste : elle ne doit pas changer en cours de route.
    let pointsPerSecond: Double
    /// Vrai une fois que la souris a vraiment bougé (un simple clic ne modifie rien).
    var moved = false
    /// Bornes du bloc en temps source.
    var sourceStart = 0.0
    var sourceEnd = 0.0
    /// Bornes affichées en temps de sortie (zooms).
    var outputStart = 0.0
    var outputEnd = 0.0
    /// Vitesse du passage.
    var speed = 1.0
    /// Plage libre autour du zoom, en temps source.
    var free: ClosedRange<Double> = 0...0
}

// MARK: - Ligne de temps

struct RecordingTimelineView: View {
    @ObservedObject var state: RecordingEditorState
    /// Vignettes de la vidéo, dessinées dans la piste des passages (nil : piste unie).
    private let filmstrip: Filmstrip?
    /// Document dont on montre les annotations sous les zooms (nil : pas de piste d'annotations).
    private let doc: EditorDocument?
    /// Nombre de rangées de la piste des annotations (0 : pas de piste).
    private let annotationLanes: Int

    @State private var drag: BlockDrag?
    /// Durée de sortie au début d'un rognage : l'échelle reste figée tant qu'on tient le bord.
    @State private var frozenDuration: Double?
    @GestureState private var gestureActive = false
    /// Position de la souris au-dessus de la piste des zooms (nil : elle n'y est pas).
    @State private var zoomHoverX: CGFloat?
    @FocusState private var focused: Bool

    fileprivate static let space = "ligne-de-temps"

    /// - Parameters:
    ///   - doc: document dont on montre les annotations, chacune sur le passage où elle est visible.
    ///   - annotationLanes: nombre de rangées de cette piste (voir `annotationLanes(for:)`).
    init(state: RecordingEditorState, filmstrip: Filmstrip? = nil, doc: EditorDocument? = nil, annotationLanes: Int = 0) {
        _state = ObservedObject(wrappedValue: state)
        self.filmstrip = filmstrip
        self.doc = doc
        self.annotationLanes = doc == nil ? 0 : max(0, annotationLanes)
    }

    /// Rangées de la piste des annotations. Toujours le même nombre, qu'il y ait des annotations ou non :
    /// la zone de dessin ne doit pas changer de taille au moment où on en trace une. Au-delà de trois
    /// annotations, elles se partagent les rangées.
    static func annotationLanes(for count: Int) -> Int {
        AnnotationTrack.maximumLanes
    }

    /// Hauteur de la ligne de temps, avec sa piste d'annotations.
    static func height(annotationLanes lanes: Int) -> CGFloat {
        TimelineMetrics.total + annotationHeight(lanes)
    }

    private static func annotationHeight(_ lanes: Int) -> CGFloat {
        lanes > 0 ? TimelineMetrics.gap + CGFloat(lanes) * AnnotationTrack.lane : 0
    }

    /// Hauteur des pistes : règle, passages, zooms, et annotations s'il y en a.
    private var tracksHeight: CGFloat {
        TimelineMetrics.tracks + Self.annotationHeight(annotationLanes)
    }

    var body: some View {
        VStack(spacing: 0) {
            commandBar
            tracks
        }
        .frame(height: Self.height(annotationLanes: annotationLanes))
        .focusable(true, interactions: .edit)
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in
            if deletable != nil {
                deleteSelection()
                return .handled
            }
            // Rien de sélectionné dans les passages ni les zooms : la touche vaut pour l'annotation choisie
            // dans sa piste.
            if let doc, doc.videoMode == .annotate, doc.selectedID != nil {
                doc.deleteSelected()
                return .handled
            }
            return .ignored
        }
        .onChange(of: gestureActive) { _, active in
            if !active { endDrag() }
        }
    }

    // MARK: Barre de commandes

    private var commandBar: some View {
        ViewThatFits(in: .horizontal) {
            commandRow(compact: false)
            commandRow(compact: true)
        }
        .padding(.horizontal, TimelineMetrics.side)
        // Même en version compacte, la barre ne doit pas élargir la fenêtre : au pire, elle est rognée.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .frame(height: TimelineMetrics.bar)
        .clipped()
    }

    private func commandRow(compact: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                focused = true
                state.togglePlay()
            } label: {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 14)
            }
            .help(state.isPlaying ? "Mettre en pause" : "Lire la vidéo")

            HStack(spacing: 4) {
                Text(RecordingUIFormat.time(state.currentTime))
                Text("/ " + RecordingUIFormat.time(state.outputDuration))
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .help("Position de la lecture / durée de la vidéo montée")

            Divider().frame(height: 22)

            Button {
                focused = true
                // Le passage créé devient la seule sélection (comme après un clic sur un bloc).
                if state.cut(atOutput: state.currentTime) { state.selectedSegmentID = nil }
            } label: {
                Label("Couper", systemImage: "scissors")
            }
            .disabled(!canSplit)
            .help(canSplit ? "Couper le passage et le zoom en deux à la tête de lecture (C)"
                           : "Place la tête de lecture à l'endroit où couper (pas trop près d'un bord)")

            speedMenu(compact: compact)

            Divider().frame(height: 22)

            Button {
                focused = true
                if state.addZoom(atOutput: state.currentTime) != nil {
                    state.selectedClipID = nil
                } else {
                    NSSound.beep()
                }
            } label: {
                Label("Zoom", systemImage: "plus.magnifyingglass")
            }
            .disabled(!canAddZoom)
            .help(canAddZoom ? "Ajouter un zoom à la tête de lecture" : "Pas assez de place ici pour un nouveau zoom")

            Button {
                focused = true
                state.regenerateAutoZooms()
            } label: {
                Label("Zooms auto", systemImage: "wand.and.stars")
            }
            .disabled(!state.hasCursor)
            .help(state.hasCursor ? "Recréer les zooms automatiques à partir des clics de souris"
                                  : "Cette vidéo n'a pas de suivi de la souris")

            Spacer(minLength: 8)

            Slider(value: timelineZoomBinding, in: 0...1) {
                Text("Agrandissement de la ligne de temps")
            } minimumValueLabel: {
                Image(systemName: "minus").font(.caption2)
            } maximumValueLabel: {
                Image(systemName: "plus").font(.caption2)
            }
            .labelsHidden()
            .controlSize(.mini)
            .frame(width: compact ? 84 : 110)
            .help("Agrandir la ligne de temps pour travailler finement. Aussi : pincer, ou ⌘ + défilement, au-dessus des pistes.")

            Button {
                focused = true
                deleteSelection()
            } label: {
                Image(systemName: "trash")
            }
            .disabled(deletable == nil)
            .help(deleteHelp)

            Divider().frame(height: 22)

            Button { state.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(.borderless)
                .disabled(!state.canUndo)
                .help("Annuler la dernière modification du montage")
            Button { state.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .buttonStyle(.borderless)
                .disabled(!state.canRedo)
                .help("Rétablir la modification annulée")
        }
        .labelStyle(CommandLabelStyle(compact: compact))
    }

    private func speedMenu(compact: Bool) -> some View {
        let clip = selectedClip
        return Menu {
            ForEach(RecordingEditorState.speeds, id: \.self) { speed in
                Toggle(RecordingUIFormat.speed(speed), isOn: Binding(
                    get: { clip?.speed == speed },
                    set: { isOn in
                        if isOn, let clip { state.setClipSpeed(clip.id, speed: speed) }
                    }
                ))
            }
        } label: {
            if compact {
                Image(systemName: "speedometer")
            } else {
                Label("Vitesse", systemImage: "speedometer")
            }
        }
        .fixedSize()
        .disabled(clip == nil)
        .help(clip == nil ? "Sélectionne un passage pour changer sa vitesse" : "Vitesse du passage sélectionné")
    }

    /// La réglette va de « tout voir » à l'agrandissement maximal, sur une échelle logarithmique :
    /// chaque cran double ce qu'on voit.
    private var timelineZoomBinding: Binding<Double> {
        let top = log2(RecordingEditorState.maximumTimelineZoom)
        return Binding(
            get: { log2(max(state.timelineZoom, 1)) / top },
            set: { value in
                // On zoome autour de la tête de lecture si elle est visible, sinon autour du milieu.
                let visible = state.timelineVisibleFraction
                let position = state.outputDuration > 0 ? state.currentTime / state.outputDuration : 0
                let anchor = (position - state.timelineScroll) / visible
                state.setTimelineZoom(pow(2, value * top), anchor: (0...1).contains(anchor) ? anchor : 0.5)
            }
        )
    }

    // MARK: Ce que les commandes peuvent faire

    private var selectedClip: Clip? {
        guard let id = state.selectedClipID else { return nil }
        return state.edit.clips.first { $0.id == id }
    }

    private var canSplit: Bool {
        state.canCut(atOutput: state.currentTime)
    }

    /// Même règle que `addZoom(atOutput:)` : pas dans un zoom existant, et assez de place avant le suivant.
    private var canAddZoom: Bool {
        let source = state.timeline.sourceTime(output: state.currentTime)
        var upper = state.duration
        for segment in state.edit.segments {
            if segment.start < source && segment.end > source { return false }
            if segment.start >= source { upper = min(upper, segment.start) }
        }
        return min(source + 2, upper) - source >= RecordingEditorState.minimumZoomLength
    }

    private enum Deletable {
        case zoom(UUID)
        case clip(UUID)
    }

    /// Ce que la corbeille supprimerait : le zoom sélectionné, sinon le passage sélectionné (s'il n'est pas le dernier).
    private var deletable: Deletable? {
        if let id = state.selectedSegmentID, state.edit.segments.contains(where: { $0.id == id }) {
            return .zoom(id)
        }
        if let id = state.selectedClipID, state.edit.clips.count > 1, state.edit.clips.contains(where: { $0.id == id }) {
            return .clip(id)
        }
        return nil
    }

    private var deleteHelp: String {
        switch deletable {
        case .zoom: return "Supprimer le zoom sélectionné (touche Suppr)"
        case .clip: return "Supprimer le passage sélectionné (touche Suppr)"
        case nil:
            return selectedClip != nil ? "Impossible de supprimer le seul passage restant"
                                       : "Sélectionne un zoom ou un passage pour le supprimer"
        }
    }

    private func deleteSelection() {
        switch deletable {
        case .zoom(let id): state.removeZoom(id)
        case .clip(let id): state.removeClip(id)
        case nil: break
        }
    }

    // MARK: Pistes

    private var displayDuration: Double {
        max(state.outputDuration, frozenDuration ?? 0, 0.001)
    }

    /// Quand on rogne le début d'un passage, le contenu est décalé pour que le bord suive la souris ;
    /// tout se remet en place quand on lâche.
    private var contentShift: Double {
        guard let frozenDuration, drag?.kind == .clipStart else { return 0 }
        return max(0, frozenDuration - state.outputDuration)
    }

    private var tracks: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let scale = TimelineScale(width: width, duration: displayDuration, zoom: state.timelineZoom,
                                      scroll: state.timelineScroll, shift: contentShift)
            let timeline = state.timeline
            let zooms = zoomPlacements(timeline)
            ZStack(alignment: .topLeading) {
                // Fond : cliquer ou glisser hors des blocs déplace la tête de lecture.
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(seekGesture(scale))

                TimelineRuler(scale: scale)
                    .frame(width: width, height: TimelineMetrics.ruler)
                    .allowsHitTesting(false)

                trackBackground(width: width, height: TimelineMetrics.clipTrack)
                    .offset(y: TimelineMetrics.clipY)
                if let filmstrip {
                    FilmstripTrack(filmstrip: filmstrip, timeline: timeline, scale: scale)
                        .frame(width: width, height: TimelineMetrics.clipTrack)
                        .offset(y: TimelineMetrics.clipY)
                        .allowsHitTesting(false)
                }
                clipBlocks(timeline, scale: scale)
                ClickMarks(times: state.track.clicks.compactMap { timeline.outputTime(source: $0.t) }, scale: scale)
                    .frame(width: width, height: TimelineMetrics.clipTrack)
                    .offset(y: TimelineMetrics.clipY)
                    .allowsHitTesting(false)

                trackBackground(width: width, height: TimelineMetrics.zoomTrack)
                    .offset(y: TimelineMetrics.zoomY)
                // Zone vide de la piste des zooms : un clic sans glisser y ajoute un zoom, glisser déplace
                // la tête de lecture comme ailleurs. Les blocs, posés au-dessus, gardent leurs propres gestes.
                Color.clear
                    .frame(width: width, height: TimelineMetrics.zoomTrack)
                    .contentShape(Rectangle())
                    .gesture(seekGesture(scale, addsZoomOnClick: true))
                    .onContinuousHover(coordinateSpace: .local) { phase in
                        switch phase {
                        case .active(let location): zoomHoverX = location.x
                        case .ended: zoomHoverX = nil
                        }
                    }
                    .help("Clique pour ajouter un zoom ici")
                    .offset(y: TimelineMetrics.zoomY)
                let ghost = zoomGhostRange(timeline, scale: scale)
                if zooms.isEmpty, ghost == nil {
                    Text(state.hasCursor ? "Aucun zoom : clique ici, ou sur « Zoom » ou « Zooms auto », pour en ajouter"
                                         : "Aucun zoom : clique ici, ou sur « Zoom », pour en ajouter un")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .frame(width: width, height: TimelineMetrics.zoomTrack)
                        .offset(y: TimelineMetrics.zoomY)
                        .allowsHitTesting(false)
                }
                if let ghost {
                    let ghostWidth: CGFloat = max(6, scale.length(ghost.upperBound - ghost.lowerBound))
                    ZoomGhostView(width: ghostWidth)
                        .frame(width: ghostWidth, height: TimelineMetrics.zoomTrack - 4)
                        .opacity(state.edit.zoom.enabled ? 1 : 0.45)
                        .offset(x: scale.x(ghost.lowerBound), y: TimelineMetrics.zoomY + 2)
                        .allowsHitTesting(false)
                }
                zoomBlocks(zooms, scale: scale)

                if let doc, annotationLanes > 0 {
                    trackBackground(width: width, height: CGFloat(annotationLanes) * AnnotationTrack.lane)
                        .offset(y: TimelineMetrics.tracks + TimelineMetrics.gap)
                    AnnotationTrack(doc: doc, state: state, scale: scale, timeline: timeline, lanes: annotationLanes)
                        .frame(width: width, height: CGFloat(annotationLanes) * AnnotationTrack.lane, alignment: .topLeading)
                        .offset(y: TimelineMetrics.tracks + TimelineMetrics.gap)
                }

                PlayheadView()
                    .frame(width: PlayheadView.width, height: tracksHeight)
                    .offset(x: scale.x(min(state.currentTime, state.outputDuration)) - PlayheadView.width / 2)
                    .allowsHitTesting(false)
            }
            .frame(width: width, height: tracksHeight, alignment: .topLeading)
            // Agrandie, la ligne de temps dépasse de chaque côté : on n'en montre que la partie visible.
            .clipped()
            .coordinateSpace(name: Self.space)
            .overlay(alignment: .bottomLeading) {
                scrollbar(width: width)
                    .offset(y: TimelineMetrics.scrollbar + 2)
            }
        }
        .frame(height: tracksHeight)
        .padding(.horizontal, TimelineMetrics.side)
        .padding(.top, TimelineMetrics.top)
        .padding(.bottom, TimelineMetrics.bottom)
    }

    /// Barre de défilement, sous les pistes, quand la ligne de temps est agrandie.
    private func scrollbar(width: CGFloat) -> some View {
        let visible = state.timelineVisibleFraction
        let thumb = max(28, width * CGFloat(visible))
        // Position du pouce : 0 au début, (largeur − pouce) à la fin.
        let progress = visible < 1 ? state.timelineScroll / (1 - visible) : 0
        return ZStack(alignment: .leading) {
            Capsule().fill(Color.primary.opacity(0.08))
            Capsule().fill(Color.primary.opacity(0.32))
                .frame(width: thumb)
                .offset(x: (width - thumb) * CGFloat(progress))
        }
        .frame(width: width, height: TimelineMetrics.scrollbar)
        .contentShape(Rectangle().inset(by: -3))
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    // Le pouce vient se centrer sous la souris.
                    guard width > thumb else { return }
                    let wanted = Double((value.location.x - thumb / 2) / (width - thumb))
                    state.setTimelineScroll(min(max(wanted, 0), 1) * (1 - visible))
                }
        )
        .opacity(state.timelineZoom > 1 ? 1 : 0)
        .allowsHitTesting(state.timelineZoom > 1)
        .help("Faire défiler la ligne de temps")
    }

    private func trackBackground(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.primary.opacity(0.06))
            .frame(width: width, height: height)
            .allowsHitTesting(false)
    }

    private func clipBlocks(_ timeline: ClipTimeline, scale: TimelineScale) -> some View {
        ForEach(Array(timeline.clips.enumerated()), id: \.element.id) { index, clip in
            let width = max(1, scale.length(clip.outputDuration))
            ClipBlockView(clip: clip, isSelected: state.selectedClipID == clip.id, width: width)
                .overlay {
                    blockHandles(id: clip.id, width: width, scale: scale,
                                 start: .clipStart, middle: .clipBody, end: .clipEnd)
                }
                .frame(width: width, height: TimelineMetrics.clipTrack)
                .help("Passage de \(RecordingUIFormat.duration(clip.outputDuration)) : clique pour le sélectionner, tire un bord pour le rogner")
                .offset(x: scale.x(timeline.outputStarts[index]), y: TimelineMetrics.clipY)
        }
    }

    private struct ZoomPlacement: Identifiable {
        let segment: ZoomSegment
        let range: ClosedRange<Double>
        var id: UUID { segment.id }
    }

    private func zoomPlacements(_ timeline: ClipTimeline) -> [ZoomPlacement] {
        state.edit.segments.compactMap { segment in
            TimelineMath.zoomOutputRange(segment, in: timeline).map { ZoomPlacement(segment: segment, range: $0) }
        }
    }

    private func zoomBlocks(_ zooms: [ZoomPlacement], scale: TimelineScale) -> some View {
        ForEach(zooms) { zoom in
            let width: CGFloat = max(6, scale.length(zoom.range.upperBound - zoom.range.lowerBound))
            let x: CGFloat = scale.x(zoom.range.lowerBound)
            ZoomBlockView(segment: zoom.segment, isSelected: state.selectedSegmentID == zoom.id, width: width)
                .overlay {
                    blockHandles(id: zoom.id, width: width, scale: scale,
                                 start: .zoomStart, middle: .zoomBody, end: .zoomEnd)
                }
                .frame(width: width, height: TimelineMetrics.zoomTrack - 4)
                .opacity(state.edit.zoom.enabled ? 1 : 0.45)
                .help(zoomHelp(zoom.segment))
                .offset(x: x, y: TimelineMetrics.zoomY + 2)
        }
    }

    private func zoomHelp(_ segment: ZoomSegment) -> String {
        let name = segment.isAutomatic ? "Zoom automatique" : "Zoom"
        return "\(name) \(RecordingUIFormat.factor(segment.scale)) : glisse pour le déplacer, tire un bord pour changer sa durée"
    }

    /// Zones sensibles d'un bloc : bord gauche, corps, bord droit. Chacune porte son propre geste,
    /// si bien que le rôle du geste ne dépend d'aucun calcul de position.
    private func blockHandles(id: UUID, width: CGFloat, scale: TimelineScale,
                              start: BlockDrag.Kind, middle: BlockDrag.Kind, end: BlockDrag.Kind) -> some View {
        let handle = min(8, width / 3)
        return HStack(spacing: 0) {
            Color.clear
                .frame(width: handle)
                .contentShape(Rectangle())
                .gesture(blockGesture(start, id: id, scale: scale))
                .modifier(ResizeCursorOnHover())
            Color.clear
                .contentShape(Rectangle())
                .gesture(blockGesture(middle, id: id, scale: scale))
            Color.clear
                .frame(width: handle)
                .contentShape(Rectangle())
                .gesture(blockGesture(end, id: id, scale: scale))
                .modifier(ResizeCursorOnHover())
        }
    }

    // MARK: Gestes

    /// `addsZoomOnClick` : pour la piste des zooms, où un clic sans glisser ajoute aussi un zoom.
    private func seekGesture(_ scale: TimelineScale, addsZoomOnClick: Bool = false) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                focused = true
                // La souris peut sortir des pistes : la tête de lecture reste dans la partie visible.
                let x = min(max(value.location.x, 0), scale.width)
                state.seek(toOutput: scale.time(atX: x))
            }
            .onEnded { value in
                // Un clic : la souris n'a presque pas bougé entre l'appui et le relâchement.
                guard addsZoomOnClick,
                      abs(value.translation.width) < 3, abs(value.translation.height) < 3 else { return }
                let x = min(max(value.startLocation.x, 0), scale.width)
                let time = scale.time(atX: x)
                // Pas de place ici : le clic n'a fait que déplacer la tête de lecture.
                guard state.addZoom(centeredAtOutput: time) != nil else { return }
                state.selectedClipID = nil
                state.seek(toOutput: time)
            }
    }

    /// Bords (temps de sortie) du zoom qu'un clic ajouterait sous la souris, pour le dessiner en fantôme.
    /// Nil hors de la piste, sur un zoom existant, sans place, ou pendant qu'on manipule un bloc.
    private func zoomGhostRange(_ timeline: ClipTimeline, scale: TimelineScale) -> ClosedRange<Double>? {
        guard let x = zoomHoverX, drag == nil, !gestureActive, x >= 0, x <= scale.width,
              let range = state.zoomRange(centeredAtOutput: scale.time(atX: x)) else { return nil }
        let preview = ZoomSegment(start: range.lowerBound, end: range.upperBound, scale: state.edit.zoom.scale)
        return TimelineMath.zoomOutputRange(preview, in: timeline)
    }

    /// Le déplacement est mesuré dans le repère fixe des pistes : il reste juste même si le bloc bouge sous la souris.
    private func blockGesture(_ kind: BlockDrag.Kind, id: UUID, scale: TimelineScale) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .updating($gestureActive) { _, active, _ in active = true }
            .onChanged { value in
                dragChanged(kind, id: id, translation: value.translation.width, scale: scale)
            }
            .onEnded { _ in endDrag() }
    }

    private func dragChanged(_ kind: BlockDrag.Kind, id: UUID, translation: CGFloat, scale: TimelineScale) {
        var session: BlockDrag
        if let current = drag, current.id == id, current.kind == kind {
            session = current
        } else {
            // Début du geste : le bloc est sélectionné dès l'appui.
            select(kind, id: id)
            guard let started = makeSession(kind, id: id, scale: scale) else { return }
            session = started
            drag = started
        }
        if !session.moved {
            guard kind != .clipBody, abs(translation) >= 3 else { return }
            session.moved = true
            drag = session
            // Une seule annulation pour tout le geste.
            state.registerUndo()
            if kind == .clipStart || kind == .clipEnd { frozenDuration = state.outputDuration }
        }
        apply(session, translation: Double(translation))
    }

    private func select(_ kind: BlockDrag.Kind, id: UUID) {
        focused = true
        switch kind {
        case .clipStart, .clipBody, .clipEnd:
            if state.selectedClipID != id { state.selectedClipID = id }
            if state.selectedSegmentID != nil { state.selectedSegmentID = nil }
        case .zoomStart, .zoomBody, .zoomEnd:
            if state.selectedSegmentID != id { state.selectedSegmentID = id }
            if state.selectedClipID != nil { state.selectedClipID = nil }
        }
    }

    private func makeSession(_ kind: BlockDrag.Kind, id: UUID, scale: TimelineScale) -> BlockDrag? {
        let pointsPerSecond = scale.pointsPerSecond
        guard pointsPerSecond > 0 else { return nil }
        var session = BlockDrag(id: id, kind: kind, pointsPerSecond: pointsPerSecond)
        switch kind {
        case .clipStart, .clipBody, .clipEnd:
            guard let clip = state.edit.clips.first(where: { $0.id == id }) else { return nil }
            session.sourceStart = clip.start
            session.sourceEnd = clip.end
            session.speed = max(clip.speed, 0.01)
        case .zoomStart, .zoomBody, .zoomEnd:
            guard let segment = state.edit.segments.first(where: { $0.id == id }),
                  let range = TimelineMath.zoomOutputRange(segment, in: state.timeline) else { return nil }
            session.sourceStart = segment.start
            session.sourceEnd = segment.end
            session.outputStart = range.lowerBound
            session.outputEnd = range.upperBound
            session.free = TimelineMath.freeRange(for: segment, among: state.edit.segments, duration: state.duration)
        }
        return session
    }

    private func apply(_ session: BlockDrag, translation: Double) {
        // Déplacement en secondes de sortie, à l'échelle du début du geste.
        let delta = translation / session.pointsPerSecond
        switch session.kind {
        case .clipBody:
            break
        case .clipStart:
            // Temps source = temps de sortie × vitesse du passage.
            state.trimClip(session.id, start: session.sourceStart + delta * session.speed)
        case .clipEnd:
            state.trimClip(session.id, end: session.sourceEnd + delta * session.speed)
        case .zoomBody:
            if let moved = TimelineMath.movedZoom(outputStart: session.outputStart, outputEnd: session.outputEnd,
                                                  delta: delta, timeline: state.timeline, free: session.free) {
                state.updateZoom(session.id, start: moved.start, end: moved.end)
            }
        case .zoomStart:
            if let start = TimelineMath.resizedZoomStart(outputStart: session.outputStart, outputEnd: session.outputEnd,
                                                         sourceEnd: session.sourceEnd, delta: delta,
                                                         timeline: state.timeline, free: session.free) {
                state.updateZoom(session.id, start: start, end: session.sourceEnd)
            }
        case .zoomEnd:
            if let end = TimelineMath.resizedZoomEnd(outputStart: session.outputStart, outputEnd: session.outputEnd,
                                                     sourceStart: session.sourceStart, delta: delta,
                                                     timeline: state.timeline, free: session.free) {
                state.updateZoom(session.id, start: session.sourceStart, end: end)
            }
        }
    }

    /// Fin du geste (ou geste interrompu) : l'échelle figée est relâchée en douceur.
    private func endDrag() {
        guard drag != nil || frozenDuration != nil else { return }
        if frozenDuration != nil {
            withAnimation(.easeOut(duration: 0.18)) {
                drag = nil
                frozenDuration = nil
            }
        } else {
            drag = nil
        }
    }
}

// MARK: - Éléments de la ligne de temps

/// Libellé des boutons : icône et titre, ou icône seule quand la place manque.
private struct CommandLabelStyle: LabelStyle {
    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            if !compact {
                configuration.title
            }
        }
    }
}

/// Curseur « redimensionner » au survol d'un bord.
private struct ResizeCursorOnHover: ViewModifier {
    @State private var pushed = false

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                if inside, !pushed {
                    NSCursor.resizeLeftRight.push()
                    pushed = true
                } else if !inside, pushed {
                    NSCursor.pop()
                    pushed = false
                }
            }
            .onDisappear {
                if pushed {
                    NSCursor.pop()
                    pushed = false
                }
            }
    }
}

/// Deux petites poignées, visibles sur le bloc sélectionné.
private struct BlockGrips: View {
    let color: Color

    var body: some View {
        HStack {
            Capsule().fill(color).frame(width: 2, height: 12)
            Spacer(minLength: 0)
            Capsule().fill(color).frame(width: 2, height: 12)
        }
        .padding(.horizontal, 4)
    }
}

private struct ClipBlockView: View {
    let clip: Clip
    let isSelected: Bool
    let width: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        ZStack {
            shape.fill(Color.accentColor.opacity(isSelected ? 0.42 : 0.2))
            shape.strokeBorder(Color.accentColor.opacity(isSelected ? 1 : 0.5), lineWidth: isSelected ? 2 : 1)
            label
            if isSelected, width >= 28 {
                BlockGrips(color: Color.accentColor)
            }
        }
        // Un filet sépare deux passages voisins.
        .padding(.horizontal, width > 3 ? 0.5 : 0)
        .clipped()
    }

    /// Sur une pastille : lisible aussi par-dessus les vignettes de la vidéo.
    private var durationText: some View {
        Text(RecordingUIFormat.duration(clip.outputDuration))
            .font(.caption)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(.regularMaterial, in: Capsule())
    }

    private var speedBadge: some View {
        Text(RecordingUIFormat.speed(clip.speed))
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .foregroundStyle(Color.white)
            .background(Color.accentColor, in: Capsule())
    }

    /// Durée et pastille de vitesse, selon la place disponible.
    @ViewBuilder
    private var label: some View {
        if clip.speed != 1 {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    durationText
                    speedBadge
                }
                .padding(.horizontal, 6)
                speedBadge.padding(.horizontal, 3)
                Color.clear.frame(width: 0, height: 0)
            }
        } else {
            ViewThatFits(in: .horizontal) {
                durationText.padding(.horizontal, 6)
                Color.clear.frame(width: 0, height: 0)
            }
        }
    }
}

private struct ZoomBlockView: View {
    let segment: ZoomSegment
    let isSelected: Bool
    let width: CGFloat

    private let tint = Color.indigo

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        ZStack {
            shape.fill(tint.opacity(isSelected ? 0.45 : (segment.isAutomatic ? 0.14 : 0.28)))
            // Zoom automatique : contour en pointillés. Zoom manuel : contour plein.
            shape.strokeBorder(tint.opacity(isSelected ? 1 : 0.65),
                               style: StrokeStyle(lineWidth: isSelected ? 2 : 1, dash: segment.isAutomatic ? [4, 3] : []))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 3) {
                    if segment.isAutomatic {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 9))
                    }
                    scaleText
                }
                .padding(.horizontal, 9)
                scaleText.padding(.horizontal, 3)
                Color.clear.frame(width: 0, height: 0)
            }
            if isSelected, width >= 28 {
                BlockGrips(color: tint)
            }
        }
        .clipped()
    }

    private var scaleText: some View {
        Text(RecordingUIFormat.factor(segment.scale))
            .font(.caption)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
    }
}

/// Fantôme du zoom qu'un clic ajouterait, au survol d'une zone vide de la piste des zooms.
private struct ZoomGhostView: View {
    let width: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        ZStack {
            shape.fill(Color.indigo.opacity(0.08))
            shape.strokeBorder(Color.indigo.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            if width >= 18 {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.indigo.opacity(0.8))
            }
        }
    }
}

/// Règle graduée : graduations et libellés espacés selon la durée affichée.
private struct TimelineRuler: View {
    let scale: TimelineScale

    var body: some View {
        Canvas { context, size in
            let pointsPerSecond = scale.pointsPerSecond
            guard pointsPerSecond > 0, size.width > 0 else { return }
            let step = TimelineMath.rulerStep(pointsPerSecond: pointsPerSecond)
            let minor = step.major / Double(step.divisions)
            // On gradue le temps visible, du bord gauche au bord droit.
            let visibleStart = max(0, scale.time(atX: 0))
            let visibleEnd = max(visibleStart, scale.time(atX: size.width))
            let first = max(Int((visibleStart / minor).rounded(.down)), 0)
            let last = min(max(Int((visibleEnd / minor + 0.0001).rounded(.down)), first), first + 4000)
            for index in first...last {
                let time = Double(index) * minor
                let x = scale.x(time).rounded() + 0.5
                guard x >= 0, x <= size.width + 0.5 else { continue }
                let isMajor = index % step.divisions == 0
                var tick = Path()
                tick.move(to: CGPoint(x: x, y: size.height - (isMajor ? 8 : 4)))
                tick.addLine(to: CGPoint(x: x, y: size.height - 1))
                context.stroke(tick, with: .color(Color.secondary.opacity(isMajor ? 0.8 : 0.45)), lineWidth: 1)
                // Pas de libellé coupé par le bord droit.
                if isMajor, x + 40 <= size.width || index == first {
                    let label = Text(TimelineMath.rulerLabel(time, step: step.major))
                        .font(.system(size: 9.5))
                        .monospacedDigit()
                        .foregroundStyle(Color.secondary)
                    context.draw(label, at: CGPoint(x: x + 6, y: 1), anchor: .topLeading)
                }
            }
        }
    }
}

/// Vignettes de la vidéo sous les passages. Une seule surface de la largeur visible : on ne dessine
/// que ce qui se voit, même quand la ligne de temps est très agrandie.
private struct FilmstripTrack: View {
    @ObservedObject var filmstrip: Filmstrip
    let timeline: ClipTimeline
    let scale: TimelineScale

    var body: some View {
        Canvas { context, size in
            let frames = filmstrip.frames
            guard let sample = frames.compactMap({ $0 }).first, sample.height > 0 else { return }
            let tile = max(8, size.height * CGFloat(sample.width) / CGFloat(sample.height))
            for (index, clip) in timeline.clips.enumerated() {
                let start = scale.x(timeline.outputStarts[index])
                let length = scale.length(clip.outputDuration)
                let left = max(start, 0)
                let right = min(start + length, size.width)
                guard right - left > 1, length > 0 else { continue }
                // Mêmes coins arrondis que le bloc du passage, posé par-dessus.
                var layer = context
                layer.clip(to: Path(roundedRect: CGRect(x: start + 0.5, y: 0, width: max(1, length - 1), height: size.height),
                                    cornerRadius: 6, style: .continuous))
                // Les vignettes sont calées sur le début du passage : elles ne glissent pas quand on défile.
                var number = Int(((left - start) / tile).rounded(.down))
                while start + CGFloat(number) * tile < right {
                    let x = start + CGFloat(number) * tile
                    let fraction = Double((x + tile / 2 - start) / length)
                    let time = clip.start + min(max(fraction, 0), 1) * (clip.end - clip.start)
                    let frame = Filmstrip.index(for: time, duration: filmstrip.duration, count: frames.count)
                    if let image = frames[frame] {
                        layer.draw(Image(decorative: image, scale: 1), in: CGRect(x: x, y: 0, width: tile, height: size.height))
                    }
                    number += 1
                }
            }
        }
        .opacity(0.9)
    }
}

/// Repères discrets des clics de souris, au bas de la piste des passages.
private struct ClickMarks: View {
    /// Instants des clics gardés, en temps de sortie.
    let times: [Double]
    let scale: TimelineScale

    var body: some View {
        Canvas { context, size in
            for time in times {
                let x = scale.x(time)
                guard x >= 0, x <= size.width else { continue }
                let dot = CGRect(x: x - 1.5, y: size.height - 7, width: 3, height: 3)
                context.fill(Path(ellipseIn: dot), with: .color(Color.primary.opacity(0.5)))
            }
        }
    }
}

/// Tête de lecture : un trait vertical sur toutes les pistes, coiffé d'un petit repère.
private struct PlayheadView: View {
    static let width: CGFloat = 9

    var body: some View {
        VStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .frame(width: Self.width, height: 10)
            Rectangle()
                .frame(width: 1.5)
        }
        .foregroundStyle(Color(nsColor: .systemRed))
    }
}

// MARK: - Piste des annotations

/// Une barre par annotation, de l'instant où elle apparaît à celui où elle disparaît (toute la largeur si
/// elle reste pendant toute la vidéo). Cliquer la sélectionne ; tirer un bord limite son passage ; glisser
/// la barre déplace un passage déjà limité.
private struct AnnotationTrack: View {
    @ObservedObject var doc: EditorDocument
    @ObservedObject var state: RecordingEditorState
    let scale: TimelineScale
    let timeline: ClipTimeline
    let lanes: Int

    /// Hauteur d'une rangée.
    static let lane: CGFloat = 18
    static let maximumLanes = 3

    private enum Edge {
        case start, body, end
    }

    /// Geste en cours, avec les valeurs relevées à son début.
    private struct Drag {
        let id: UUID
        let edge: Edge
        /// Bornes de la barre au début du geste, en temps de sortie.
        let outputStart: Double
        let outputEnd: Double
        /// Passage de l'annotation au début du geste, en temps de la vidéo d'origine.
        let start: Double?
        let end: Double?
    }

    @State private var drag: Drag?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if doc.annotations.isEmpty {
                Text("Annotations : passe en mode « Annoter » pour dessiner sur la vidéo ; chacune aura ici sa barre")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
            ForEach(Array(doc.annotations.enumerated()), id: \.element.id) { index, annotation in
                let range = outputRange(annotation)
                let width: CGFloat = max(10, scale.length(range.upperBound - range.lowerBound))
                bar(annotation, width: width)
                    .frame(width: width, height: Self.lane - 4)
                    .offset(x: scale.x(range.lowerBound), y: CGFloat(index % max(lanes, 1)) * Self.lane + 2)
                    // Les annotations limitées à un passage passent devant celles qui couvrent toute la vidéo.
                    .zIndex(annotation.isTimed ? 1 : 0)
            }
        }
    }

    /// Bornes de la barre, en temps de sortie (celui de la ligne de temps).
    private func outputRange(_ annotation: Annotation) -> ClosedRange<Double> {
        let total = timeline.outputDuration
        let start = annotation.start.map { timeline.nearestOutputTime(source: $0) } ?? 0
        let end = annotation.end.map { timeline.nearestOutputTime(source: $0) } ?? total
        let lower = min(max(start, 0), total)
        return lower...max(lower, min(end, total))
    }

    private func bar(_ annotation: Annotation, width: CGFloat) -> some View {
        let isSelected = doc.selectedID == annotation.id
        let tint = annotation.kind.usesColor ? annotation.color.swiftUIColor : Color.gray
        let handle = min(7, width / 3)
        return RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(tint.opacity(annotation.isTimed ? 0.85 : 0.45))
            .overlay(alignment: .leading) {
                Image(systemName: annotation.kind.symbol)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 1)
                    .padding(.leading, 5)
                    .opacity(width > 22 ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.25), lineWidth: isSelected ? 2 : 1)
            )
            .overlay {
                HStack(spacing: 0) {
                    Color.clear
                        .frame(width: handle)
                        .contentShape(Rectangle())
                        .gesture(gesture(.start, annotation))
                        .modifier(ResizeCursorOnHover())
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(gesture(.body, annotation))
                    Color.clear
                        .frame(width: handle)
                        .contentShape(Rectangle())
                        .gesture(gesture(.end, annotation))
                        .modifier(ResizeCursorOnHover())
                }
            }
            .help(tooltip(for: annotation))
    }

    private func tooltip(for annotation: Annotation) -> String {
        let name = annotation.kind == .text && !annotation.text.isEmpty ? "« \(annotation.text.prefix(30)) »" : annotation.kind.label
        return annotation.isTimed
            ? "\(name) : visible pendant ce passage. Tire un bord pour le changer, glisse la barre pour le déplacer."
            : "\(name) : visible pendant toute la vidéo. Tire un bord pour la limiter à un passage."
    }

    /// Sélectionne l'annotation et la montre : mode « Annoter », tête de lecture dans son passage.
    private func select(_ annotation: Annotation, range: ClosedRange<Double>) {
        if state.isPlaying { state.togglePlay() }
        // Une seule chose sélectionnée à la fois dans la ligne de temps.
        if state.selectedClipID != nil { state.selectedClipID = nil }
        if state.selectedSegmentID != nil { state.selectedSegmentID = nil }
        if doc.tool != .select { doc.tool = .select }
        doc.selectedID = annotation.id
        if doc.videoMode != .annotate { doc.videoMode = .annotate }
        if state.currentTime < range.lowerBound || state.currentTime >= range.upperBound {
            state.seek(toOutput: min(range.lowerBound + 0.02, range.upperBound))
        }
    }

    private func gesture(_ edge: Edge, _ annotation: Annotation) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(RecordingTimelineView.space))
            .onChanged { value in
                var session = drag
                if session == nil || session?.id != annotation.id || session?.edge != edge {
                    let range = outputRange(annotation)
                    let started = Drag(id: annotation.id, edge: edge, outputStart: range.lowerBound, outputEnd: range.upperBound,
                                       start: annotation.start, end: annotation.end)
                    session = started
                    drag = started
                    select(annotation, range: range)
                }
                // Un simple clic ne change rien.
                guard let session, abs(value.translation.width) > 2, scale.pointsPerSecond > 0 else { return }
                apply(session, delta: Double(value.translation.width) / scale.pointsPerSecond)
            }
            .onEnded { _ in drag = nil }
    }

    private func apply(_ session: Drag, delta: Double) {
        let total = timeline.outputDuration
        let minimum = Annotation.minimumDuration
        /// Temps de sortie → instant de la vidéo d'origine ; aux extrémités : pas de limite.
        func source(_ output: Double) -> Double? {
            output <= 0.001 || output >= total - 0.001 ? nil : timeline.sourceTime(output: output)
        }
        switch session.edge {
        case .start:
            let moved = min(max(session.outputStart + delta, 0), session.outputEnd - minimum)
            doc.setTiming(of: session.id, start: source(moved), end: session.end, continuous: true)
        case .end:
            let moved = max(min(session.outputEnd + delta, total), session.outputStart + minimum)
            doc.setTiming(of: session.id, start: session.start, end: source(moved), continuous: true)
        case .body:
            // Visible pendant toute la vidéo : il n'y a rien à déplacer.
            guard session.start != nil || session.end != nil else { return }
            let length = session.outputEnd - session.outputStart
            let moved = min(max(session.outputStart + delta, 0), max(0, total - length))
            doc.setTiming(of: session.id, start: source(moved), end: source(moved + length), continuous: true)
        }
    }
}
