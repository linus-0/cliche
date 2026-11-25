import AppKit
import ApplicationServices
import AVFoundation
import SwiftUI

// Autorisations demandées par macOS, écran d'accueil et relance de l'app.

// MARK: - Autorisations

enum Permission: String, CaseIterable, Identifiable {
    case screenRecording, accessibility, microphone, camera

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screenRecording: return "Enregistrement de l'écran"
        case .accessibility: return "Accessibilité"
        case .microphone: return "Micro"
        case .camera: return "Caméra"
        }
    }

    /// À quoi sert l'autorisation, en une phrase.
    var purpose: String {
        switch self {
        case .screenRecording:
            return "Indispensable : sans elle, les captures ne montrent que le fond d'écran."
        case .accessibility:
            return "Seulement pour « Capturer la page web » : sert à repérer la page dans la fenêtre du navigateur. Cliché ne lit pas le contenu du site."
        case .microphone:
            return "Seulement pour enregistrer ta voix pendant une vidéo de l'écran. Le micro n'est allumé que pendant l'enregistrement."
        case .camera:
            return "Seulement pour te filmer en pastille pendant une vidéo de l'écran. La caméra n'est allumée que si tu la choisis."
        }
    }

    var isRequired: Bool { self == .screenRecording }

    /// Vrai si l'autorisation ne prend effet qu'après avoir quitté et relancé l'app.
    var needsRelaunch: Bool { self == .screenRecording || self == .accessibility }

    var isGranted: Bool {
        switch self {
        case .screenRecording: return CGPreflightScreenCaptureAccess()
        case .accessibility: return AXIsProcessTrusted()
        case .microphone: return MediaPermission.isGranted(.audio)
        case .camera: return MediaPermission.isGranted(.video)
        }
    }

    /// Page des Réglages Système où l'accorder.
    var settingsURL: URL? {
        switch self {
        case .screenRecording:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        case .microphone: return MediaPermission.settingsURL(.audio)
        case .camera: return MediaPermission.settingsURL(.video)
        }
    }

    /// Fait apparaître la demande de macOS (la première fois), puis ouvre la bonne page des Réglages Système.
    func request() {
        switch self {
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .microphone, .camera:
            let type: AVMediaType = self == .microphone ? .audio : .video
            // Jamais demandée : la question de macOS suffit, inutile d'ouvrir les Réglages.
            if MediaPermission.isUndetermined(type) {
                AVCaptureDevice.requestAccess(for: type) { _ in }
                return
            }
        }
        if let settingsURL { NSWorkspace.shared.open(settingsURL) }
    }
}

/// État des autorisations, relu chaque seconde tant qu'une fenêtre l'affiche.
final class PermissionsModel: ObservableObject {
    @Published private(set) var granted: [Permission: Bool] = [:]
    /// Une autorisation a été demandée depuis cette fenêtre : il faudra sans doute relancer l'app.
    @Published var hasRequested = false
    private var timer: Timer?

    init() {
        refresh()
    }

    deinit {
        timer?.invalidate()
    }

    func isGranted(_ permission: Permission) -> Bool {
        granted[permission] ?? false
    }

    func start() {
        refresh()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func refresh() {
        var current: [Permission: Bool] = [:]
        for permission in Permission.allCases { current[permission] = permission.isGranted }
        if current != granted { granted = current }
    }
}

/// Liste des autorisations avec leur état et un bouton pour les accorder.
struct PermissionsList: View {
    @ObservedObject var model: PermissionsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Permission.allCases) { permission in
                let granted = model.isGranted(permission)
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: granted ? "checkmark.circle.fill" : (permission.isRequired ? "exclamationmark.circle.fill" : "circle.dashed"))
                        .font(.title3)
                        .foregroundStyle(granted ? Color.green : (permission.isRequired ? Color.orange : Color.secondary))
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(permission.title)
                            .font(.body.weight(.medium))
                        Text(permission.purpose)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if granted {
                        Text("Accordée")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Autoriser…") {
                            if permission.needsRelaunch { model.hasRequested = true }
                            permission.request()
                        }
                    }
                }
            }
            if model.hasRequested || !model.isGranted(.screenRecording) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.clockwise.circle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 24)
                    Text("Après avoir accordé l'enregistrement de l'écran, macOS demande de relancer Cliché pour que ce soit pris en compte.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Relancer Cliché") { AppRelauncher.relaunch() }
                }
            }
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }
}

// MARK: - Relance

enum AppRelauncher {
    /// Quitte Cliché et le rouvre aussitôt.
    static func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Le chemin de l'app est passé en argument, pas collé dans la commande : ni espaces ni guillemets à gérer.
        process.arguments = ["-c", "sleep 0.7; /usr/bin/open \"$1\"", "sh", Bundle.main.bundleURL.path]
        try? process.run()
        NSApp.terminate(nil)
    }
}

// MARK: - Écran d'accueil

/// Premier lancement (puis Réglages › Autorisations, ou menu Aide) : où se trouve l'app, ses raccourcis, ses autorisations.
struct WelcomeView: View {
    @ObservedObject var settings: AppSettings
    @StateObject private var permissions = PermissionsModel()
    let onOpenSettings: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Bienvenue dans Cliché")
                        .font(.title2.weight(.semibold))
                    Text("L'app vit dans la barre des menus : cherche l'icône viseur, en haut à droite de l'écran.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(ShortcutAction.allCases) { action in
                        HStack(spacing: 10) {
                            Image(systemName: action.symbol)
                                .frame(width: 22)
                                .foregroundStyle(.secondary)
                            Text(action.title)
                            Spacer()
                            Text(settings.shortcut(for: action)?.display ?? "aucun raccourci")
                                .font(.body.monospaced())
                                .foregroundStyle(settings.shortcut(for: action) == nil ? .tertiary : .primary)
                        }
                    }
                    Divider()
                    HStack {
                        Text("Ces raccourcis marchent depuis n'importe quelle app.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Les modifier…", action: onOpenSettings)
                            .buttonStyle(.link)
                    }
                }
                .padding(6)
            } label: {
                Text("Raccourcis")
            }

            GroupBox {
                PermissionsList(model: permissions)
                    .padding(6)
            } label: {
                Text("Autorisations")
            }

            HStack {
                Spacer()
                Button("C'est parti", action: onDone)
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
        }
        .padding(24)
        .frame(width: 560)
    }
}
