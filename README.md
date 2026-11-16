# Cliché

Une app macOS de captures d'écran « embellies », dans l'esprit de Xnapper.

- **Fonds** : dégradés, couleur unie, image perso ou transparent.
- **Cadre** : marge, coins arrondis, ombre, format (16:9, 1:1…).
- **Annotations** : rectangles, rectangles arrondis, ellipses, flèches, texte, focus, flou, pixellisation, étapes numérotées, crayon et surligneur.
- **Export** : copier dans le presse-papiers ou enregistrer en PNG / JPEG, en pleine résolution Retina.
- **Vidéo** : importe un enregistrement d'écran (MP4, MOV…) et applique-lui le même fond, le même cadre et les mêmes annotations. Tu peux aussi le découper (début / fin), couper le son et l'exporter en MP4.
- **Recadrage** : retire automatiquement les bandes noires ou les marges unies, ou règle chaque bord à la main. Marche pour les images comme pour les vidéos.

---

## Installation (2 minutes)

**Prérequis** : macOS 14 (Sonoma) ou plus récent, et les outils de développement Apple. Xcode complet n'est pas nécessaire.

```bash
xcode-select --install          # une seule fois, si ce n'est pas déjà fait
cd chemin/vers/Cliche
chmod +x build.sh
./build.sh
```

Le script compile l'app, l'installe dans **/Applications/Cliché.app** et la lance. Une icône viseur apparaît alors dans la barre des menus.

> `./build.sh --no-install` produit seulement `build/Cliché.app`, sans rien installer.

### Autorisation « Enregistrement de l'écran »

Au premier lancement, macOS demande l'autorisation d'enregistrer l'écran. Active **Cliché** dans *Réglages Système › Confidentialité et sécurité › Enregistrement de l'écran et de l'audio système*, puis **quitte et relance** Cliché.

Sans cette autorisation, les captures ne montrent que le fond d'écran.

---

## Raccourcis

### Captures, depuis n'importe quelle app

| Raccourci | Action |
|---|---|
| ⌃⇧1 | Capturer une zone (Espace pour basculer en mode fenêtre, Échap pour annuler) |
| ⌃⇧2 | Capturer une fenêtre (cliquer sur la fenêtre) |
| ⌃⇧3 | Capturer l'écran entier, celui où se trouve la souris |

Le menu de l'icône permet aussi d'**ouvrir une image** existante ou de partir de **l'image du presse-papiers**. Tu peux également glisser une image sur l'icône de l'app.

### Dans l'éditeur

| Touche | Outil |
|---|---|
| V | Sélection : déplacer, redimensionner par les poignées |
| R / U / E | Rectangle / Rectangle arrondi / Ellipse |
| A | Flèche |
| T | Texte : clic pour écrire, Entrée pour valider, double-clic pour modifier |
| F | Focus : assombrit tout sauf la zone tracée |
| B / X | Flou / Pixellisation, pour masquer des infos sensibles |
| N | Étape numérotée : 1, 2, 3… automatiquement |
| P / H | Crayon / Surligneur |

| Raccourci | Action |
|---|---|
| ⌘C | Copier l'image finale |
| ⌘S | Enregistrer sous… (PNG ou JPEG) |
| ⌘Z / ⇧⌘Z | Annuler / Rétablir |
| ⌫ | Supprimer l'annotation sélectionnée |
| Flèches | Déplacer la sélection de 1 pt (10 pt avec ⇧) |
| ⇧ + glisser | Carré ou cercle parfait, flèche à 45° |
| Échap | Désélectionner |

Le bouton **Remplir** donne un fond translucide aux formes et transforme le texte en bulle colorée. Les tailles **S, M, L et XL** règlent l'épaisseur des traits et la taille du texte.

Les réglages de fond, de cadre, de couleur et d'outil sont mémorisés d'une capture à l'autre.

---

## Vidéo

