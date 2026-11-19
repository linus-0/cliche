import AppKit
import AVFoundation
import Combine
import SwiftUI

/// Lecture de l'enregistrement monté, directement dans l'éditeur : ce qu'on voit est ce qui sera exporté.
/// La composition est reconstruite dès qu'un réglage change (zooms, curseur, fond, cadre, coupes).
final class RecordingPlayerController {
    let doc: EditorDocument
    let state: RecordingEditorState
    let player = AVPlayer()

    private var cancellables = Set<AnyCancellable>()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var built = RenderComposition.Structure()
    /// Ce qui a servi à la dernière composition : si rien n'a changé, on ne la refait pas.
    private var builtState: DocumentSnapshot?
    private var builtMuted = false
    private var rebuildScheduled = false
    private var seeking = false
    private var pendingSeek: Double?

    init(doc: EditorDocument, state: RecordingEditorState) {
        self.doc = doc
        self.state = state
        player.actionAtItemEnd = .pause

        state.onSeek = { [weak self] time in self?.seek(to: time) }
        state.onTogglePlay = { [weak self] in self?.togglePlay() }

        // Les deux signaux partent AVANT le changement : on reconstruit au tour de boucle suivant.
        doc.objectWillChange.sink { [weak self] _ in self?.scheduleRebuild() }.store(in: &cancellables)
        state.$edit.dropFirst().sink { [weak self] _ in self?.scheduleRebuild() }.store(in: &cancellables)

        let interval = CMTime(value: 1, timescale: 30)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self, self.state.isPlaying, !self.seeking else { return }
            self.state.currentTime = min(max(0, time.seconds), self.state.outputDuration)
            // Ligne de temps agrandie : elle suit la tête de lecture.
            self.state.revealPlayhead()
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil,
                                                             queue: .main) { [weak self] note in
            guard let self, (note.object as? AVPlayerItem) === self.player.currentItem else { return }
            self.state.isPlaying = false
            self.state.currentTime = self.state.outputDuration
        }
        rebuild()
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    func stop() {
        player.pause()
        state.isPlaying = false
    }

    // MARK: - Lecture

    func togglePlay() {
        if state.isPlaying {
            player.pause()
            state.isPlaying = false
            return
        }
        // La lecture se regarde en mode « Aperçu ».
        if doc.videoMode != .preview { doc.videoMode = .preview }
        if state.currentTime >= state.outputDuration - 0.05 {
            state.currentTime = 0
            seek(to: 0)
        }
        player.play()
        state.isPlaying = true
    }

    /// Les demandes rapprochées (tête de lecture glissée) sont regroupées : une seule recherche à la fois.
    func seek(to time: Double) {
        pendingSeek = time
        if !seeking { performSeek() }
    }

    private func performSeek() {
        guard let time = pendingSeek else { return }
        pendingSeek = nil
        seeking = true
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                self?.seeking = false
                self?.performSeek()
            }
        }
    }

    // MARK: - Composition

    private func scheduleRebuild() {
        guard !rebuildScheduled else { return }
        rebuildScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.rebuildScheduled = false
            self?.rebuild()
        }
    }

    private func rebuild() {
        // Pendant un export, seule la progression change : inutile de reconstruire.
        // Pendant le réglage du recadrage non plus : il ne s'applique qu'à la validation.
        // Pendant qu'on annote, la lecture n'est pas affichée : elle sera refaite au retour à l'aperçu.
        guard doc.exportProgress == nil, !doc.isCropping, doc.videoMode == .preview else { return }
        // Le document signale beaucoup de changements qui ne touchent pas à l'image (message affiché, instant
        // courant, sélection…) : on ne refait la composition, coûteuse, que si le montage ou le cadre a changé.
        let renderState = doc.renderState
        guard renderState != builtState || doc.muted != builtMuted || player.currentItem == nil else { return }
        guard let rendered = try? VideoRenderer.makeComposition(doc, maxSize: VideoRenderer.previewMaxSize) else { return }
        builtState = renderState
        builtMuted = doc.muted

        if let item = player.currentItem, rendered.structure == built {
            // Seul le rendu change (ou le volume) : on garde la lecture où elle en est.
            item.videoComposition = rendered.videoComposition
            item.audioMix = rendered.audioMix
            if !state.isPlaying { seek(to: state.currentTime) }
        } else {
            let wasPlaying = state.isPlaying
            let item = AVPlayerItem(asset: rendered.composition)
            item.videoComposition = rendered.videoComposition
            item.audioMix = rendered.audioMix
            // Passage accéléré ou ralenti : les voix gardent leur hauteur.
            item.audioTimePitchAlgorithm = .spectral
            player.replaceCurrentItem(with: item)
            built = rendered.structure
            state.currentTime = min(state.currentTime, state.outputDuration)
            seek(to: state.currentTime)
            if wasPlaying { player.play() }
        }
    }
}

/// Zone d'affichage de la lecture.
final class RecordingPlayerView: NSView {
    private let playerLayer: AVPlayerLayer
    private let margin: CGFloat = 24

    init(player: AVPlayer) {
        playerLayer = AVPlayerLayer(player: player)
        super.init(frame: .zero)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.underPageBackgroundColor.cgColor
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds.insetBy(dx: margin, dy: margin)
        CATransaction.commit()
    }
}

struct RecordingPlayerRepresentable: NSViewRepresentable {
    let controller: RecordingPlayerController

    func makeNSView(context: Context) -> RecordingPlayerView {
        RecordingPlayerView(player: controller.player)
    }

    func updateNSView(_ nsView: RecordingPlayerView, context: Context) {}
}
