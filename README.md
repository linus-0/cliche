# Cliché

Une app macOS de captures d'écran « embellies », dans l'esprit de Xnapper.

- **Vidéo de l'écran** : enregistre l'écran entier, une zone ou la page d'un site, puis monte la vidéo : zooms automatiques sur les clics, curseur redessiné à la taille voulue, coupes, accélérés, export MP4 ou GIF.
- **Page web seule** : capture le site affiché dans Chrome (ou Safari, Arc, Brave, Edge, Firefox), sans onglets, barre d'adresse ni favoris.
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

### Autorisation « Accessibilité » (seulement pour « Capturer la page web »)

La première fois que tu utilises ⌃⇧4, macOS demande l'autorisation **Accessibilité**. Active **Cliché** dans *Réglages Système › Confidentialité et sécurité › Accessibilité*, puis relance la capture. Les autres modes n'en ont pas besoin.

Cliché s'en sert uniquement pour mesurer où se trouve la page dans la fenêtre du navigateur. Il ne lit pas le contenu du site.

---

## Raccourcis

### Captures, depuis n'importe quelle app

| Raccourci | Action |
|---|---|
| ⌃⇧1 | Capturer une zone (Espace pour basculer en mode fenêtre, Échap pour annuler) |
| ⌃⇧2 | Capturer une fenêtre (cliquer sur la fenêtre) |
| ⌃⇧3 | Capturer l'écran entier, celui où se trouve la souris |
| ⌃⇧4 | Capturer la page web de la fenêtre de navigateur la plus en avant |
| ⌃⇧5 | Enregistrer une vidéo de l'écran ; ⌃⇧5 de nouveau pour arrêter |

**Capturer la page web** ne demande aucun clic : la fenêtre de navigateur la plus en avant est capturée seule, même si une autre fenêtre la recouvre en partie, puis rognée à la partie visible du site. La zone de la page est mesurée dans la fenêtre : elle reste juste avec ou sans barre de favoris, quel que soit le nombre d'onglets. Seule la partie visible à l'écran est prise, pas toute la page à faire défiler. Si des DevTools ancrés occupent plus de la moitié de la fenêtre, ils sont inclus dans la capture.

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

## Enregistrer une vidéo de l'écran

1. **⌃⇧5** (ou menu de l'icône › *Enregistrer une vidéo de l'écran…*) ouvre une petite barre : **Écran entier**, **Zone** (à tracer à la souris) ou **Page web** (la page du navigateur la plus en avant, sans onglets ni barre d'adresse).
2. Après un compte à rebours de 3 secondes, l'enregistrement démarre. L'icône de la barre des menus devient un bouton rouge : clique dessus, ou refais **⌃⇧5**, pour arrêter.
3. L'éditeur s'ouvre sur la vidéo montée. Ce que tu vois est ce qui sera exporté.

Pendant l'enregistrement, Cliché n'enregistre pas le curseur dans l'image : il note sa position et tes clics à part, puis le redessine au montage. C'est ce qui permet de changer sa taille et de lisser son mouvement après coup.

### Dans l'éditeur

| Touche | Action |
|---|---|
| Espace | Lecture / pause |
| C | Couper à la tête de lecture (le passage et le zoom en cours) |
| ← / → | Reculer / avancer d'une image (d'une seconde avec ⇧) |
| ⌫ | Supprimer le zoom ou le passage sélectionné |
| ⌘Z / ⇧⌘Z | Annuler / Rétablir |

- **Zooms** : un zoom est créé sur chaque clic (les clics rapprochés partagent le même zoom) et la vue suit la souris. Sur la ligne de temps, chaque zoom est un bloc à déplacer, étirer ou supprimer ; le bouton **Zoom** en ajoute un à la tête de lecture. Dans le panneau de droite : force, durée d'entrée et de sortie, temps passé zoomé après un clic, suivi de la souris, flou de mouvement.
- **Curseur** : taille, lissage du mouvement, effet au clic, masquage quand la souris ne bouge plus.
- **Coupes** : **Couper** (ou la touche **C**) scinde la vidéo à la tête de lecture, ainsi que le zoom qui s'y trouve. Sélectionne ensuite un passage pour le supprimer ou changer sa vitesse (de ×0,5 à ×4), ou une moitié de zoom pour la supprimer ou régler sa force. Glisse le bord d'un passage pour le rogner.
- **Fond, cadre, recadrage** : comme pour une image (marge, coins arrondis, ombre, format).
- **Export** : **Copier** met la vidéo dans le presse-papiers ; **Enregistrer…** propose MP4 (H.264 ou HEVC) ou GIF animé.

Bon à savoir :
- les vidéos sont enregistrées et exportées à 30 images par seconde, sans le son ;
- les outils de dessin (flèches, texte, flou…) ne sont pas disponibles sur un enregistrement ;
- en mode **Page web** ou **Zone**, le cadrage est fixé au départ : ne déplace pas la fenêtre pendant l'enregistrement ;
- un GIF est réduit à 1000 px de large et 15 images par seconde ; réserve-le aux séquences courtes, sinon le fichier devient énorme ;
- chaque enregistrement est gardé dans `~/Movies/Cliché` (vidéo brute, suivi de la souris, montage). Tu peux le rouvrir par le menu de l'icône › *Enregistrements récents*. Ces dossiers sont lourds : supprime ceux dont tu n'as plus besoin.

---

## Vidéo importée

