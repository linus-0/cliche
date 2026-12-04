import CoreGraphics
import Foundation
import Testing
@testable import Cliche

// Les photos et les vidéos ont chacune leur cadre par défaut et leurs préréglages de style.
// Chaque test a ses propres réglages (une suite UserDefaults à lui) et ses propres fichiers.

private func scratchDefaults() -> (UserDefaults, String) {
    let name = "cliche-tests-\(UUID().uuidString)"
    return (UserDefaults(suiteName: name)!, name)
}

/// Une petite vidéo, prête à ouvrir dans l'éditeur.
private func sampleVideo(in folder: URL) async throws -> (VideoSource, CGImage) {
    let url = folder.appendingPathComponent("video.mov")
    try await makeMovie(at: url, frames: 10)
    return try await VideoSource.load(url: url)
}

@MainActor
@Test func cadreDesImagesEtCadreDesVideosIndependants() async throws {
    let folder = try temporaryFolder("cliche-cadres")
    defer { try? FileManager.default.removeItem(at: folder) }
    let (defaults, name) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: name) }
    let (video, first) = try await sampleVideo(in: folder)

    // Une capture : son cadre est retenu sous les clés de toujours (la capture express les lit).
    let capture = EditorDocument(image: makeImage(width: 200, height: 100), pixelScale: 1, defaults: defaults)
    #expect(capture.styleKind == .image)
    capture.padding = 20
    capture.background = .gradient(3)
    #expect(defaults.double(forKey: "style.padding") == 20)

    // Une vidéo : elle a hérité une fois du cadre des images, puis vit sa vie.
    let movie = EditorDocument(video: video, firstFrame: first, defaults: defaults)
    #expect(movie.styleKind == .video)
    #expect(movie.padding == 20 && movie.background == .gradient(3))
    movie.padding = 90
    movie.aspect = .wide
    #expect(defaults.double(forKey: "video.style.padding") == 90)
    #expect(defaults.double(forKey: "style.padding") == 20)

    // La capture suivante ne voit pas les réglages de la vidéo…
    let nextCapture = EditorDocument(image: makeImage(width: 200, height: 100), pixelScale: 1, defaults: defaults)
    #expect(nextCapture.padding == 20 && nextCapture.aspect == .auto)
    nextCapture.padding = 5
    nextCapture.background = .solid(RGBA(hex: 0x112233))

    // … et la vidéo suivante ne voit pas ceux de la capture.
    let nextMovie = EditorDocument(video: video, firstFrame: first, defaults: defaults)
    #expect(nextMovie.padding == 90 && nextMovie.aspect == .wide && nextMovie.background == .gradient(3))
}

@MainActor
@Test func premiereVideoHeriteUneSeuleFoisDuCadreDesImages() async throws {
    let folder = try temporaryFolder("cliche-cadres")
    defer { try? FileManager.default.removeItem(at: folder) }
    let (video, first) = try await sampleVideo(in: folder)

    // Réglages d'avant la mise à jour : seules les clés des images existent.
    let (defaults, name) = scratchDefaults()
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set(40.0, forKey: "style.padding")
    defaults.set(4.0, forKey: "style.radius")
    defaults.set("square", forKey: "style.aspect")
    defaults.set("gradient:7", forKey: "style.background")

    let movie = EditorDocument(video: video, firstFrame: first, defaults: defaults)
    #expect(movie.padding == 40 && movie.cornerRadius == 4 && movie.aspect == .square && movie.background == .gradient(7))
    #expect(defaults.double(forKey: "video.style.padding") == 40)
    // Une valeur jamais réglée pour les images ne l'est pas non plus pour les vidéos.
    #expect(defaults.object(forKey: "video.style.shadow") == nil)

    // Plus tard, les images changent : les vidéos ne suivent plus.
    defaults.set(12.0, forKey: "style.padding")
    #expect(EditorDocument(video: video, firstFrame: first, defaults: defaults).padding == 40)

    // Quelqu'un qui n'avait rien réglé : la première vidéo prend les valeurs d'origine, et des réglages
    // d'image faits ensuite ne lui sont pas copiés.
    let (fresh, freshName) = scratchDefaults()
    defer { fresh.removePersistentDomain(forName: freshName) }
    #expect(EditorDocument(video: video, firstFrame: first, defaults: fresh).padding == 64)
    fresh.set(10.0, forKey: "style.padding")
    #expect(EditorDocument(video: video, firstFrame: first, defaults: fresh).padding == 64)
}

