import AppKit
import AVFoundation

/// Ce que le reste de l'app fournit à l'enregistrement d'écran.
@MainActor
protocol RecordingHost: AnyObject {
    /// Faux si on ne peut pas lancer d'enregistrement maintenant (capture d'image en cours, autorisation
    /// « Enregistrement de l'écran » manquante : l'hôte se charge alors de l'expliquer).
    func recordingMayStart() -> Bool
    /// Vérifie l'autorisation « Accessibilité », nécessaire pour repérer une page web.
    func recordingMayUseAccessibility() -> Bool
    /// L'enregistrement est terminé et rangé dans ce dossier : à ouvrir dans l'éditeur.
    func recordingFinished(folder: URL)
    func recordingMessage(_ title: String, detail: String)
    /// État à montrer dans la barre des menus ; nil : plus d'enregistrement en cours.
    func recordingStatusChanged(_ status: RecordingStatus?)
}

struct RecordingStatus: Equatable {
    /// Temps écoulé, tel qu'il s'affiche (« 1:24 »).
    var clock: String
    var isPaused: Bool
}

/// Déroulé d'un enregistrement d'écran, du choix du mode jusqu'à l'ouverture dans l'éditeur :
/// barre de choix, micro et caméra, compte à rebours, pupitre (pause, arrêt, recommencer, supprimer).
@MainActor
final class RecordingController {
    private weak var host: RecordingHost?
    private let settings: AppSettings

    /// Ce qu'on a choisi d'enregistrer : de quoi refaire la même prise (« Recommencer »).
    private struct Plan {
        var target: RecordingTarget
        var screen: NSScreen
        var options: RecordingOptions
    }

    /// Un enregistrement en cours et ce qui l'accompagne à l'écran.
    @MainActor
    private final class Take {
        let plan: Plan
        let recorder: ScreenRecorder
        let media: MediaCapture?
        var overlay: RecordingFrameOverlay?
        var hud: RecordingHUD?
        var bubble: CameraBubble?
        var timer: Timer?
        var status: RecordingStatus?

        init(plan: Plan, recorder: ScreenRecorder, media: MediaCapture?) {
            self.plan = plan
            self.recorder = recorder
            self.media = media
        }
    }

    private var take: Take?
    /// Vrai entre le choix du mode et le vrai début de l'enregistrement (compte à rebours compris).
    private var isPreparing = false

    init(host: RecordingHost, settings: AppSettings = .shared) {
        self.host = host
        self.settings = settings
    }

    var isRecording: Bool { take != nil }

    // MARK: - Lancement

    /// ⌃⇧5 : ouvre le choix du mode, ou arrête l'enregistrement en cours.
    func toggle() {
        if take != nil {
            stop()
            return
        }
        if RecordingPicker.isPresented {
            RecordingPicker.dismiss()
            return
        }
        guard !isPreparing, host?.recordingMayStart() == true else { return }
        isPreparing = true
        RecordingPicker.present(settings: settings) { [weak self] choice in
            self?.handle(choice)
        }
    }

    private func handle(_ choice: RecordingChoice?) {
        switch choice {
        case .none:
            isPreparing = false
        case .display(let screen):
            prepare(target: .display(screen.displayID), on: screen)
        case .area(let screen, let rect):
            // Retenue pour la prochaine fois : on enregistre souvent la même zone.
            settings.lastRecordingArea = rect
            prepare(target: .area(displayID: screen.displayID, rect: rect), on: screen)
        case .window(let id, let frame):
            prepare(target: .window(windowID: id, frame: frame, crop: frame), on: Self.screen(containing: frame))
        case .webPage:
            locatePage()
        }
    }

