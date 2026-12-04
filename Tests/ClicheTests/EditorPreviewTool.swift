import AppKit
import AVFoundation
import SwiftUI
import Testing
@testable import Cliche

// Outil, pas un vrai test : rend l'éditeur vidéo hors écran, en PNG, pour regarder la mise en page
// sans avoir à faire un enregistrement à la main. Désactivé par défaut ; pour le lancer :
//
//   CLICHE_APERCU_DOSSIER=/chemin/du/dossier ./test.sh --filter apercuDeLEditeurVideo
//
// Un enregistrement complet est fabriqué (écran, micro, son du Mac, caméra, souris avec clics, donc
// zooms automatiques, annotations minutées), puis ouvert dans un vrai EditorWindowController, comme le
// fait l'app. Chaque cas (taille de fenêtre, mode, onglet de l'inspecteur, nombre d'annotations, thème)
// donne un fichier PNG. La lecture (AVPlayerLayer) sort noire hors écran : seule la mise en page compte.

private let apercuDossier = ProcessInfo.processInfo.environment["CLICHE_APERCU_DOSSIER"]

/// Laisse SwiftUI et AppKit faire leurs mises à jour (elles passent par la boucle principale).
@MainActor
private func laisserTourner(_ seconds: Double = 0.25) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

/// Image de la fenêtre entière (contenu seulement, sans la barre de titre), posée sur le fond de la fenêtre :
/// hors écran, `cacheDisplay` ne dessine pas ce fond (le texte blanc du thème sombre serait invisible).
@MainActor
private func photographier(_ window: NSWindow, vers url: URL) {
    guard let view = window.contentView else { return }
    view.layoutSubtreeIfNeeded()
    laisserTourner()
    view.layoutSubtreeIfNeeded()
    view.display()
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    guard let content = rep.cgImage,
          let ctx = CGContext(data: nil, width: content.width, height: content.height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
    var background = NSColor.windowBackgroundColor.cgColor
    window.effectiveAppearance.performAsCurrentDrawingAppearance {
        background = NSColor.windowBackgroundColor.cgColor
    }
    ctx.setFillColor(background)
    ctx.fill(CGRect(x: 0, y: 0, width: content.width, height: content.height))
    ctx.draw(content, in: CGRect(x: 0, y: 0, width: content.width, height: content.height))
    guard let image = ctx.makeImage() else { return }
    try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
}

/// Enregistrement complet, écrit dans `folder` : écran 1600 × 1000 px (Retina), 6 s, micro, son du Mac,
/// caméra, souris avec trois clics.
@MainActor
private func enregistrementComplet(in folder: URL, defaults: UserDefaults) async throws -> EditorDocument {
    let screen = makeImage(width: 1600, height: 1000, fill: CGColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1),
                           patches: [(CGRect(x: 0, y: 0, width: 1600, height: 56), CGColor(srgbRed: 0.2, green: 0.22, blue: 0.27, alpha: 1)),
                                     (CGRect(x: 0, y: 56, width: 320, height: 944), CGColor(srgbRed: 0.84, green: 0.86, blue: 0.9, alpha: 1)),
                                     (CGRect(x: 420, y: 160, width: 900, height: 420), CGColor(srgbRed: 0.3, green: 0.5, blue: 0.85, alpha: 1)),
                                     (CGRect(x: 420, y: 640, width: 600, height: 60), CGColor(srgbRed: 0.85, green: 0.4, blue: 0.3, alpha: 1))])
    let green = makeImage(width: 320, height: 240, fill: CGColor(srgbRed: 0.1, green: 0.7, blue: 0.25, alpha: 1))
    let screenURL = folder.appendingPathComponent(RecordingFiles.video)
    let cameraURL = folder.appendingPathComponent(RecordingFiles.camera)
    let microphoneURL = folder.appendingPathComponent(RecordingFiles.microphone)
    let systemURL = folder.appendingPathComponent(RecordingFiles.systemAudio)
    try await makeMovie(at: screenURL, width: 1600, height: 1000, frames: 180, picture: screen)
    try await makeMovie(at: cameraURL, width: 320, height: 240, frames: 180, picture: green)
    _ = try await makeSoundtrack(at: microphoneURL, frequency: 440, duration: 6)
    _ = try await makeSoundtrack(at: systemURL, frequency: 660, duration: 6, channels: 2)
    let (video, first) = try await VideoSource.load(url: screenURL)
    let (camera, _) = try await VideoSource.load(url: cameraURL)
    let microphone = try #require(await Soundtrack.load(url: microphoneURL, kind: AudioTrackKind.microphone, offset: 0))
    let system = try #require(await Soundtrack.load(url: systemURL, kind: AudioTrackKind.system, offset: 0))
    let info = RecordingInfo(pixelWidth: 1600, pixelHeight: 1000, pointWidth: 800, pointHeight: 500,
                             duration: video.duration, fps: 30, kind: "display",
                             createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                             audio: [RecordingAudioFile(kind: AudioTrackKind.system, file: RecordingFiles.systemAudio, offset: 0),
                                     RecordingAudioFile(kind: AudioTrackKind.microphone, file: RecordingFiles.microphone, offset: 0)],
                             cameraOffset: 0)
    var track = CursorTrack()
    track.samples = stride(from: 0.0, through: 6, by: 0.1).map { t in
        CursorSample(t: t, x: 0.3 + 0.4 * t / 6, y: 0.3 + 0.2 * sin(t))
    }
    track.clicks = [CursorClick(t: 0.8, x: 0.4, y: 0.35), CursorClick(t: 2.6, x: 0.6, y: 0.4),
                    CursorClick(t: 4.4, x: 0.5, y: 0.65)]
    var edit = RecordingStore.Defaults(store: defaults).newEdit
    edit.segments = AutoZoom.segments(clicks: track.clicks, duration: video.duration, settings: edit.zoom)
    edit.camera.visible = true
    let doc = EditorDocument(video: video, firstFrame: first, info: info, track: track, folder: folder,
                             edit: edit, camera: camera, soundtracks: [system, microphone], defaults: defaults)
    return doc
}

