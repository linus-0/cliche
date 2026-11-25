import AppKit
import Carbon
import Testing
@testable import Cliche

// Réglages, raccourcis, préréglages de style, bibliothèque, mises à jour.

/// Réglages rangés dans un domaine jetable : les tests ne touchent pas aux vrais réglages de l'app.
private func temporarySettings() -> (AppSettings, UserDefaults, String) {
    let name = "cliche-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    return (AppSettings(defaults: defaults), defaults, name)
}

// MARK: - Raccourcis

@Test func raccourcisDOrigineEtAffichage() {
    let (settings, defaults, name) = temporarySettings()
    defer { defaults.removePersistentDomain(forName: name) }

    #expect(settings.shortcut(for: .captureArea)?.display == "⌃⇧1")
    #expect(settings.shortcut(for: .record)?.display == "⌃⇧5")
    #expect(settings.shortcut(for: .captureArea)?.menuKey == "1")
    #expect(settings.shortcut(for: .captureArea)?.modifierFlags == [.control, .shift])

    // Ordre des modificateurs de macOS : ⌃ ⌥ ⇧ ⌘.
    let all = UInt32(cmdKey | shiftKey | optionKey | controlKey)
    #expect(Shortcut(keyCode: UInt32(kVK_ANSI_7), modifiers: all).display == "⌃⌥⇧⌘7")
    // Une touche de fonction n'a pas de caractère simple pour les menus.
    let f5 = Shortcut(keyCode: UInt32(kVK_F5), modifiers: 0)
    #expect(f5.display == "F5")
    #expect(f5.menuKey == nil)
    #expect(Shortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)).display == "⌥Espace")
}

@Test func combinaisonsAccepteesCommeRaccourci() {
    // Une lettre seule, ou avec Maj : refusée (elle empêcherait d'écrire).
    #expect(Shortcut(keyCode: UInt32(kVK_ANSI_A), flags: []) == nil)
    #expect(Shortcut(keyCode: UInt32(kVK_ANSI_A), flags: [.shift]) == nil)
    // Avec ⌘, ⌃ ou ⌥ : acceptée.
    #expect(Shortcut(keyCode: UInt32(kVK_ANSI_A), flags: [.command, .shift])
        == Shortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(cmdKey | shiftKey)))
    #expect(Shortcut(keyCode: UInt32(kVK_ANSI_2), flags: [.option]) != nil)
    // Une touche de fonction passe même seule.
    #expect(Shortcut(keyCode: UInt32(kVK_F8), flags: []) != nil)
    // Les autres drapeaux (verrouillage majuscules, pavé numérique…) sont ignorés.
    #expect(Shortcut(keyCode: UInt32(kVK_ANSI_3), flags: [.control, .capsLock, .numericPad])?.modifiers == UInt32(controlKey))
}

@Test func raccourcisModifiesEtGardes() {
    let (settings, defaults, name) = temporarySettings()
    defer { defaults.removePersistentDomain(forName: name) }
    let custom = Shortcut(keyCode: UInt32(kVK_ANSI_9), modifiers: UInt32(cmdKey | optionKey))

    settings.setShortcut(custom, for: .captureScreen)
    settings.setShortcut(nil, for: .captureWebPage)
    #expect(settings.shortcut(for: .captureScreen) == custom)
    #expect(settings.shortcut(for: .captureWebPage) == nil)

    // Une combinaison ne déclenche qu'une action : la donner à une autre la retire à la première.
    settings.setShortcut(custom, for: .record)
    #expect(settings.shortcut(for: .record) == custom)
    #expect(settings.shortcut(for: .captureScreen) == nil)

    // Relus au lancement suivant, y compris « aucun raccourci ».
    let reloaded = AppSettings(defaults: defaults)
    #expect(reloaded.shortcut(for: .record) == custom)
    #expect(reloaded.shortcut(for: .captureScreen) == nil)
    #expect(reloaded.shortcut(for: .captureWebPage) == nil)
    #expect(reloaded.shortcut(for: .captureArea) == ShortcutAction.captureArea.defaultShortcut)

    reloaded.resetShortcuts()
    #expect(ShortcutAction.allCases.allSatisfy { reloaded.shortcut(for: $0) == $0.defaultShortcut })
    #expect(AppSettings(defaults: defaults).shortcut(for: .captureWebPage) == ShortcutAction.captureWebPage.defaultShortcut)
}

