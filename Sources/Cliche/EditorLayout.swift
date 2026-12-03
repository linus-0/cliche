import CoreGraphics

/// Mesures de la fenêtre d'édition, de haut en bas et de gauche à droite, pour choisir sa taille idéale
/// et vérifier qu'à la taille minimale l'image garde de la place.
enum EditorLayout {
    /// Barre du haut (image ou vidéo).
    static let topBar: CGFloat = 48
    /// Barre du style des annotations, au-dessus de l'image d'une vidéo en mode « Annoter ».
    static let annotationBar: CGFloat = 40
    /// Trait de séparation entre deux zones.
    static let divider: CGFloat = 1
    /// Air autour de l'image (la lecture laisse 24 points de chaque côté).
    static let pictureMargin: CGFloat = 64

    /// Hauteur laissée à l'image (aperçu ou zone de dessin) dans une fenêtre de `windowHeight` points.
    static func pictureHeight(windowHeight: CGFloat, isVideo: Bool, annotating: Bool, timelineHeight: CGFloat) -> CGFloat {
        var used = topBar + divider
        if isVideo {
            used += divider + timelineHeight
            if annotating { used += annotationBar + divider }
        }
        return windowHeight - used
    }

    /// Largeur laissée à l'image dans une fenêtre de `windowWidth` points.
    static func pictureWidth(windowWidth: CGFloat, showsToolStrip: Bool) -> CGFloat {
        windowWidth - EditorView.inspectorWidth - divider - (showsToolStrip ? EditorView.toolStripWidth + divider : 0)
    }

    /// Taille idéale du contenu de la fenêtre : l'image en entier (`picture`, en points, cadre compris) avec un
    /// peu d'air, la barre d'outils, l'inspecteur et, pour une vidéo, la ligne de temps et la barre du mode
    /// « Annoter » (pour que passer d'un mode à l'autre ne rapetisse pas l'image). Jamais moins que la taille
    /// minimale, jamais plus de 92 % de l'écran.
    static func idealContentSize(picture: CGSize, isVideo: Bool, timelineHeight: CGFloat, screen: CGSize) -> CGSize {
        let minimum = EditorWindowController.minimumContentSize
        let width = picture.width + pictureMargin + EditorView.toolStripWidth + EditorView.inspectorWidth + 2 * divider
        var height = picture.height + pictureMargin + topBar + divider
        if isVideo { height += annotationBar + divider + divider + timelineHeight }
        // Pour une image, la fenêtre est assez haute pour montrer toute la colonne d'outils sans défiler.
        let preferredHeight = isVideo ? minimum.height : 700
        let fitted = min(max(height, preferredHeight), screen.height * 0.92)
        return CGSize(width: max(min(width, screen.width * 0.92), minimum.width),
                      height: max(fitted, minimum.height))
    }
}
