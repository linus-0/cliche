import CoreGraphics
import Testing
@testable import Cliche

// Mise en page de la fenêtre d'édition : taille idéale, et place laissée à l'image à la taille minimale.

@Test func aLaTailleMinimaleLImageDUneVideoGardeDeLaPlace() {
    let minimum = EditorWindowController.minimumContentSize
    // Ligne de temps la plus haute : pistes des passages, des zooms et des annotations.
    let timeline = RecordingTimelineView.height(annotationLanes: RecordingTimelineView.annotationLanes(for: 12))
    let annotating = EditorLayout.pictureHeight(windowHeight: minimum.height, isVideo: true, annotating: true,
                                                timelineHeight: timeline)
    let previewing = EditorLayout.pictureHeight(windowHeight: minimum.height, isVideo: true, annotating: false,
                                                timelineHeight: timeline)
    #expect(annotating >= 300, "image en mode Annoter : \(annotating) pt")
    #expect(previewing - annotating == EditorLayout.annotationBar + EditorLayout.divider)
    #expect(EditorLayout.pictureWidth(windowWidth: minimum.width, showsToolStrip: true) >= 640)
    // La barre de commandes compacte de la ligne de temps (~ 600 pt) tient à côté de la barre d'outils.
    #expect(EditorLayout.pictureWidth(windowWidth: minimum.width, showsToolStrip: true) - 28 >= 600)
}

@Test func tailleIdealeDeLaFenetreDUneVideo() {
    let screen = CGSize(width: 1800, height: 1130)
    let timeline = RecordingTimelineView.height(annotationLanes: 3)
    // Vidéo de 800 × 500 points, cadre de 64 points autour : 928 × 628.
    let size = EditorLayout.idealContentSize(picture: CGSize(width: 928, height: 628), isVideo: true,
                                             timelineHeight: timeline, screen: screen)
    // En mode « Annoter » (barre d'outils et barre du style en plus), l'image tient encore en entier, avec de l'air.
    let width = EditorLayout.pictureWidth(windowWidth: size.width, showsToolStrip: true)
    let height = EditorLayout.pictureHeight(windowHeight: size.height, isVideo: true, annotating: true, timelineHeight: timeline)
    #expect(width >= 928 + 48 && height >= 628 + 48, "image : \(width) × \(height)")

    // Une vidéo de tout l'écran : la fenêtre s'arrête à 92 % de l'écran.
    let full = EditorLayout.idealContentSize(picture: CGSize(width: 1928, height: 1297), isVideo: true,
                                             timelineHeight: timeline, screen: screen)
    #expect(full == CGSize(width: 1800 * 0.92, height: 1130 * 0.92))

    // Une toute petite vidéo : jamais moins que la taille minimale.
    let tiny = EditorLayout.idealContentSize(picture: CGSize(width: 200, height: 100), isVideo: true,
                                             timelineHeight: timeline, screen: screen)
    #expect(tiny == EditorWindowController.minimumContentSize)
    // Une petite image : assez haute pour toute la colonne d'outils.
    let image = EditorLayout.idealContentSize(picture: CGSize(width: 200, height: 100), isVideo: false,
                                              timelineHeight: 0, screen: screen)
    #expect(image.height == 700 && image.width == EditorWindowController.minimumContentSize.width)
}
