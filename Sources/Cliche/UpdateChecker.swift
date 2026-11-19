import AppKit

/// Vérification des mises à jour.
///
/// Cliché ne contacte Internet que pour cela, et seulement si une adresse de mise à jour a été
/// indiquée à la compilation (clé `ClicheUpdateFeedURL` de Info.plist, voir build.sh). À cette adresse
/// se trouve un petit fichier JSON : `{"version": "2.1.0", "url": "https://…/Cliche-2.1.0.dmg", "notes": "…"}`.
/// Rien n'est envoyé : l'app lit ce fichier, compare les numéros, et propose le téléchargement.
enum UpdateChecker {
    struct Release: Codable, Equatable {
        var version: String
        /// Page ou fichier à télécharger.
        var url: String
        var notes: String?
    }

    private enum Keys {
        static let lastCheck = "updates.lastCheck"
        static let ignoredVersion = "updates.ignoredVersion"
    }

    static var feedURL: URL? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "ClicheUpdateFeedURL") as? String,
              let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https" else { return nil }
        return url
    }

    static var isConfigured: Bool { feedURL != nil }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// « 2.0.0 (37) »
    static var versionDescription: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return build.map { "\(currentVersion) (\($0))" } ?? currentVersion
    }

    /// Vrai si `candidate` est plus récent que `current`. Les numéros se comparent morceau par morceau
    /// (« 2.10 » est plus récent que « 2.9 ») ; un « v » initial et ce qui suit un tiret sont ignorés.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ version: String) -> [Int] {
            var text = version.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
            let core = text.split(separator: "-").first.map(String.init) ?? text
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let a = parts(candidate)
        let b = parts(current)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Lit le fichier de mise à jour.
    static func fetch(from url: URL) async throws -> Release {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Release.self, from: data)
    }

    /// Au lancement : au plus une vérification par jour, et rien si l'utilisateur l'a désactivée.
    static func checkAtLaunchIfNeeded(settings: AppSettings = .shared) {
        guard isConfigured, settings.checksForUpdates else { return }
        let last = UserDefaults.standard.double(forKey: Keys.lastCheck)
        guard Date().timeIntervalSince1970 - last > 20 * 3600 else { return }
        check(userInitiated: false)
    }

    /// - Parameter userInitiated: vrai quand l'utilisateur a cliqué « Vérifier maintenant » : on lui répond
    ///   alors même s'il n'y a rien de neuf ou si la vérification échoue.
    static func check(userInitiated: Bool) {
        guard let feedURL else {
            if userInitiated {
                show("Mises à jour non configurées",
                     "Cette copie de Cliché n'a pas d'adresse de mise à jour. Demande la dernière version à la personne qui te l'a fournie.")
            }
            return
        }
        Task { @MainActor in
            do {
                let release = try await fetch(from: feedURL)
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Keys.lastCheck)
                guard isNewer(release.version, than: currentVersion) else {
                    if userInitiated { show("Cliché est à jour", "Tu as la version \(currentVersion), la plus récente.") }
                    return
                }
                if !userInitiated, UserDefaults.standard.string(forKey: Keys.ignoredVersion) == release.version { return }
                offer(release)
            } catch {
                if userInitiated {
                    show("La vérification a échoué", "Impossible de lire l'adresse de mise à jour : \(error.localizedDescription)")
                }
            }
        }
    }

    @MainActor
    private static func offer(_ release: Release) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Cliché \(release.version) est disponible"
        var text = "Tu as la version \(currentVersion)."
        if let notes = release.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            text += "\n\n" + notes
        }
        alert.informativeText = text
        alert.addButton(withTitle: "Télécharger")
        alert.addButton(withTitle: "Plus tard")
        alert.addButton(withTitle: "Ignorer cette version")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            // Seule une adresse https est ouverte : le fichier de mise à jour ne peut pas faire lancer autre chose.
            if let url = URL(string: release.url), url.scheme == "https" {
                NSWorkspace.shared.open(url)
            }
        case .alertThirdButtonReturn:
            UserDefaults.standard.set(release.version, forKey: Keys.ignoredVersion)
        default:
            break
        }
    }

    private static func show(_ title: String, _ detail: String) {
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = detail
            alert.runModal()
        }
    }
}
