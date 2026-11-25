import AppKit
import Carbon
import Combine

// Réglages de l'app et raccourcis clavier globaux, modifiables dans la fenêtre Réglages (⌘,).

// MARK: - Raccourcis

/// Les actions qu'on peut déclencher depuis n'importe quelle app.
enum ShortcutAction: String, CaseIterable, Identifiable, Codable {
    /// `copyArea` : capture express d'une zone, copiée sans ouvrir l'éditeur, quel que soit le réglage
    /// « Après une capture ». Ajoutée après les autres : ⌃⇧7 par défaut.
    case copyArea, captureArea, captureWindow, captureScreen, captureWebPage, record, pauseRecording

    var id: String { rawValue }

    /// Vrai pour un raccourci qui ne sert que pendant un enregistrement : le reste du temps, il n'est
    /// pas réservé, la combinaison reste aux autres apps.
    var onlyWhileRecording: Bool { self == .pauseRecording }

    /// Ce qui suit la capture quand l'action l'impose ; nil : le réglage « Après une capture ».
    var afterCapture: AfterCapture? {
        self == .copyArea ? .copy : nil
    }

    var title: String {
        switch self {
        case .copyArea: return "Copier une zone"
        case .captureArea: return "Capturer une zone"
        case .captureWindow: return "Capturer une fenêtre"
        case .captureScreen: return "Capturer l'écran entier"
        case .captureWebPage: return "Capturer la page web"
        case .record: return "Enregistrer une vidéo de l'écran"
        case .pauseRecording: return "Mettre en pause ou reprendre l'enregistrement"
        }
    }

    var symbol: String {
        switch self {
        case .copyArea: return "rectangle.dashed.and.paperclip"
        case .captureArea: return "rectangle.dashed"
        case .captureWindow: return "macwindow"
        case .captureScreen: return "display"
        case .captureWebPage: return "globe"
        case .record: return "record.circle"
        case .pauseRecording: return "pause.circle"
        }
    }

    /// ⌃⇧1 à ⌃⇧7 (⌃⇧7 pour « Copier une zone », venue après les autres).
    var defaultShortcut: Shortcut {
        let key: Int
        switch self {
        case .copyArea: key = kVK_ANSI_7
        case .captureArea: key = kVK_ANSI_1
        case .captureWindow: key = kVK_ANSI_2
        case .captureScreen: key = kVK_ANSI_3
        case .captureWebPage: key = kVK_ANSI_4
        case .record: key = kVK_ANSI_5
        case .pauseRecording: key = kVK_ANSI_6
        }
        return Shortcut(keyCode: UInt32(key), modifiers: UInt32(controlKey | shiftKey))
    }
}

/// Une combinaison de touches : touche physique et modificateurs au format Carbon
/// (`cmdKey`, `shiftKey`, `optionKey`, `controlKey`).
struct Shortcut: Codable, Equatable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Combinaison tapée au clavier ; nil si elle ne peut pas servir de raccourci global.
    /// Il faut au moins ⌘, ⌃ ou ⌥ (une lettre seule, même avec Maj, empêcherait d'écrire),
    /// sauf pour les touches de fonction F1 à F12.
    init?(event: NSEvent) {
        self.init(keyCode: UInt32(event.keyCode), flags: event.modifierFlags)
    }

    init?(keyCode: UInt32, flags: NSEvent.ModifierFlags) {
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        let strong = UInt32(cmdKey | optionKey | controlKey)
        guard carbon & strong != 0 || KeyNames.isFunctionKey(keyCode) else { return nil }
        self.init(keyCode: keyCode, modifiers: carbon)
    }

    var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        return flags
    }

    /// « ⌃⇧1 » : les modificateurs dans l'ordre habituel de macOS, puis la touche.
    var display: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + KeyNames.name(for: keyCode)
    }

    /// Caractère à donner à un élément de menu pour qu'il affiche ce raccourci ;
    /// nil si la touche n'a pas de caractère simple (flèches, touches de fonction…).
    var menuKey: String? {
        let name = KeyNames.name(for: keyCode)
        return name.count == 1 && name != " " ? name.lowercased() : nil
    }
}

/// Noms des touches, pour afficher un raccourci.
enum KeyNames {
    private static let special: [Int: String] = [
        kVK_Space: "Espace", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥",
        kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"
    ]

    /// La rangée des chiffres s'affiche toujours en chiffres, comme le fait macOS pour ses propres
    /// raccourcis : sur un clavier AZERTY, la touche « & » y porte bien le 1.
    private static let digits: [Int: String] = [
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
        kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9"
    ]

    static func isFunctionKey(_ keyCode: UInt32) -> Bool {
        special[Int(keyCode)]?.hasPrefix("F") ?? false
    }