@Test func copierUneZoneRaccourciEtSuite() {
    let (settings, defaults, name) = temporarySettings()
    defer { defaults.removePersistentDomain(forName: name) }

    // La nouvelle action vient en tête, avec ⌃⇧7 ; les autres gardent ⌃⇧1 à ⌃⇧6.
    #expect(ShortcutAction.allCases.first == .copyArea)
    #expect(settings.shortcut(for: .copyArea)?.display == "⌃⇧7")
    #expect(settings.shortcut(for: .captureArea)?.display == "⌃⇧1")
    #expect(settings.shortcut(for: .pauseRecording)?.display == "⌃⇧6")
    #expect(!ShortcutAction.copyArea.onlyWhileRecording)
    // Elle copie toujours, quel que soit le réglage « Après une capture » ; les autres le suivent.
    #expect(ShortcutAction.copyArea.afterCapture == .copy)
    #expect(ShortcutAction.allCases.filter { $0.afterCapture != nil } == [.copyArea])
}

/// Raccourcis enregistrés par une version qui ne connaissait pas « Copier une zone ».
private func storeOldShortcuts(_ stored: [String: Shortcut?], in defaults: UserDefaults) {
    defaults.set(try! JSONEncoder().encode(stored), forKey: "settings.shortcuts")
}

@Test func raccourcisEnregistresAvantCopierUneZone() {
    let (_, defaults, name) = temporarySettings()
    defer { defaults.removePersistentDomain(forName: name) }
    let custom = Shortcut(keyCode: UInt32(kVK_ANSI_9), modifiers: UInt32(cmdKey | optionKey))
    var old: [String: Shortcut?] = [:]
    for action in ShortcutAction.allCases where action != .copyArea { old[action.rawValue] = .some(action.defaultShortcut) }
    old[ShortcutAction.captureScreen.rawValue] = .some(custom)
    old[ShortcutAction.captureWebPage.rawValue] = .some(nil)
    storeOldShortcuts(old, in: defaults)

    // Les réglages de l'utilisateur sont gardés, la nouvelle action reçoit son raccourci d'origine.
    let migrated = AppSettings(defaults: defaults)
    #expect(migrated.shortcut(for: .copyArea)?.display == "⌃⇧7")
    #expect(migrated.shortcut(for: .captureScreen) == custom)
    #expect(migrated.shortcut(for: .captureWebPage) == nil)
    #expect(migrated.shortcut(for: .captureArea)?.display == "⌃⇧1")

    // ⌃⇧7 déjà donné à une autre action : il lui reste, « Copier une zone » n'a pas de raccourci.
    let seven = ShortcutAction.copyArea.defaultShortcut
    old[ShortcutAction.captureScreen.rawValue] = .some(seven)
    let merged = AppSettings.shortcuts(stored: old)
    #expect(merged[.captureScreen] == seven)
    #expect(merged[.copyArea] == nil)

    // Rien d'enregistré : tous les raccourcis d'origine.
    #expect(AppSettings.shortcuts(stored: [:]) == Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.map { ($0, $0.defaultShortcut) }))
}

@Test func menusPhotoEtVideoSeRepondent() {
    // Mêmes mots des deux côtés : zone, fenêtre, écran entier, page web.
    let pairs: [(ShortcutAction, RecordingMode)] = [(.captureArea, .area), (.captureWindow, .window),
                                                     (.captureScreen, .display), (.captureWebPage, .webPage)]
    for (capture, mode) in pairs {
        #expect(capture.title.replacingOccurrences(of: "Capturer", with: "Enregistrer") == mode.menuTitle)
        #expect(capture.symbol == mode.symbol)
    }
    #expect(Set(RecordingMode.allCases.map(\.menuTitle)).count == RecordingMode.allCases.count)
}