/// Annotations minutées, en pixels de la vidéo.
private func annotations(_ count: Int) -> [Annotation] {
    let all = [
        Annotation(kind: .rectangle, rect: CGRect(x: 400, y: 140, width: 940, height: 460), color: RGBA.annotationPalette[0],
                   size: 1, filled: false, start: 0.5, end: 3),
        Annotation(kind: .arrow, points: [CGPoint(x: 1200, y: 800), CGPoint(x: 900, y: 600)], color: RGBA.annotationPalette[1],
                   size: 2, filled: false, start: 1.5, end: 5),
        Annotation(kind: .text, rect: CGRect(x: 440, y: 660, width: 300, height: 40), color: RGBA.annotationPalette[2],
                   size: 1, filled: true, text: "Clique ici", start: 2),
        Annotation(kind: .blur, rect: CGRect(x: 20, y: 80, width: 260, height: 200), color: RGBA.annotationPalette[0],
                   size: 1, filled: false, end: 4)
    ]
    return Array(all.prefix(count))
}

@MainActor
@Test(.enabled(if: apercuDossier != nil, "Outil : CLICHE_APERCU_DOSSIER=… pour rendre l'éditeur vidéo en PNG"))
func apercuDeLEditeurVideo() async throws {
    let output = URL(fileURLWithPath: try #require(apercuDossier), isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let folder = try temporaryFolder("cliche-apercu")
    defer { try? FileManager.default.removeItem(at: folder) }
    let suite = "cliche-apercu-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    // L'onglet ouvert de l'inspecteur est retenu dans les réglages de l'app : on le remet ensuite comme il était.
    let tabKey = "inspector.recordingTab"
    let storedTab = UserDefaults.standard.string(forKey: tabKey)
    defer { UserDefaults.standard.set(storedTab, forKey: tabKey) }

    let doc = try await enregistrementComplet(in: folder, defaults: defaults)
    let controller = EditorWindowController(document: doc)
    let window = try #require(controller.window)
    defer { controller.close() }
    let minimaleAvant = window.contentMinSize
    laisserTourner(0.5)
    // La taille minimale doit tenir après les premières mises à jour de SwiftUI (NSHostingView l'a déjà remise à zéro).
    let minimaleApres = window.contentMinSize
    let ideal = window.contentRect(forFrameRect: window.frame).size
    let state = try #require(doc.recording)
    var noms: [String] = []

    func rendre(_ nom: String, taille: NSSize, mode: EditorDocument.VideoMode = .preview,
                onglet: RecordingInspectorTab = .zooms, annotes: Int = 1, sombre: Bool = false,
                zoomChoisi: Bool = false, annotationChoisie: Bool = false) {
        window.appearance = NSAppearance(named: sombre ? .darkAqua : .aqua)
        doc.annotations = annotations(annotes)
        doc.selectedID = annotationChoisie ? doc.annotations.first?.id : nil
        doc.videoMode = mode
        state.selectedSegmentID = zoomChoisi ? state.edit.segments.first?.id : nil
        UserDefaults.standard.set(onglet.rawValue, forKey: tabKey)
        window.setContentSize(taille)
        laisserTourner()
        let fichier = "\(nom).png"
        photographier(window, vers: output.appendingPathComponent(fichier))
        noms.append(fichier)
    }

    // Taille minimale voulue par EditorWindowController (lue avant tout redimensionnement).
    let minimale = minimaleAvant
    let cadreMinimal = window.minSize
    let tailles: [(String, NSSize)] = [("min", minimale), ("ideale", ideal), ("1440x800", NSSize(width: 1440, height: 800))]
    for (nomTaille, taille) in tailles {
        for onglet in RecordingInspectorTab.allCases {
            rendre("\(nomTaille)-apercu-\(onglet.rawValue)", taille: taille, onglet: onglet)
        }
        rendre("\(nomTaille)-apercu-zoom-choisi", taille: taille, zoomChoisi: true)
        for annotes in [0, 1, 4] {
            rendre("\(nomTaille)-annoter-\(annotes)", taille: taille, mode: .annotate, annotes: annotes)
        }
        rendre("\(nomTaille)-annoter-choisie", taille: taille, mode: .annotate, annotes: 4, annotationChoisie: true)
    }
    rendre("min-sombre-apercu-media", taille: minimale, onglet: .media, sombre: true)
    rendre("min-sombre-annoter-4", taille: minimale, mode: .annotate, annotes: 4, sombre: true)
    rendre("ideale-sombre-apercu-zooms", taille: ideal, sombre: true)
    // Fenêtre plus petite que le minimum (impossible à la souris, mais un écran bas peut l'imposer).
    rendre("trop-petite-annoter-4", taille: NSSize(width: 900, height: 560), mode: .annotate, annotes: 4)

    let minimaleFin = window.contentMinSize
    let rapport = "contentMinSize à la fin : \(minimaleFin)\n" + "Taille idéale : \(Int(ideal.width)) × \(Int(ideal.height))\nMinimale : \(Int(minimale.width)) × \(Int(minimale.height))\n"
        + "contentMinSize juste après init : \(minimaleAvant)\n" + "contentMinSize après mise à jour : \(minimaleApres)\n" + "minSize de la fenêtre : \(cadreMinimal)\n" + noms.joined(separator: "\n") + "\n"
    try rapport.write(to: output.appendingPathComponent("rapport.txt"), atomically: true, encoding: .utf8)
}