1. Menu de l'icône › **Ouvrir une image ou une vidéo…**, ou glisse la vidéo sur l'icône de l'app.
2. Règle le fond, le cadre et le recadrage comme pour une image. **Retirer les bordures** analyse 6 images réparties dans la vidéo et ne retire que ce qui est une bordure sur toutes, pour qu'une scène sombre ne soit pas rognée par erreur.
3. Avec la barre en bas, déplace-toi dans la vidéo :
   - ⇥| fixe le **début** à l'instant affiché, |⇤ fixe la **fin** ;
   - le haut-parleur garde ou coupe le **son**.
4. **Aperçu** lit la vidéo finale, avec cadre et annotations.
5. **Copier** exporte la vidéo et la met dans le presse-papiers comme fichier, à coller dans Slack, Mail ou le Finder. **Enregistrer…** propose deux formats : MP4 H.264, compatible partout, ou MP4 HEVC, plus léger.

### Fichiers MKV, WebM, AVI…

macOS ne lit pas ces formats. Cliché les convertit automatiquement en MP4 à l'ouverture grâce à **ffmpeg**, à installer une seule fois :

```bash
brew install ffmpeg        # Homebrew : https://brew.sh
```

Pour un MKV enregistré avec OBS, la conversion change seulement le conteneur et prend quelques secondes. Les autres codecs (VP9, AV1…) sont réencodés, ce qui est plus long.

Autre solution côté OBS : *Réglages › Sortie › Format d'enregistrement* en **MP4 fragmenté** ou **MOV fragmenté**. Cliché ouvre alors les enregistrements directement.

Bon à savoir :
- les annotations restent affichées pendant toute la vidéo ;
- le fond transparent devient noir, car une vidéo MP4 n'a pas de transparence ;
- la vidéo exportée est limitée à 4K (3840 × 2160).

---

## Personnaliser

- **Raccourcis globaux** : dans `Sources/Cliche/AppDelegate.swift`, fonction `registerHotKeys()`. Par exemple, `kVK_ANSI_2` avec `cmdKey | shiftKey` donne ⌘⇧2. Relance ensuite `./build.sh`.
- **Dégradés** : liste `GradientPreset.all` dans `Sources/Cliche/Model.swift`.
- **Couleurs d'annotation** : `RGBA.annotationPalette` dans le même fichier.

---

## Dépannage

**Les captures ne montrent que le fond d'écran, ou l'alerte d'autorisation revient après une recompilation.**
L'app est signée localement, donc macOS la considère comme nouvelle à chaque compilation. Retire Cliché de la liste « Enregistrement de l'écran » avec le bouton −, ou lance :

```bash
tccutil reset ScreenCapture fr.cliche.app
```

Relance ensuite Cliché et accepte de nouveau l'autorisation.

**« swift: command not found »**
Lance `xcode-select --install`.

**Un raccourci ⌃⇧1/2/3 ne fait rien.**
Une autre app utilise peut-être déjà ce raccourci. Change-le comme indiqué dans « Personnaliser ».

---

## Organisation du code

```
Sources/Cliche/
├── ClicheApp.swift               Point d'entrée
├── AppDelegate.swift             Icône de la barre des menus, raccourcis, capture, menus
├── HotKeys.swift                 Raccourcis clavier globaux (Carbon)
├── Capture.swift                 Appel à screencapture, chargement des images
├── EditorDocument.swift          État d'un éditeur : annotations, style, annuler, export
├── Renderer.swift                Dessin de la composition, identique à l'écran et à l'export
├── CanvasView.swift              Zone de dessin : souris, clavier, édition du texte
├── EditorView.swift              Interface SwiftUI : outils, couleurs, panneau de fond
├── EditorWindowController.swift  Fenêtre, copier, enregistrer sous
├── VideoSource.swift             Lecture d'une vidéo (pistes, durée, images)
├── VideoRenderer.swift           Rendu image par image, export MP4, aperçu
├── VideoConverter.swift          Conversion MKV/WebM/AVI → MP4 avec ffmpeg
├── BorderDetector.swift          Détection des bandes noires / bordures
├── Model.swift                   Outils, annotations, dégradés, formats
└── Geometry.swift                Utilitaires géométriques
```