// MARK: - Réglages

@Test func reglagesGardesEtBornes() {
    let (settings, defaults, name) = temporarySettings()
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(settings.countdown == 3)
    #expect(settings.framesPerSecond == 30)
    #expect(settings.retentionDays == 0)
    #expect(settings.checksForUpdates)
    #expect(!settings.closeAfterCopy)
    #expect(settings.recordingsFolderURL == nil)

    settings.countdown = 0
    settings.framesPerSecond = 60
    settings.retentionDays = 30
    settings.closeAfterCopy = true
    settings.recordingsFolderPath = "/tmp/Mes enregistrements"
    let reloaded = AppSettings(defaults: defaults)
    #expect(reloaded.countdown == 0)
    #expect(reloaded.framesPerSecond == 60)
    #expect(reloaded.retentionDays == 30)
    #expect(reloaded.closeAfterCopy)
    #expect(reloaded.recordingsFolderURL?.path == "/tmp/Mes enregistrements")

    // Une valeur absurde écrite à la main dans les réglages est ramenée à celle d'origine.
    defaults.set(7, forKey: "recording.countdown")
    defaults.set(24, forKey: "recording.framesPerSecond")
    let repaired = AppSettings(defaults: defaults)
    #expect(repaired.countdown == 3)
    #expect(repaired.framesPerSecond == 30)
}

@Test func couleursPersoRetenues() {
    let (settings, defaults, name) = temporarySettings()
    defer { defaults.removePersistentDomain(forName: name) }

    // Une couleur de la palette de base n'a pas à être retenue.
    settings.rememberColor(RGBA.annotationPalette[0])
    #expect(settings.customColors.isEmpty)

    for hex: UInt32 in [0x112233, 0x445566, 0x778899, 0xAABBCC, 0xDDEEFF] {
        settings.rememberColor(RGBA(hex: hex))
    }
    // Les plus récentes d'abord, pas plus que la place prévue dans la barre du haut.
    #expect(settings.customColors.count == AppSettings.maximumCustomColors)
    #expect(settings.customColors.first?.hexString == "#DDEEFF")
    #expect(!settings.customColors.contains { $0.hexString == "#112233" })
    // Resservie, une couleur repasse en tête sans doublon.
    settings.rememberColor(RGBA(hex: 0x778899))
    #expect(settings.customColors.first?.hexString == "#778899")
    #expect(settings.customColors.count == AppSettings.maximumCustomColors)

    settings.forgetColor(RGBA(hex: 0x778899))
    #expect(!settings.customColors.contains { $0.hexString == "#778899" })
    #expect(AppSettings(defaults: defaults).customColors.map(\.hexString) == settings.customColors.map(\.hexString))
}

// MARK: - Fonds et préréglages de style

private func pngData(width: Int = 60, height: Int = 40, fill: CGColor = red) throws -> Data {
    try #require(ImageExport.data(for: makeImage(width: width, height: height, fill: fill), type: .png, pixelScale: 1))
}

@Test func imagesDeFondGardees() throws {
    let folder = try temporaryFolder("cliche-fonds")
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = BackgroundLibrary(folder: folder)
    #expect(library.items.isEmpty)

    let data = try pngData()
    let id = try #require(library.add(data: data, fileExtension: "PNG"))
    #expect(id.hasSuffix(".png"))
    // La même image ajoutée deux fois n'est gardée qu'une fois.
    #expect(library.add(data: data, fileExtension: "png") == id)
    #expect(library.items.count == 1)
    #expect(library.add(data: Data("pas une image".utf8), fileExtension: "png") == nil)

    let image = try #require(library.image(id))
    #expect(image.width == 60 && image.height == 40)
    #expect(library.data(id) == data)

    // Retrouvée au lancement suivant.
    #expect(BackgroundLibrary(folder: folder).items.map(\.id) == [id])

    library.remove(id)
    #expect(library.items.isEmpty)
    #expect(library.image(id) == nil)
    #expect(BackgroundLibrary(folder: folder).items.isEmpty)
}