    static func name(for keyCode: UInt32) -> String {
        if let name = special[Int(keyCode)] ?? digits[Int(keyCode)] { return name }
        if let character = character(for: keyCode), !character.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return character.uppercased()
        }
        return "touche \(keyCode)"
    }

    /// Caractère que produit la touche avec la disposition de clavier en cours
    /// (« A » pour la touche située à la place du Q sur un clavier AZERTY).
    private static func character(for keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layoutData.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: characters, count: length)
    }
}

// MARK: - Après une capture

enum AfterCapture: String, CaseIterable, Identifiable, Codable {
    /// Ouvrir l'éditeur pour annoter.
    case edit
    /// Capture express : appliquer le dernier style et copier aussitôt, sans ouvrir l'éditeur.
    case copy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .edit: return "Ouvrir l'éditeur"
        case .copy: return "Copier aussitôt (capture express)"
        }
    }
}

// MARK: - Tailles d'export

/// Taille d'une image exportée ou copiée.
enum ImageExportSize: String, CaseIterable, Identifiable, Codable {
    /// Tous les pixels de la capture (deux par point sur un écran Retina).
    case full
    /// Un pixel par point : deux fois plus petite, quatre fois plus légère, sur un écran Retina.
    case standard
    /// Au plus 1600 pixels de large : pour un centre d'aide, un e-mail, une page web.
    case web

    static let webWidth: CGFloat = 1600

    var id: String { rawValue }

    var title: String {
        switch self {
        case .full: return "Pleine définition (Retina)"
        case .standard: return "Taille écran (1×), plus légère"
        case .web: return "Web : 1600 px de large au plus"
        }
    }

    /// Réduction à appliquer à une image de `pixelSize` pixels, capturée à `pixelScale` pixels par point.
    /// Jamais d'agrandissement : le résultat est entre 0 et 1.
    func factor(pixelSize: CGSize, pixelScale: CGFloat) -> CGFloat {
        switch self {
        case .full: return 1
        case .standard: return 1 / max(pixelScale, 1)
        case .web: return min(1, Self.webWidth / max(pixelSize.width, 1))
        }
    }
}

/// Définition d'une vidéo exportée ou copiée.
enum VideoExportSize: String, CaseIterable, Identifiable, Codable {
    case maximum, p1080, p720

    var id: String { rawValue }

    var title: String {
        switch self {
        case .maximum: return "Maximale (jusqu'à 4K), la plus lourde"
        case .p1080: return "1080p, bien pour Slack ou un e-mail"
        case .p720: return "720p, la plus légère"
        }
    }

    /// (Grand côté, petit côté) maximum de la vidéo, en pixels.
    var maxSize: (CGFloat, CGFloat) {
        switch self {
        case .maximum: return (3840, 2160)
        case .p1080: return (1920, 1080)
        case .p720: return (1280, 720)
        }
    }
}

// MARK: - Réglages