    private static func screen(containing rect: CGRect) -> NSScreen {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.first { $0.globalFrame.contains(center) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private func locatePage() {
        guard host?.recordingMayUseAccessibility() == true else {
            isPreparing = false
            return
        }
        WebPageCapture.locate { [weak self] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch result {
                case .success(let page):
                    self.prepare(target: .window(windowID: page.windowID, frame: page.windowFrame, crop: page.viewport),
                                 on: Self.screen(containing: page.viewport))
                case .failure(let error):
                    self.isPreparing = false
                    self.host?.recordingMessage(error.title, detail: error.detail)
                }
            }
        }
    }

    /// Met en route le micro et la caméra demandés, puis lance le compte à rebours.
    private func prepare(target: RecordingTarget, on screen: NSScreen) {
        var options = settings.recordingOptions
        var media: MediaCapture?
        if options.wantsMedia {
            let microphone = options.microphone ? Self.device(.audio, id: options.microphoneID) : nil
            let camera = options.camera ? Self.device(.video, id: options.cameraID) : nil
            var missing: [String] = []
            if options.microphone, microphone == nil { missing.append("le micro") }
            if options.camera, camera == nil { missing.append("la caméra") }
            if microphone != nil || camera != nil {
                do {
                    media = try MediaCapture(microphone: microphone, camera: camera)
                } catch {
                    if microphone != nil { missing.append("le micro") }
                    if camera != nil { missing.append("la caméra") }
                }
            }
            options.microphone = media?.hasMicrophone ?? false
            options.camera = media?.hasCamera ?? false
            // On ne démarre pas en silence sans ce qui a été demandé : vingt minutes de tutoriel sans la voix,
            // ce serait une mauvaise surprise.
            if !missing.isEmpty, !confirmWithout(missing) {
                isPreparing = false
                return
            }
        }
        countdown(Plan(target: target, screen: screen, options: options), media: media, bubble: nil)
    }

    /// L'appareil choisi (ou celui du système), si macOS autorise Cliché à s'en servir.
    private static func device(_ type: AVMediaType, id: String?) -> AVCaptureDevice? {
        guard MediaPermission.isGranted(type) else { return nil }
        return type == .audio ? MediaDevices.microphone(id: id) : MediaDevices.camera(id: id)
    }

    private func confirmWithout(_ missing: [String]) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        let what = missing.joined(separator: " et ")
        alert.messageText = "Impossible d'utiliser \(what)"
        alert.informativeText = """
        L'appareil est introuvable, déjà pris par une autre app, ou macOS n'autorise pas Cliché à s'en servir \
        (Réglages Système › Confidentialité et sécurité). Tu peux enregistrer quand même, sans \(what).
        """
        alert.addButton(withTitle: "Enregistrer sans")
        alert.addButton(withTitle: "Annuler")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Compte à rebours, puis enregistrement. Le micro et la caméra démarrent pendant le compte à rebours :
    /// ils sont prêts au départ, et on se voit dans la pastille avant que ça tourne.
    private func countdown(_ plan: Plan, media: MediaCapture?, bubble existingBubble: CameraBubble?) {
        var shownBubble = existingBubble
        if shownBubble == nil, let media, media.hasCamera {
            let created = CameraBubble(session: media.session, on: plan.screen)
            created.show()
            shownBubble = created
        }
        let bubble = shownBubble
        let warmUp: Task<Void, Never>? = media.map { media in Task { await media.start() } }
        RecordingCountdown.run(on: plan.screen, seconds: settings.countdown) { [weak self] finished in
            guard let self, finished else {
                // Annulé avec Échap.
                bubble?.close()
                media?.stop()
                self?.isPreparing = false
                return
            }
            Task { @MainActor in
                await warmUp?.value
                await self.begin(plan, media: media, bubble: bubble)
            }
        }
    }

    private func begin(_ plan: Plan, media: MediaCapture?, bubble: CameraBubble?) async {
        func abandon(_ title: String, _ error: Error) {
            bubble?.close()
            media?.stop()
            isPreparing = false
            host?.recordingMessage(title, detail: error.localizedDescription)
        }
        let folder: URL
        do {
            folder = try RecordingStore.newFolder()
        } catch {
            abandon("Impossible de créer le dossier de l'enregistrement", error)
            return
        }
        let recorder = ScreenRecorder(target: plan.target, folder: folder, fps: settings.framesPerSecond,
                                      options: plan.options, media: media)
        recorder.onInterruption = { [weak self, weak recorder] error in
            MainActor.assumeIsolated {
                guard let self, let recorder, self.take?.recorder === recorder else { return }
                // Le flux s'est arrêté tout seul : on garde ce qui a été enregistré.
                self.stop()
                self.host?.recordingMessage("L'enregistrement s'est interrompu", detail: error.localizedDescription)
            }
        }
        do {
            try await recorder.start()
        } catch {
            try? FileManager.default.removeItem(at: folder)
            abandon("L'enregistrement n'a pas pu démarrer", error)
            return
        }

        let take = Take(plan: plan, recorder: recorder, media: media)
        take.bubble = bubble
        self.take = take
        isPreparing = false

        if case .display = plan.target {} else {
            let overlay = RecordingFrameOverlay(region: plan.target.regionRect)
            overlay.show()
            take.overlay = overlay
        }
        let hud = RecordingHUD(on: plan.screen,
                               pauseShortcut: settings.shortcut(for: .pauseRecording)?.display,
                               stopShortcut: settings.shortcut(for: .record)?.display,
                               onTogglePause: { [weak self] in self?.togglePause() },
                               onStop: { [weak self] in self?.stop() },
                               onRestart: { [weak self] in self?.restart() },
                               onDiscard: { [weak self] in self?.discard() })
        hud.model.recordsSystemAudio = plan.options.systemAudio
        hud.model.microphoneLevel = plan.options.microphone ? 0 : nil
        hud.show()
        take.hud = hud

        // Dix fois par seconde : le temps écoulé, le niveau du micro, et la fenêtre enregistrée si elle a bougé.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self, weak take] _ in
            MainActor.assumeIsolated {
                guard let self, let take, self.take === take else { return }
                self.tick(take)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        take.timer = timer
        tick(take)
    }

    // MARK: - Pendant l'enregistrement

    private func tick(_ take: Take) {
        let paused = take.recorder.isPaused
        let elapsed = take.recorder.elapsed
        if let hud = take.hud {
            if hud.model.isPaused != paused { hud.model.isPaused = paused }
            // Au dixième de seconde près, pour ne pas redessiner sans raison.
            if abs(hud.model.elapsed - elapsed) >= 0.1 || elapsed < hud.model.elapsed { hud.model.elapsed = elapsed }
            if hud.model.microphoneLevel != nil, let level = take.media?.microphoneLevel,
               abs((hud.model.microphoneLevel ?? 0) - level) > 0.02 {
                hud.model.microphoneLevel = level
            }
        }
        take.overlay?.setPaused(paused)
        let status = RecordingStatus(clock: formatClock(elapsed), isPaused: paused)
        if status != take.status {
            take.status = status
            host?.recordingStatusChanged(status)
        }
        follow(take)
    }

    /// Fenêtre (ou page web) enregistrée : si on la déplace, la zone où l'on mesure la souris et le cadre
    /// rouge la suivent. L'image, elle, suit toute seule : c'est la fenêtre qui est filmée, où qu'elle soit.
    private func follow(_ take: Take) {
        guard case .window(let id, let frame, let crop) = take.plan.target,
              let current = WindowFinder.frame(of: id) else { return }
        let region = crop.offsetBy(dx: current.minX - frame.minX, dy: current.minY - frame.minY)
        take.recorder.updateRegion(region)
        take.overlay?.move(to: region)
    }

    /// Met en pause, ou reprend (bouton du pupitre, ou raccourci clavier).
    func togglePause() {
        guard let take else { return }
        if take.recorder.isPaused {
            take.recorder.resume()
        } else {
            take.recorder.pause()
        }
        tick(take)
    }

    /// Retire tout ce qui accompagne l'enregistrement à l'écran. La caméra et le micro ne sont pas arrêtés ici.
    private func tearDown(_ take: Take, keepingBubble: Bool = false) {
        take.timer?.invalidate()
        take.timer = nil
        take.overlay?.close()
        take.overlay = nil
        take.hud?.close()
        take.hud = nil
        if !keepingBubble {
            take.bubble?.close()
            take.bubble = nil
        }
        host?.recordingStatusChanged(nil)
    }

    // MARK: - Fin

    /// Arrête l'enregistrement et l'ouvre dans l'éditeur.
    func stop() {
        guard let take else { return }
        self.take = nil
        tearDown(take)
        Task { @MainActor in
            do {
                let result = try await take.recorder.stop()
                take.media?.stop()
                self.host?.recordingFinished(folder: result.folder)
            } catch {
                take.media?.stop()
                RecordingStore.removeIfEmpty(take.recorder.folder)
                self.host?.recordingMessage("L'enregistrement n'a pas pu être terminé", detail: error.localizedDescription)
            }
        }
    }

    /// Pose une question pendant l'enregistrement, mis en pause le temps d'y répondre (ce qui s'affiche
    /// alors à l'écran ne doit pas se retrouver dans la vidéo).
    private func confirm(_ take: Take, title: String, detail: String, action: String) -> Bool {
        let wasPaused = take.recorder.isPaused
        if !wasPaused { take.recorder.pause() }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Continuer l'enregistrement")
        let confirmed = alert.runModal() == .alertFirstButtonReturn
        if !confirmed, !wasPaused, self.take === take { take.recorder.resume() }
        return confirmed
    }

    /// Supprime l'enregistrement en cours, après confirmation.
    private func discard() {
        guard let take,
              confirm(take, title: "Supprimer cet enregistrement ?",
                      detail: "Ce qui a été enregistré jusqu'ici (\(formatClock(take.recorder.elapsed))) sera définitivement perdu.",
                      action: "Supprimer"),
              self.take === take else { return }
        self.take = nil
        tearDown(take)
        Task { @MainActor in
            await take.recorder.cancel()
            take.media?.stop()
        }
    }

    /// Supprime la prise en cours et relance la même (même zone, mêmes réglages), après confirmation.
    private func restart() {
        guard let take,
              confirm(take, title: "Recommencer l'enregistrement ?",
                      detail: "La prise en cours (\(formatClock(take.recorder.elapsed))) sera supprimée, puis le compte à rebours repartira.",
                      action: "Recommencer"),
              self.take === take else { return }
        self.take = nil
        isPreparing = true
        // La pastille de la caméra reste en place : la caméra continue de tourner pour la prise suivante.
        tearDown(take, keepingBubble: true)
        Task { @MainActor in
            await take.recorder.cancel()
            self.countdown(take.plan, media: take.media, bubble: take.bubble)
        }
    }

    /// Avant de quitter l'app : termine le fichier, sinon la vidéo serait perdue.
    func finishBeforeQuitting() async {
        guard let take else { return }
        self.take = nil
        tearDown(take)
        _ = try? await take.recorder.stop()
        take.media?.stop()
    }
}
