import AppKit
import Carbon
import ServiceManagement
import SwiftUI

// Fenêtre Réglages (⌘,) : général, raccourcis, export, enregistrement, autorisations (et dépannage).

enum SettingsTab: Hashable {
    case general, shortcuts, export, recording, permissions
}

/// Onglet affiché : choisi par le menu qui ouvre la fenêtre (« Raccourcis… »), puis par l'utilisateur.
final class SettingsNavigation: ObservableObject {
    @Published var tab = SettingsTab.general
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        TabView(selection: $navigation.tab) {
            GeneralSettingsTab(settings: settings)
                .tabItem { Label("Général", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            ShortcutSettingsTab(settings: settings)
                .tabItem { Label("Raccourcis", systemImage: "keyboard") }
                .tag(SettingsTab.shortcuts)
            ExportSettingsTab(settings: settings)
                .tabItem { Label("Export", systemImage: "square.and.arrow.up") }
                .tag(SettingsTab.export)
            RecordingSettingsTab(settings: settings)
                .tabItem { Label("Enregistrement", systemImage: "record.circle") }
                .tag(SettingsTab.recording)
            PermissionSettingsTab()
                .tabItem { Label("Autorisations", systemImage: "lock.shield") }
                .tag(SettingsTab.permissions)
        }
        .frame(width: 560, height: 480)
    }
}

// MARK: - Général

private struct GeneralSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @State private var launchesAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Ouvrir Cliché à la connexion", isOn: loginBinding)
                if let loginError {
                    Text(loginError)
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section("Captures") {
                Picker("Après une capture", selection: $settings.afterCapture) {
                    ForEach(AfterCapture.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                if settings.afterCapture == .copy {
                    Text("La capture reçoit le dernier cadre utilisé et part dans le presse-papiers. Une petite fenêtre permet de l'ouvrir quand même pour l'annoter.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Toggle("Fermer l'éditeur après une copie", isOn: $settings.closeAfterCopy)
                Picker("Historique", selection: $settings.historyLimit) {
                    ForEach(AppSettings.historyChoices, id: \.self) { count in
                        Text(count == 0 ? "Ne rien garder" : "Garder les \(count) dernières captures").tag(count)
                    }
                }
            }
            Section("Mises à jour") {
                if UpdateChecker.isConfigured {
                    Toggle("Vérifier au lancement", isOn: $settings.checksForUpdates)
                    Button("Vérifier maintenant") { UpdateChecker.check(userInitiated: true) }
                } else {
                    Text("Cette copie de Cliché n'a pas d'adresse de mise à jour : elle se met à jour en réinstallant une version plus récente.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LabeledContent("Version installée", value: UpdateChecker.versionDescription)
            }
        }
        .formStyle(.grouped)
        .onAppear { launchesAtLogin = SMAppService.mainApp.status == .enabled }
    }

    private var loginBinding: Binding<Bool> {
        Binding(
            get: { launchesAtLogin },
            set: { wanted in
                let service = SMAppService.mainApp
                do {
                    if wanted {
                        try service.register()
                    } else {
                        try service.unregister()
                    }
                    loginError = nil
                } catch {
                    loginError = "\(error.localizedDescription) Astuce : place Cliché dans le dossier Applications, puis réessaie."
                }
                launchesAtLogin = service.status == .enabled
            }
        )
    }
}

// MARK: - Export

private struct ExportSettingsTab: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Picker("Images copiées", selection: $settings.copyImageSize) {
                    ForEach(ImageExportSize.allCases) { size in
                        Text(size.title).tag(size)
                    }
                }
                Picker("Vidéos copiées", selection: $settings.copyVideoSize) {
                    ForEach(VideoExportSize.allCases) { size in
                        Text(size.title).tag(size)
                    }
                }
            } header: {
                Text("Copier (⌘C), glisser, partager")
            } footer: {
                Text("« Enregistrer… » propose son propre choix de taille à chaque fois.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Qualité des vidéos", selection: $settings.videoQuality) {
                    ForEach(VideoExportQuality.allCases) { quality in
                        Text(quality.title).tag(quality)
                    }
                }
            } header: {
                Text("Vidéo (MP4)")
            } footer: {
                Text("Plus la qualité est haute, plus le fichier est lourd. « Équilibrée » donne environ 40 Mo par minute en 1080p à 30 images par seconde ; « Légère » la moitié, « Maximale » le double. Les GIF ne sont pas concernés.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("JPEG") {
                LabeledContent("Qualité") {
                    HStack(spacing: 10) {
                        Slider(value: $settings.jpegQuality, in: 0.5...1)
                            .frame(width: 200)
                        Text("\(Int((settings.jpegQuality * 100).rounded())) %")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Raccourcis

private struct ShortcutSettingsTab: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                ForEach(ShortcutAction.allCases) { action in
                    LabeledContent {
                        ShortcutField(settings: settings, action: action)
                    } label: {
                        Label(action.title, systemImage: action.symbol)
                    }
                }
            } footer: {
                Text("Clique sur un raccourci, puis tape la nouvelle combinaison : elle doit contenir ⌘, ⌃ ou ⌥. Échap annule. Ces raccourcis marchent depuis n'importe quelle app.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Button("Rétablir les raccourcis d'origine") { settings.resetShortcuts() }
                // Outils, éditeur, montage : la fenêtre d'aide les liste tous.
                Button("Tous les raccourcis de l'app…") {
                    (NSApp.delegate as? AppDelegate)?.showShortcuts(nil)
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Un raccourci modifiable : on clique, on tape la combinaison.
struct ShortcutField: View {
    @ObservedObject var settings: AppSettings
    let action: ShortcutAction
    @StateObject private var recorder = ShortcutRecorder()

    var body: some View {
        let shortcut = settings.shortcut(for: action)
        HStack(spacing: 6) {
            Button {
                if recorder.isRecording {
                    recorder.stop()
                } else {
                    recorder.start { settings.setShortcut($0, for: action) }
                }
            } label: {
                Text(recorder.isRecording ? "Tape le raccourci…" : (shortcut?.display ?? "Aucun"))
                    .font(recorder.isRecording ? .body : .body.monospaced())
                    .foregroundStyle(recorder.isRecording ? Color.accentColor : (shortcut == nil ? Color.secondary : Color.primary))
                    .frame(minWidth: 124)
            }
            .help(recorder.isRecording ? "Tape la nouvelle combinaison, ou Échap pour annuler" : "Cliquer pour changer ce raccourci")
            Button {
                recorder.stop()
                settings.setShortcut(nil, for: action)
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .opacity(shortcut == nil ? 0 : 1)
            .disabled(shortcut == nil)
            .help("Retirer ce raccourci")
        }
        .onDisappear { recorder.stop() }
    }
}

/// Note la prochaine combinaison de touches tapée dans la fenêtre.
final class ShortcutRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    private var monitor: Any?

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if isRecording { HotKeyCenter.shared.resume() }
    }

    func start(_ completion: @escaping (Shortcut) -> Void) {
        guard !isRecording else { return }
        isRecording = true
        // Sinon la combinaison tapée, si elle sert déjà de raccourci, lancerait une capture au lieu d'être notée.
        HotKeyCenter.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecording else { return event }
            if Int(event.keyCode) == kVK_Escape {
                self.stop()
                return nil
            }
            guard let shortcut = Shortcut(event: event) else {
                NSSound.beep() // ni ⌘, ni ⌃, ni ⌥ : refusé
                return nil
            }
            self.stop()
            completion(shortcut)
            return nil
        }
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        HotKeyCenter.shared.resume()
    }
}

// MARK: - Enregistrement

private struct RecordingSettingsTab: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Picker("Compte à rebours", selection: $settings.countdown) {
                    ForEach(AppSettings.countdownChoices, id: \.self) { seconds in
                        Text(seconds == 0 ? "Aucun" : "\(seconds) secondes").tag(seconds)
                    }
                }
                Picker("Cadence", selection: $settings.framesPerSecond) {
                    ForEach(AppSettings.frameRateChoices, id: \.self) { rate in
                        Text(rate == 60 ? "60 images par seconde (plus fluide, fichiers plus lourds)" : "\(rate) images par seconde").tag(rate)
                    }
                }
                Text("Le micro, le son du Mac et la caméra se choisissent dans la barre qui s'affiche au lancement d'un enregistrement ; le choix est retenu pour la fois suivante.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Rangement") {
                LabeledContent("Dossier") {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(RecordingStore.baseFolder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.trailing)
                        HStack(spacing: 8) {
                            Button("Choisir…", action: chooseFolder)
                            if settings.recordingsFolderPath != nil {
                                Button("Rétablir") { settings.recordingsFolderPath = nil }
                            }
                            Button("Ouvrir") {
                                let folder = RecordingStore.baseFolder
                                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                                NSWorkspace.shared.open(folder)
                            }
                        }
                    }
                }
                Picker("Nettoyage automatique", selection: $settings.retentionDays) {
                    ForEach(AppSettings.retentionChoices, id: \.self) { days in
                        Text(days == 0 ? "Jamais" : "Après \(days) jours").tag(days)
                    }
                }
                Text(settings.retentionDays == 0
                     ? "Les enregistrements sont lourds (vidéo brute, suivi de la souris, montage) et restent là tant que tu ne les supprimes pas."
                     : "Au lancement, les enregistrements de plus de \(settings.retentionDays) jours sont mis à la corbeille. Les vidéos que tu as exportées ne sont pas concernées.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = RecordingStore.baseFolder.deletingLastPathComponent()
        panel.message = "Choisis le dossier où ranger les enregistrements d'écran"
        panel.prompt = "Choisir"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.recordingsFolderPath = url.path
    }
}

// MARK: - Autorisations

private struct PermissionSettingsTab: View {
    @StateObject private var permissions = PermissionsModel()

    var body: some View {
        Form {
            Section {
                PermissionsList(model: permissions)
                    .padding(.vertical, 4)
            } footer: {
                Text("Cliché n'envoie rien sur Internet : les captures et les enregistrements restent sur ce Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section {
                Button("Revoir la prise en main…") {
                    (NSApp.delegate as? AppDelegate)?.showWelcome(nil)
                }
                Button("Créer un rapport de diagnostic…") {
                    (NSApp.delegate as? AppDelegate)?.runDiagnostic(nil)
                }
            } header: {
                Text("Dépannage")
            } footer: {
                Text("Le diagnostic teste Cliché pendant une quarantaine de secondes et range un fichier texte sur le Bureau : c'est lui qu'il faut envoyer si quelque chose ne marche pas.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}