/// Réglages de l'app, gardés d'un lancement à l'autre. Lus et modifiés sur le fil principal.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private enum Keys {
        static let shortcuts = "settings.shortcuts"
        static let closeAfterCopy = "export.closeAfterCopy"
        static let countdown = "recording.countdown"
        static let framesPerSecond = "recording.framesPerSecond"
        static let recordingsFolder = "recording.folder"
        static let retentionDays = "recording.retentionDays"
        static let checksForUpdates = "updates.checkAtLaunch"
        static let customColors = "annotation.customColors"
        static let copyImageSize = "export.copyImageSize"
        static let copyVideoSize = "export.copyVideoSize"
        static let videoQuality = "export.videoQuality"
        static let jpegQuality = "export.jpegQuality"
        static let afterCapture = "capture.after"
        static let historyLimit = "capture.historyLimit"
        static let recordSystemAudio = "recording.systemAudio"
        static let recordMicrophone = "recording.microphone"
        static let recordCamera = "recording.camera"
        static let microphoneID = "recording.microphoneID"
        static let cameraID = "recording.cameraID"
        static let lastRecordingArea = "recording.lastArea"
    }

    static let countdownChoices = [0, 3, 5, 10]
    static let frameRateChoices = [30, 60]
    /// Durées de conservation proposées, en jours (0 : garder).
    static let retentionChoices = [0, 7, 30, 90]
    static let maximumCustomColors = 4
    /// Nombre de captures gardées dans l'historique (0 : aucune).
    static let historyChoices = [0, 10, 30, 100]

    private let defaults: UserDefaults

    /// Raccourci de chaque action ; une action absente n'a pas de raccourci.
    @Published private(set) var shortcuts: [ShortcutAction: Shortcut]

    @Published var closeAfterCopy: Bool {
        didSet { defaults.set(closeAfterCopy, forKey: Keys.closeAfterCopy) }
    }
    /// Compte à rebours avant un enregistrement, en secondes (0 : départ immédiat).
    @Published var countdown: Int {
        didSet { defaults.set(countdown, forKey: Keys.countdown) }
    }
    /// Cadence des enregistrements : 30 ou 60 images par seconde.
    @Published var framesPerSecond: Int {
        didSet { defaults.set(framesPerSecond, forKey: Keys.framesPerSecond) }
    }
    /// Dossier des enregistrements choisi par l'utilisateur ; nil : `~/Movies/Cliché`.
    @Published var recordingsFolderPath: String? {
        didSet { defaults.set(recordingsFolderPath, forKey: Keys.recordingsFolder) }
    }
    /// Les enregistrements plus vieux que cela sont mis à la corbeille au lancement (0 : jamais).
    @Published var retentionDays: Int {
        didSet { defaults.set(retentionDays, forKey: Keys.retentionDays) }
    }
    @Published var checksForUpdates: Bool {
        didSet { defaults.set(checksForUpdates, forKey: Keys.checksForUpdates) }
    }
    /// Couleurs d'annotation perso déjà utilisées, la plus récente en premier.
    @Published private(set) var customColors: [RGBA]
    /// Taille des images copiées dans le presse-papiers (⌘C).
    @Published var copyImageSize: ImageExportSize {
        didSet { defaults.set(copyImageSize.rawValue, forKey: Keys.copyImageSize) }
    }
    /// Définition des vidéos copiées dans le presse-papiers (⌘C).
    @Published var copyVideoSize: VideoExportSize {
        didSet { defaults.set(copyVideoSize.rawValue, forKey: Keys.copyVideoSize) }
    }
    /// Qualité des vidéos exportées (MP4) : le débit visé, donc le poids du fichier.
    @Published var videoQuality: VideoExportQuality {
        didSet { defaults.set(videoQuality.rawValue, forKey: Keys.videoQuality) }
    }
    /// Qualité des JPEG, de 0,5 à 1.
    @Published var jpegQuality: Double {
        didSet { defaults.set(jpegQuality, forKey: Keys.jpegQuality) }
    }
    @Published var afterCapture: AfterCapture {
        didSet { defaults.set(afterCapture.rawValue, forKey: Keys.afterCapture) }
    }
    /// Nombre de captures gardées dans l'historique, avec leurs annotations (0 : aucune).
    @Published var historyLimit: Int {
        didSet { defaults.set(historyLimit, forKey: Keys.historyLimit) }
    }

    // Ce qu'on enregistre en plus de l'écran : choisi dans la barre de lancement, retenu pour la fois suivante.
    /// Le son du Mac.
    @Published var recordSystemAudio: Bool {
        didSet { defaults.set(recordSystemAudio, forKey: Keys.recordSystemAudio) }
    }
    @Published var recordMicrophone: Bool {
        didSet { defaults.set(recordMicrophone, forKey: Keys.recordMicrophone) }
    }
    @Published var recordCamera: Bool {
        didSet { defaults.set(recordCamera, forKey: Keys.recordCamera) }
    }
    /// Micro et caméra choisis (nil : ceux du système).
    @Published var microphoneID: String? {
        didSet { defaults.set(microphoneID, forKey: Keys.microphoneID) }
    }
    @Published var cameraID: String? {
        didSet { defaults.set(cameraID, forKey: Keys.cameraID) }
    }
    /// Dernière zone d'écran enregistrée (coordonnées globales), proposée la fois suivante.
    @Published var lastRecordingArea: CGRect? {
        didSet { defaults.set(lastRecordingArea.map { NSStringFromRect($0) }, forKey: Keys.lastRecordingArea) }
    }

    var recordingOptions: RecordingOptions {
        RecordingOptions(systemAudio: recordSystemAudio, microphone: recordMicrophone, microphoneID: microphoneID,
                         camera: recordCamera, cameraID: cameraID)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        shortcuts = Self.loadShortcuts(defaults)
        closeAfterCopy = defaults.bool(forKey: Keys.closeAfterCopy)
        let storedCountdown = defaults.object(forKey: Keys.countdown) as? Int ?? 3
        countdown = Self.countdownChoices.contains(storedCountdown) ? storedCountdown : 3
        let storedRate = defaults.object(forKey: Keys.framesPerSecond) as? Int ?? 30
        framesPerSecond = Self.frameRateChoices.contains(storedRate) ? storedRate : 30
        recordingsFolderPath = defaults.string(forKey: Keys.recordingsFolder)
        retentionDays = max(0, defaults.integer(forKey: Keys.retentionDays))
        checksForUpdates = defaults.object(forKey: Keys.checksForUpdates) as? Bool ?? true
        customColors = (defaults.stringArray(forKey: Keys.customColors) ?? []).compactMap { RGBA(hexString: $0) }
        copyImageSize = ImageExportSize(rawValue: defaults.string(forKey: Keys.copyImageSize) ?? "") ?? .full
        copyVideoSize = VideoExportSize(rawValue: defaults.string(forKey: Keys.copyVideoSize) ?? "") ?? .p1080
        videoQuality = VideoExportQuality(rawValue: defaults.string(forKey: Keys.videoQuality) ?? "") ?? .balanced
        let storedQuality = defaults.object(forKey: Keys.jpegQuality) as? Double ?? 0.9
        jpegQuality = min(max(storedQuality, 0.5), 1)
        afterCapture = AfterCapture(rawValue: defaults.string(forKey: Keys.afterCapture) ?? "") ?? .edit
        let storedLimit = defaults.object(forKey: Keys.historyLimit) as? Int ?? 30
        historyLimit = Self.historyChoices.contains(storedLimit) ? storedLimit : 30
        recordSystemAudio = defaults.bool(forKey: Keys.recordSystemAudio)
        recordMicrophone = defaults.bool(forKey: Keys.recordMicrophone)
        recordCamera = defaults.bool(forKey: Keys.recordCamera)
        microphoneID = defaults.string(forKey: Keys.microphoneID)
        cameraID = defaults.string(forKey: Keys.cameraID)
        let storedArea = defaults.string(forKey: Keys.lastRecordingArea).map { NSRectFromString($0) }
        lastRecordingArea = storedArea.flatMap { $0.width >= 1 && $0.height >= 1 ? $0 : nil }
    }

    // MARK: Raccourcis

    func shortcut(for action: ShortcutAction) -> Shortcut? {
        shortcuts[action]
    }

    /// Attribue un raccourci à une action (nil : aucun). Si une autre action l'utilisait, elle le perd :
    /// une combinaison ne peut déclencher qu'une seule chose.
    func setShortcut(_ shortcut: Shortcut?, for action: ShortcutAction) {
        var updated = shortcuts
        if let shortcut {
            for (other, existing) in updated where other != action && existing == shortcut {
                updated[other] = nil
            }
        }
        updated[action] = shortcut
        guard updated != shortcuts else { return }
        shortcuts = updated
        saveShortcuts()
    }

    func resetShortcuts() {
        var original: [ShortcutAction: Shortcut] = [:]
        for action in ShortcutAction.allCases { original[action] = action.defaultShortcut }
        guard original != shortcuts else { return }
        shortcuts = original
        defaults.removeObject(forKey: Keys.shortcuts)
    }

    private static func loadShortcuts(_ defaults: UserDefaults) -> [ShortcutAction: Shortcut] {
        let stored = defaults.data(forKey: Keys.shortcuts)
            .flatMap { try? JSONDecoder().decode([String: Shortcut?].self, from: $0) } ?? [:]
        return shortcuts(stored: stored)
    }

    /// Sur le disque : une entrée par action, `null` pour une action sans raccourci. Une action absente
    /// (ajoutée par une version plus récente de l'app, comme « Copier une zone ») prend son raccourci
    /// d'origine, sauf si l'utilisateur l'a déjà donné à une autre action : elle reste alors sans raccourci.
    static func shortcuts(stored: [String: Shortcut?]) -> [ShortcutAction: Shortcut] {
        var result: [ShortcutAction: Shortcut] = [:]
        var missing: [ShortcutAction] = []
        for action in ShortcutAction.allCases {
            if let entry = stored[action.rawValue] {
                result[action] = entry
            } else {
                missing.append(action)
            }
        }
        for action in missing where !result.values.contains(action.defaultShortcut) {
            result[action] = action.defaultShortcut
        }
        return result
    }

    private func saveShortcuts() {
        var stored: [String: Shortcut?] = [:]
        for action in ShortcutAction.allCases { stored[action.rawValue] = .some(shortcuts[action]) }
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: Keys.shortcuts)
        }
    }

    // MARK: Dossier des enregistrements

    var recordingsFolderURL: URL? {
        recordingsFolderPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    }

    // MARK: Couleurs perso

    /// Retient une couleur perso qui vient de servir (les couleurs de la palette de base n'ont pas à l'être).
    func rememberColor(_ color: RGBA) {
        let opaque = color.withAlpha(1)
        let hex = opaque.hexString
        guard !RGBA.annotationPalette.contains(where: { $0.hexString == hex }) else { return }
        var colors = customColors.filter { $0.hexString != hex }
        colors.insert(opaque, at: 0)
        setCustomColors(Array(colors.prefix(Self.maximumCustomColors)))
    }

    func forgetColor(_ color: RGBA) {
        setCustomColors(customColors.filter { $0.hexString != color.hexString })
    }

    func setCustomColors(_ colors: [RGBA]) {
        guard colors.map(\.hexString) != customColors.map(\.hexString) else { return }
        customColors = colors
        defaults.set(colors.map(\.hexString), forKey: Keys.customColors)
    }
}