@Test func prereglagesDeStyleEnregistresEtEchanges() throws {
    let folder = try temporaryFolder("cliche-styles")
    defer { try? FileManager.default.removeItem(at: folder) }
    let backgrounds = BackgroundLibrary(folder: folder.appendingPathComponent("Fonds"))
    let store = StylePresetStore(file: folder.appendingPathComponent("Préréglages.json"), backgrounds: backgrounds)
    #expect(store.presets.isEmpty)

    let imageID = try #require(backgrounds.add(data: try pngData(), fileExtension: "png"))
    let brand = FrameStyle(background: .image, backgroundImageID: imageID, padding: 48, cornerRadius: 20, shadow: 0.3, aspect: .wide)
    let saved = store.save(name: "Marque", style: brand, palette: [RGBA(hex: 0x123456)])
    store.save(name: "Sobre", style: FrameStyle(background: .solid(RGBA(hex: 0xFFFFFF)), padding: 20), palette: nil)
    #expect(store.presets.map(\.name) == ["Marque", "Sobre"])

    // Même nom (à la casse près) : le préréglage est remplacé, pas doublé.
    store.save(name: "sobre", style: FrameStyle(background: .gradient(4), padding: 24), palette: [])
    #expect(store.presets.count == 2)
    #expect(store.presets[1].style.background == .gradient(4))
    #expect(store.presets[1].palette == nil)

    // Relus au lancement suivant.
    #expect(StylePresetStore(file: folder.appendingPathComponent("Préréglages.json"), backgrounds: backgrounds).presets == store.presets)

    // Envoyé à un collègue : son Mac n'a ni le préréglage ni l'image de fond.
    let file = try #require(store.exportData(for: saved))
    let otherFolder = try temporaryFolder("cliche-collegue")
    defer { try? FileManager.default.removeItem(at: otherFolder) }
    let otherBackgrounds = BackgroundLibrary(folder: otherFolder.appendingPathComponent("Fonds"))
    let otherStore = StylePresetStore(file: otherFolder.appendingPathComponent("Préréglages.json"), backgrounds: otherBackgrounds)
    let imported = try otherStore.importData(file)
    #expect(imported.name == "Marque")
    #expect(imported.style.padding == 48 && imported.style.cornerRadius == 20 && imported.style.aspect == .wide)
    #expect(imported.palette == [RGBA(hex: 0x123456)])
    // L'image de fond a voyagé avec le fichier.
    let importedImage = try #require(imported.style.backgroundImageID)
    #expect(otherBackgrounds.image(importedImage)?.width == 60)

    #expect(throws: StylePresetError.self) { try otherStore.importData(Data("{}".utf8)) }

    store.remove(saved.id)
    #expect(store.presets.map(\.name) == ["sobre"] || store.presets.map(\.name) == ["Sobre"])
}

@Test func prereglageAppliqueEtAnnule() {
    let doc = EditorDocument(image: makeImage(width: 400, height: 300), pixelScale: 2)
    doc.style = FrameStyle(background: .gradient(1), padding: 10, cornerRadius: 4, shadow: 0.1, aspect: .auto)
    let preset = StylePreset(name: "Large", style: FrameStyle(background: .solid(RGBA(hex: 0x202020)), padding: 80,
                                                              cornerRadius: 24, shadow: 0.8, aspect: .square))
    doc.applyPreset(preset)
    #expect(doc.style == preset.style)
    #expect(doc.layout().size.width == doc.layout().size.height)
    // Une seule annulation remet tout le cadre comme avant.
    doc.undo()
    #expect(doc.padding == 10 && doc.cornerRadius == 4 && doc.aspect == .auto && doc.background == .gradient(1))
}