1. Menu de l'icône › **Ouvrir une image ou une vidéo…**, ou glisse la vidéo sur l'icône de l'app.
2. Règle le fond, le cadre et le recadrage comme pour une image. **Retirer les bordures** analyse 6 images réparties dans la vidéo et ne retire que ce qui est une bordure sur toutes, pour qu'une scène sombre ne soit pas rognée par erreur.
3. Avec la barre en bas, déplace-toi dans la vidéo :
   - ⇥| fixe le **début** à l'instant affiché, |⇤ fixe la **fin** ;
   - le haut-parleur garde ou coupe le **son**.
4. **Aperçu** lit la vidéo finale, avec cadre et annotations.
5. Pendant un export, le bouton **Annuler** (ou Échap) l'interrompt. Fermer la fenêtre l'interrompt aussi.
6. **Copier** exporte la vidéo et la met dans le presse-papiers comme fichier, à coller dans Slack, Mail ou le Finder. **Enregistrer…** propose deux formats : MP4 H.264, compatible partout, ou MP4 HEVC, plus léger.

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

**Les captures ne montrent que le fond d'écran, ou l'alerte d'autorisation revient sans cesse.**
`build.sh` signe l'app de façon que macOS la reconnaisse d'une compilation à l'autre : l'autorisation est normalement conservée. Si elle reste bloquée, retire Cliché de la liste « Enregistrement de l'écran » avec le bouton −, ou lance :

```bash
tccutil reset ScreenCapture fr.cliche.app
```

Relance ensuite Cliché et accepte de nouveau l'autorisation.

**« Capturer la page web » affiche « Page introuvable » ou redemande l'accessibilité.**
Vérifie que Cliché est coché dans *Confidentialité et sécurité › Accessibilité*. Pour repartir de zéro :

```bash
tccutil reset Accessibility fr.cliche.app
```

Si la page reste introuvable, ce journal indique ce que Cliché a trouvé dans la fenêtre (tailles et positions seulement) :

```bash
/usr/bin/log show --last 5m --predicate 'subsystem == "fr.cliche.app"'
```

**Une capture s'ouvre vide, ou tu veux vérifier que tout fonctionne.**
Cliché peut se tester lui-même : il contrôle ses autorisations, la capture de chaque écran, l'affichage de l'éditeur, le mode page web et l'enregistrement vidéo (quelques secondes d'écran, montées puis exportées), puis écrit un rapport texte. Des fenêtres d'essai s'ouvrent une seconde chacune ; aucune image ni vidéo n'est conservée.

```bash
open -n "/Applications/Cliché.app" --args --diagnostic ~/Desktop/cliche-diagnostic.txt
```

**« swift: command not found »**
Lance `xcode-select --install`.

**Un raccourci ⌃⇧1/2/3/4/5 ne fait rien.**
Une autre app utilise peut-être déjà ce raccourci. Quand macOS le signale, le menu de Cliché affiche « Raccourci indisponible » en première ligne. Change-le comme indiqué dans « Personnaliser ».

---

## Tests

```bash
./test.sh
```

Les tests couvrent la logique et le dessin hors écran : détection des bordures, mise en page, recadrage et annulation, chargement des images, affichage de l'éditeur, repérage et rognage de la page web, fichiers temporaires, et le montage des enregistrements (coupes, vitesses, zooms automatiques, trajectoire de la vue et du curseur, rangement des fichiers).

---

## Organisation du code

```
Sources/Cliche/
├── ClicheApp.swift               Point d'entrée
├── AppDelegate.swift             Icône de la barre des menus, raccourcis, capture, menus
├── HotKeys.swift                 Raccourcis clavier globaux (Carbon)
├── Capture.swift                 Appel à screencapture, chargement des images
├── WebPageCapture.swift          Capture de la page web seule (accessibilité + rognage)
├── Diagnostic.swift              Auto-diagnostic (option --diagnostic)
├── EditorDocument.swift          État d'un éditeur : annotations, style, annuler, export
├── Renderer.swift                Dessin de la composition, identique à l'écran et à l'export
├── CanvasView.swift              Zone de dessin : souris, clavier, édition du texte
├── EditorView.swift              Interface SwiftUI : outils, couleurs, panneau de fond
├── EditorWindowController.swift  Fenêtre, copier, enregistrer sous
├── VideoSource.swift             Lecture d'une vidéo (pistes, durée, images)
├── VideoRenderer.swift           Rendu image par image, export MP4, aperçu
├── VideoConverter.swift          Conversion MKV/WebM/AVI → MP4 avec ffmpeg
├── BorderDetector.swift          Détection des bandes noires / bordures
├── RecordingModel.swift          Enregistrements : données, réglages, état du montage
├── ScreenRecorder.swift          Enregistrement de l'écran (ScreenCaptureKit)
├── CursorTracker.swift           Suivi de la souris pendant l'enregistrement
├── RecordingPicker.swift         Choix du mode et sélection d'une zone
├── RecordingOverlays.swift       Compte à rebours, cadre autour de la zone
├── ZoomEngine.swift              Zooms automatiques et trajectoire de la vue
├── CursorMotion.swift            Trajectoire lissée du curseur, effets de clic
├── RecordingRenderer.swift       Zoom, curseur et flou de mouvement image par image
├── RecordingPlayer.swift         Lecture du montage dans l'éditeur
├── RecordingTimelineView.swift   Ligne de temps : passages, zooms, tête de lecture
├── RecordingInspector.swift      Réglages des zooms et du curseur
├── RecordingStore.swift          Dossiers des enregistrements (~/Movies/Cliché)
├── GIFExporter.swift             Export en GIF animé
├── TemporaryFiles.swift          Nettoyage des fichiers de travail
├── Model.swift                   Outils, annotations, dégradés, formats
└── Geometry.swift                Utilitaires géométriques

Tests/ClicheTests/                Tests (lancés par ./test.sh)
```