@Test func prereglagesRangesParType() throws {
    let folder = try temporaryFolder("cliche-styles")
    defer { try? FileManager.default.removeItem(at: folder) }
    let backgrounds = BackgroundLibrary(folder: folder.appendingPathComponent("Fonds"))
    let imagesFile = folder.appendingPathComponent("Préréglages.json")
    let images = StylePresetStore(file: imagesFile, backgrounds: backgrounds)
    let videos = StylePresetStore(file: folder.appendingPathComponent("Préréglages vidéo.json"),
                                  backgrounds: backgrounds, seededFrom: imagesFile)

    images.save(name: "Capture", style: FrameStyle(background: .gradient(1), padding: 30), palette: nil)
    videos.save(name: "Démo", style: FrameStyle(background: .gradient(2), padding: 80, aspect: .wide), palette: nil)
    #expect(images.presets.map(\.name) == ["Capture"])
    #expect(videos.presets.map(\.name) == ["Démo"])

    // Même nom des deux côtés : deux préréglages distincts.
    videos.save(name: "Capture", style: FrameStyle(background: .gradient(5), padding: 10), palette: nil)
    #expect(images.presets.first?.style.padding == 30)

    // Supprimer d'un côté ne touche pas l'autre.
    videos.remove(try #require(videos.presets.first { $0.name == "Capture" }).id)
    #expect(images.presets.map(\.name) == ["Capture"])

    // Relus au lancement suivant, chacun de son côté.
    let reopenedVideos = StylePresetStore(file: folder.appendingPathComponent("Préréglages vidéo.json"),
                                          backgrounds: backgrounds, seededFrom: imagesFile)
    #expect(reopenedVideos.presets.map(\.name) == ["Démo"])
    #expect(StylePresetStore(file: imagesFile, backgrounds: backgrounds).presets.map(\.name) == ["Capture"])
}

@Test func prereglagesExistantsCopiesUneFoisPourLesVideos() throws {
    let folder = try temporaryFolder("cliche-styles")
    defer { try? FileManager.default.removeItem(at: folder) }
    let backgrounds = BackgroundLibrary(folder: folder.appendingPathComponent("Fonds"))
    let imagesFile = folder.appendingPathComponent("Préréglages.json")
    let videosFile = folder.appendingPathComponent("Préréglages vidéo.json")

    // Préréglages faits avant la mise à jour : une seule liste, dans le fichier d'origine.
    let before = StylePresetStore(file: imagesFile, backgrounds: backgrounds)
    before.save(name: "Marque", style: FrameStyle(background: .gradient(4), padding: 48), palette: [RGBA(hex: 0x123456)])
    before.save(name: "Sobre", style: FrameStyle(background: .transparent, padding: 0), palette: nil)

    // Après la mise à jour : les images les gardent, les vidéos en reçoivent une copie.
    let images = StylePresetStore(file: imagesFile, backgrounds: backgrounds)
    let videos = StylePresetStore(file: videosFile, backgrounds: backgrounds, seededFrom: imagesFile)
    #expect(images.presets == before.presets)
    #expect(videos.presets.map(\.name) == ["Marque", "Sobre"])
    #expect(videos.presets.map(\.style) == before.presets.map(\.style))
    #expect(videos.presets.first?.palette == [RGBA(hex: 0x123456)])
    #expect(FileManager.default.fileExists(atPath: videosFile.path))

    // La copie n'a lieu qu'une fois : un préréglage d'image créé ensuite ne passe pas aux vidéos,
    // et un préréglage retiré des vidéos n'y revient pas.
    images.save(name: "Nouveau", style: FrameStyle(padding: 12), palette: nil)
    videos.remove(try #require(videos.presets.first { $0.name == "Sobre" }).id)
    let relaunched = StylePresetStore(file: videosFile, backgrounds: backgrounds, seededFrom: imagesFile)
    #expect(relaunched.presets.map(\.name) == ["Marque"])

    // Aucun préréglage avant la mise à jour : la liste des vidéos naît vide, et le reste.
    let emptyFolder = try temporaryFolder("cliche-styles")
    defer { try? FileManager.default.removeItem(at: emptyFolder) }
    let emptyImagesFile = emptyFolder.appendingPathComponent("Préréglages.json")
    let emptyVideosFile = emptyFolder.appendingPathComponent("Préréglages vidéo.json")
    #expect(StylePresetStore(file: emptyVideosFile, backgrounds: backgrounds, seededFrom: emptyImagesFile).presets.isEmpty)
    StylePresetStore(file: emptyImagesFile, backgrounds: backgrounds).save(name: "Plus tard", style: FrameStyle(), palette: nil)
    #expect(StylePresetStore(file: emptyVideosFile, backgrounds: backgrounds, seededFrom: emptyImagesFile).presets.isEmpty)
}

@Test func ancienFichierClichestyleImporteDansLaListeVoulue() throws {
    let folder = try temporaryFolder("cliche-styles")
    defer { try? FileManager.default.removeItem(at: folder) }
    let backgrounds = BackgroundLibrary(folder: folder.appendingPathComponent("Fonds"))
    let imagesFile = folder.appendingPathComponent("Préréglages.json")
    let images = StylePresetStore(file: imagesFile, backgrounds: backgrounds)
    let videos = StylePresetStore(file: folder.appendingPathComponent("Préréglages vidéo.json"),
                                  backgrounds: backgrounds, seededFrom: imagesFile)

    // Fichier exporté par une version d'avant la séparation (et d'avant les images de fond).
    let old = Data("""
    {"version":1,"preset":{"id":"6F1C2D3E-0000-4000-8000-000000000001","name":"Ancien",
     "style":{"background":"gradient:2","padding":32,"cornerRadius":8,"shadow":0.4,"aspect":"square"},
     "palette":[{"r":1,"g":0,"b":0,"a":1}]}}
    """.utf8)
    let imported = try videos.importData(old)
    #expect(imported.name == "Ancien")
    #expect(imported.style == FrameStyle(background: .gradient(2), padding: 32, cornerRadius: 8, shadow: 0.4, aspect: .square))
    #expect(videos.presets.map(\.name) == ["Ancien"])
    #expect(images.presets.isEmpty)

    // Le même fichier importé depuis l'éditeur d'images rejoint la liste des images.
    try images.importData(old)
    #expect(images.presets.map(\.name) == ["Ancien"])

    // Le format écrit n'a pas changé : une ancienne version lit toujours ce qu'on exporte.
    let exported = try #require(videos.exportData(for: imported))
    let decoded = try JSONDecoder().decode(StylePresetFile.self, from: exported)
    #expect(decoded.version == 1 && decoded.preset.style == imported.style)
}