@Test func ancienStyleSansImageDeFondRelu() throws {
    // Fichier écrit avant l'arrivée des images de fond gardées : il doit rester lisible.
    let old = Data(#"{"background":"gradient:2","padding":32,"cornerRadius":8,"shadow":0.4,"aspect":"square"}"#.utf8)
    let style = try JSONDecoder().decode(FrameStyle.self, from: old)
    #expect(style == FrameStyle(background: .gradient(2), backgroundImageID: nil, padding: 32, cornerRadius: 8, shadow: 0.4, aspect: .square))
}

// MARK: - Enregistrements : poids, nettoyage, noms

@Test func poidsEtNettoyageDesEnregistrements() throws {
    let base = try temporaryFolder("cliche-store")
    defer { try? FileManager.default.removeItem(at: base) }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func recording(daysAgo: Double, name: String) throws -> URL {
        let folder = base.appendingPathComponent("Enregistrement \(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let info = RecordingInfo(pixelWidth: 200, pixelHeight: 100, pointWidth: 100, pointHeight: 50, duration: 3, fps: 30,
                                 kind: "display", createdAt: now.addingTimeInterval(-daysAgo * 24 * 3600))
        try encoder.encode(info).write(to: folder.appendingPathComponent(RecordingFiles.info))
        try Data(count: 50_000).write(to: folder.appendingPathComponent(RecordingFiles.video))
        return folder
    }
    let old = try recording(daysAgo: 40, name: "ancien")
    let older = try recording(daysAgo: 400, name: "très ancien")
    let recent = try recording(daysAgo: 2, name: "récent")

    #expect(RecordingStore.size(of: recent) >= 50_000)
    #expect(RecordingStore.date(of: old) == now.addingTimeInterval(-40 * 24 * 3600))

    // « Jamais » ne touche à rien.
    #expect(RecordingStore.trashRecordings(olderThan: 0, in: base, now: now).isEmpty)
    // Après 30 jours, sauf ceux qu'on demande de garder (ouverts dans un éditeur).
    let trashed = RecordingStore.trashRecordings(olderThan: 30, in: base, now: now, keeping: [older.lastPathComponent])
    #expect(trashed.map(\.lastPathComponent) == [old.lastPathComponent])
    #expect(!FileManager.default.fileExists(atPath: old.path))
    #expect(FileManager.default.fileExists(atPath: older.path))
    #expect(FileManager.default.fileExists(atPath: recent.path))
}

@Test func nomDEnregistrementNettoye() {
    #expect(RecordingLibrary.cleanedName("  Démo du 12/03 : paiement  ") == "Démo du 12-03 - paiement")
    #expect(RecordingLibrary.cleanedName("..caché") == "caché")
    #expect(RecordingLibrary.cleanedName("   ") == "")
    #expect(RecordingLibrary.cleanedName(String(repeating: "a", count: 300)).count == 120)
}

// MARK: - Mises à jour

@Test func comparaisonDesVersions() {
    #expect(UpdateChecker.isNewer("2.1.0", than: "2.0.0"))
    #expect(UpdateChecker.isNewer("2.10", than: "2.9.3"))
    #expect(UpdateChecker.isNewer("v3", than: "2.9.9"))
    #expect(UpdateChecker.isNewer("2.0.1", than: "2.0"))
    #expect(!UpdateChecker.isNewer("2.0.0", than: "2.0.0"))
    #expect(!UpdateChecker.isNewer("2.0", than: "2.0.0"))
    #expect(!UpdateChecker.isNewer("1.9.9", than: "2.0.0"))
    #expect(!UpdateChecker.isNewer("2.0.0-beta", than: "2.0.0"))
    #expect(!UpdateChecker.isNewer("n'importe quoi", than: "1.0"))
}
