# Cliché

Une app macOS de captures d'écran « embellies », dans l'esprit de Xnapper, qui enregistre aussi l'écran en vidéo. Elle vit dans la barre des menus : cherche l'icône viseur, en haut à droite de l'écran.

- **Captures** : une zone, une fenêtre, l'écran entier, ou la page d'un site sans onglets ni barre d'adresse.
- **Éditeur d'images** : fond, cadre, recadrage, annotations, export PNG ou JPEG.
- **Vidéo de l'écran** : écran entier, fenêtre, zone ou page web, avec ta voix, le son du Mac et ta caméra si tu veux.
- **Éditeur vidéo** : coupes, accélérés, zooms automatiques sur les clics, curseur redessiné, annotations, export MP4 ou GIF.
- **Styles d'équipe** : un préréglage de cadre s'exporte dans un fichier, pour que tout le monde ait le même rendu.
- **Historique** : captures et enregistrements se rouvrent plus tard, tels que tu les as laissés.

Cliché n'envoie rien sur Internet. Son seul accès au réseau est la recherche de mise à jour, et seulement si ta copie a été fabriquée avec une adresse de mise à jour (voir « 5. Mises à jour »).

Ce README suit l'ordre d'utilisation : installer, capturer, annoter, enregistrer, monter. « Partager l'app avec l'équipe » s'adresse à la personne qui distribue l'app ; la fin, à ceux qui touchent au code.

---

## Installation

**Prérequis** : macOS 14 (Sonoma) ou plus récent.

### Avec le fichier .dmg

On t'a envoyé un fichier `Cliche-2.0.0.dmg` (le numéro suit la version) :

1. Double-clique le fichier.
2. Dans la fenêtre qui s'ouvre, glisse **Cliché** sur le raccourci **Applications**.
3. Ouvre Cliché depuis le dossier Applications.

Si macOS refuse de l'ouvrir, c'est attendu pour une version non signée : la marche à suivre est dans « 3. Chez un collègue, avec une version non signée ».

### En compilant

C'est la méthode à suivre si ton Mac est géré par l'entreprise et refuse d'ouvrir le .dmg : une app compilée sur le Mac lui-même n'est pas bloquée.

1. Ouvre le Terminal : ⌘ Espace, tape « Terminal », Entrée.
2. Colle cette ligne, puis Entrée :

   ```bash
   curl -fsSL https://raw.githubusercontent.com/linus-0/cliche/claude/stoic-dijkstra-z9poso/install.sh | bash
   ```

3. Si une fenêtre propose d'installer les « outils de développement » : clique **Installer** et laisse le Terminal ouvert. L'installation de Cliché reprend toute seule à la fin.

La première fois, compte 15 à 30 minutes, surtout du téléchargement. Ensuite, Cliché se lance et son icône apparaît dans la barre des menus. Pour mettre à jour : recolle la même ligne (2 à 3 minutes).

Le projet est téléchargé dans `~/cliche`. Pour qui connaît déjà le Terminal, `cd ~/cliche && git pull && ./build.sh` fait la même chose.

Le script compile l'app, l'installe dans **/Applications/Cliché.app** et la lance. Ses options sont dans « 2. Compiler soi-même ».

### Premier lancement et autorisations

Au premier lancement, la fenêtre **Prise en main** s'ouvre. Elle rappelle les raccourcis et montre l'état des autorisations, avec un bouton **Autoriser…** pour chacune. Aux lancements suivants, rien ne s'ouvre : tout part de l'icône viseur de la barre des menus.

| Autorisation | Quand | À quoi elle sert |
|---|---|---|
| Enregistrement de l'écran | Toujours : elle est indispensable | Sans elle, les captures ne montrent que le fond d'écran. |
| Accessibilité | Seulement pour la page web, en capture ou en vidéo | Repérer la page dans la fenêtre du navigateur. Cliché ne lit pas le contenu du site. |
| Micro | Seulement si tu actives « Micro » pour une vidéo | Enregistrer ta voix. |
| Caméra | Seulement si tu actives « Caméra » pour une vidéo | Te filmer en pastille. |

- **Enregistrement de l'écran** : active Cliché dans *Réglages Système › Confidentialité et sécurité › Enregistrement de l'écran et de l'audio système*. macOS demande ensuite de relancer l'app : le bouton **Relancer Cliché** le fait pour toi.
- **Accessibilité** : active Cliché dans *Réglages Système › Confidentialité et sécurité › Accessibilité*, puis relance la capture.
- **Micro** et **Caméra** : macOS pose la question la première fois que tu les actives dans la barre d'enregistrement.
- Cliché ne demande aucune autre autorisation pour le « Son du Mac ».

Tu retrouves cette fenêtre dans **Réglages › Autorisations › Revoir la prise en main…**. La même liste d'autorisations est dans cet onglet.

Pour que Cliché démarre avec le Mac : **Réglages › Général › Ouvrir Cliché à la connexion**.

---

## Captures d'écran

L'essentiel : **⌃⇧1**, trace la zone, annote si besoin, **⌘C**, colle où tu veux. Pas besoin d'annoter ? **⌃⇧7** (*Copier une zone*) : trace la zone, elle est déjà dans le presse-papiers.

### Raccourcis, depuis n'importe quelle app

| Raccourci | Action |
|---|---|
| ⌃⇧1 | Capturer une zone (Espace pour basculer en mode fenêtre, Échap pour annuler) |
| ⌃⇧2 | Capturer une fenêtre (clique sur la fenêtre) |
| ⌃⇧3 | Capturer l'écran entier, celui où se trouve la souris |
| ⌃⇧4 | Capturer la page web de la fenêtre de navigateur la plus en avant |
| ⌃⇧5 | Enregistrer une vidéo de l'écran (la barre demande le mode) ; ⌃⇧5 de nouveau pour arrêter |
| ⌃⇧6 | Mettre en pause ou reprendre l'enregistrement |
| ⌃⇧7 | Copier une zone : trace-la, l'image part dans le presse-papiers sans ouvrir l'éditeur |

Les captures et l'enregistrement sont aussi dans le menu de l'icône : **Copier une zone** en première ligne, les quatre captures (zone, fenêtre, écran entier, page web) dans le sous-menu **Capturer**. Cliché ne réserve ⌃⇧6 que pendant un enregistrement : le reste du temps, la combinaison reste aux autres apps.

Ces raccourcis se changent dans **Réglages › Raccourcis** : clique sur un raccourci, puis tape la nouvelle combinaison. Elle doit contenir ⌘, ⌃ ou ⌥ ; Échap annule. **Rétablir les raccourcis d'origine** remet ⌃⇧1 à ⌃⇧7. Si tu avais déjà donné ⌃⇧7 à une autre action avant l'arrivée de *Copier une zone*, elle le garde, et *Copier une zone* reste sans raccourci jusqu'à ce que tu lui en choisisses un.

Sur un clavier AZERTY, le « 1 » est la touche « & » de la rangée du haut, et ainsi de suite : ⌃⇧1 se tape Contrôle + Maj + cette touche.

**Capturer la page web** ne demande aucun clic : la fenêtre de navigateur la plus en avant est capturée seule, même si une autre fenêtre la recouvre en partie, puis rognée à la partie visible du site. La zone de la page est mesurée dans la fenêtre : elle reste juste avec ou sans barre de favoris, quel que soit le nombre d'onglets. Seule la partie visible à l'écran est prise, pas toute la page à faire défiler. Si des DevTools ancrés occupent plus de la moitié de la fenêtre, ils sont inclus dans la capture. Navigateurs reconnus : Chrome, Chromium, Brave, Edge, Arc, Vivaldi, Opera, Safari et Firefox.

### Autres points de départ

Dans le menu de l'icône › **Avancés** :

- **Retardateur** : *Écran entier dans 3, 5 ou 10 secondes*. Pour capturer un menu ouvert ou un survol : prépare l'écran pendant le compte à rebours, puis recadre dans l'éditeur. Échap annule.
- **Ouvrir une image ou une vidéo…** : pour embellir un fichier existant.
- **Image du presse-papiers** : part de l'image que tu viens de copier, ou d'un fichier image copié dans le Finder.

Tu peux aussi glisser une image ou une vidéo sur une fenêtre de l'éditeur, ou sur l'icône de l'app : elle s'ouvre dans un nouvel éditeur. Dans l'éditeur, ⌘O ouvre un fichier ; ⌘N ou ⌘V part de l'image du presse-papiers.

### Après la capture

Par défaut, l'éditeur s'ouvre. Dans **Réglages › Général › Après une capture**, tu peux choisir **Copier aussitôt (capture express)** : la capture reçoit le dernier cadre utilisé pour une capture (pas celui de tes vidéos) et part dans le presse-papiers, sans ouvrir l'éditeur. Une petite fenêtre, en bas à droite de l'écran, le confirme pendant 5 secondes. Son bouton **Modifier** ouvre quand même la capture dans l'éditeur.

**Copier une zone** (⌃⇧7, ou la première ligne du menu de l'icône) fait la même chose pour une zone, quel que soit ce réglage : même cadre, même petite fenêtre avec **Modifier**, et la capture va aussi dans l'historique. Si le réglage est déjà sur *Copier aussitôt*, ⌃⇧1 et ⌃⇧7 font la même chose.

### Historique

Chaque capture est gardée avec ses annotations, son recadrage et son cadre. Tu peux la rouvrir plus tard pour corriger un texte ou changer le fond. Les images ouvertes depuis un fichier ou le presse-papiers sont gardées de la même façon.

- Menu de l'icône › **Récents…** ouvre la fenêtre « Captures et enregistrements ». Elle a un onglet pour les captures, un autre pour les enregistrements, et s'ouvre sur le dernier utilisé.
- Un clic sur une capture la rouvre dans l'éditeur.
- **Réglages › Général › Historique** : ne rien garder, ou garder les 10, 30 ou 100 dernières captures (30 au départ).

---

## Éditeur d'images

### Outils

| Touche | Outil |
|---|---|
| V | Sélection : déplacer une annotation, la redimensionner par ses poignées, changer son style |
| R / U / E | Rectangle / Rectangle arrondi / Ellipse |
| A | Flèche |
| T | Texte : clic pour écrire, Entrée pour valider, ⌥↩ pour aller à la ligne, double-clic pour modifier |
| F | Focus : assombrit tout sauf la zone tracée |
| B / X | Flou / Pixellisation |
| M | Cache opaque : ce qui est dessous est vraiment masqué, ce qu'un flou ne garantit pas |
| N | Étape numérotée : 1, 2, 3… automatiquement |
| P / H | Crayon / Surligneur |
| K | Recadrer à la souris |

Dans la barre du haut :

- **Couleur** : huit pastilles, plus un sélecteur pour une autre couleur. Les couleurs perso que tu utilises rejoignent les pastilles (les quatre dernières ; clic droit pour en oublier une).
- **S, M, L, XL** : épaisseur du trait, taille du texte ou de la pastille d'étape, force du flou ou de la pixellisation.
- **Remplir** : fond translucide pour une forme, bulle colorée pour un texte.

**Recadrer à la souris** (K) : tire les poignées, déplace la zone, ou trace-en une nouvelle. Maj garde les proportions. **Recadrer** valide, **Annuler** abandonne, **Tout garder** revient à l'image entière. Dans le panneau de droite, **Retirer les bordures** enlève les bandes noires ou les marges unies, et quatre champs règlent chaque bord au pixel près.

### Raccourcis

| Raccourci | Action |
|---|---|
| ⌘C | Copier l'image finale |
| ⌘S | Enregistrer sous… |
| ⇧⌘C | Copier le texte de la capture |
| ⌘Z / ⇧⌘Z | Annuler / Rétablir (annotations, cadre, recadrage) |
| ⌘D | Dupliquer l'annotation |
| ⌥ + glisser | Copier une annotation en la déplaçant (outil Sélection) |
| ⌥⌘↑ / ⌥⌘↓ | Avancer / Reculer d'un plan ; avec ⇧ en plus : premier plan / arrière-plan |
| ⌫ | Supprimer l'annotation sélectionnée |
| ← ↑ → ↓ | Déplacer la sélection de 1 point (10 avec ⇧) |
| ⇧ + glisser | Carré, cercle, flèche à 45°, proportions gardées |
| ⌘+ / ⌘− | Agrandir / réduire l'image (aussi : pincer, ⌘ + défilement) |
| ⌘0 / ⌘1 | Image entière / taille réelle |
| Échap | Désélectionner |

Quand l'image est agrandie, une pastille en bas à droite indique le pourcentage. Un clic dessus revient à l'image entière.

Les principaux raccourcis sont rappelés dans l'app : **Réglages › Raccourcis › Tous les raccourcis de l'app…** (ou menu **Aide › Raccourcis clavier**).

### Fond, cadre et styles

Dans le panneau de droite :

- **Fond** : aucun (transparent), douze dégradés, trois couleurs unies, une couleur au choix, ou tes propres images (bouton **Image…**). Tes images restent proposées pour les captures suivantes ; clic droit pour en retirer une.
- **Cadre** : marge, coins arrondis (continus, comme les icônes d'Apple), ombre. Une capture de fenêtre est toujours au moins aussi arrondie que la fenêtre elle-même, pour que son fin liseré ne se voie pas dans les coins.
- **Format** : Automatique, 16:9, 4:3, 1:1, 3:2 ou 9:16.
- **Style** : le menu **Préréglages** retient sous un nom le fond, la marge, les coins, l'ombre, le format et tes couleurs perso.

Les photos et les vidéos ont chacune leurs réglages : le cadre que tu règles sur une capture sert à la capture suivante, celui que tu règles sur une vidéo (enregistrement d'écran ou vidéo importée, donc aussi tes GIF) sert à la vidéo suivante, sans que l'un change l'autre. Les préréglages aussi sont rangés à part : dans l'éditeur d'images, le menu **Préréglages** ne montre que ceux des captures ; dans l'éditeur vidéo, que ceux des vidéos. **Enregistrer le style actuel…** et **Importer un préréglage…** les rangent dans la liste de l'éditeur ouvert. Tes images de fond et tes couleurs perso, elles, servent partout.

À la mise à jour, rien ne se perd : tes préréglages existants restent ceux des captures, et ils sont copiés une fois dans la liste des vidéos ; ta première vidéo reprend aussi, une fois, le cadre de tes captures. Ensuite, chaque liste et chaque cadre vit sa vie.

Pour donner le même style à toute l'équipe :

1. Règle le cadre, puis **Préréglages › Enregistrer le style actuel…**.
2. **Préréglages › Exporter pour un collègue** : tu obtiens un fichier `.clichestyle`. L'image de fond est dedans s'il y en a une.
3. Ton collègue ouvre le même menu, **Importer un préréglage…**, et choisit ce fichier.

Le fond et le cadre sont mémorisés d'une capture à l'autre, et à part d'une vidéo à l'autre. L'outil, la couleur, la taille et le remplissage des annotations sont communs aux deux : ce sont tes habitudes de dessin.

### Exporter

- **Copier** (⌘C) : l'image finale va dans le presse-papiers. Sa taille se choisit dans **Réglages › Export › Images copiées** : pleine définition (Retina), taille écran (1×), ou web (1600 px de large au plus).
- **Enregistrer…** (⌘S) : PNG ou JPEG, avec le même choix de taille à chaque fois. La qualité des JPEG se règle dans **Réglages › Export**.
- **Glisser** : glisse cette pastille vers une autre app (Slack, Mail, le Finder…) pour y déposer l'image finale.
- **Partager** (le bouton à la flèche) : menu de partage de macOS (AirDrop, Mail, Messages…).
- **Copier le texte de la capture** (⇧⌘C) : Cliché lit le texte de l'image et le met dans le presse-papiers. La lecture se fait sur le Mac, en français et en anglais.

---

## Enregistrer une vidéo de l'écran

### Lancer un enregistrement

1. **⌃⇧5** (ou menu de l'icône › *Enregistrer › Choisir avec la barre…*) affiche une barre en bas de l'écran.
2. D'abord, sur la deuxième ligne de la barre, active ce que tu veux enregistrer en plus : **Micro**, **Son du Mac**, **Caméra**. S'il y a plusieurs micros ou caméras, la petite flèche permet de choisir l'appareil. Le choix est retenu pour la fois suivante.
3. Clique ensuite ce que tu veux filmer : **Écran entier**, **Fenêtre**, **Zone** ou **Page web**. Pour Fenêtre et Zone, tu choisis alors la fenêtre ou la zone.
4. Après le compte à rebours, l'enregistrement démarre. Échap annule avant le départ.
5. Pour arrêter : **⌃⇧5** de nouveau, le bouton **Arrêter**, ou un clic sur le temps écoulé dans la barre des menus. L'éditeur s'ouvre sur la vidéo.

**Sans la barre** : le menu de l'icône lance directement un mode. **Enregistrer une zone** (en première ligne côté vidéo) passe tout de suite au tracé de la zone ; le sous-menu **Enregistrer** propose aussi **Enregistrer l'écran entier**, **Enregistrer une fenêtre** et **Enregistrer la page web**. Le micro, le son du Mac et la caméra sont ceux choisis la dernière fois dans la barre (la pastille de la caméra s'affiche pendant le choix de la zone ou de la fenêtre) ; pour les changer, passe par *Choisir avec la barre…*. Autorisations, compte à rebours et pupitre sont les mêmes.

Le compte à rebours (aucun, 3, 5 ou 10 secondes) et la cadence (30 ou 60 images par seconde) se règlent dans **Réglages › Enregistrement**.

### Les quatre modes

- **Écran entier** : l'écran où se trouve la souris.
- **Zone** : trace-la à la souris, puis ajuste-la avec les poignées, en la déplaçant, ou aux flèches du clavier (1 point, 10 avec Maj). Le menu **Taille** propose des tailles (1920 × 1080, 1280 × 720, 1080 × 1080, 1080 × 1920), des formats (16:9, 4:3, 1:1, 9:16) et « Tout l'écran ». **Entrée** ou le bouton **Démarrer** lance l'enregistrement. La zone de la dernière fois est proposée de nouveau, prête à être déplacée ou redimensionnée : pratique pour refaire plusieurs prises du même endroit. Elle est retenue à chaque départ, telle qu'ajustée, et gardée d'un lancement de l'app à l'autre. Si l'écran a changé (débranché, autre définition), elle est ramenée dans un écran, réduite si besoin. Sans zone retenue, tu la traces. Il faut au moins 64 × 64 points.
- **Fenêtre** : clique sur la fenêtre. Elle seule est enregistrée, même si tu la déplaces.
- **Page web** : la page du navigateur le plus en avant, sans onglets ni barre d'adresse. Ce mode demande l'autorisation Accessibilité.

**À savoir pour Fenêtre et Page web** : seule la fenêtre choisie est filmée. Les menus qu'elle ouvre et ses fenêtres secondaires (dialogues, palettes…) ne sont pas dans l'image. Pour un tutoriel qui ouvre des menus, prends **Zone** ou **Écran entier**.

### Pendant l'enregistrement

- Un **pupitre** flotte en bas de l'écran : temps écoulé, niveau du micro, pause / reprise, **Arrêter**, recommencer, supprimer. Il se déplace par sa poignée.
- La **barre des menus** affiche le temps écoulé à côté d'un bouton rouge : un clic arrête l'enregistrement.
- Si la caméra est activée, une **pastille ronde** te montre ton image. Elle se déplace à la souris.
- Un **cadre rouge** entoure ce qui est filmé, sauf en écran entier. Il devient orange pendant une pause.

Le pupitre, la pastille et le cadre n'apparaissent pas dans la vidéo. L'image de la caméra est posée au montage, dans le coin que tu choisis.

**Pause** : bouton du pupitre, ou **⌃⇧6**. Pendant une pause, rien n'est enregistré : ni l'image, ni le son, ni la souris. La vidéo ne garde aucune trace de la pause.

**Recommencer** supprime la prise en cours et relance le compte à rebours, avec la même zone et les mêmes réglages. **Supprimer** abandonne l'enregistrement. Les deux demandent confirmation.

### Le curseur n'est pas filmé

Cliché n'enregistre pas le curseur dans l'image : il note à part sa position, ses clics et sa forme, puis le redessine au montage. C'est ce qui permet de changer sa taille, de lisser son mouvement et d'ajouter un effet au clic après coup. C'est aussi ce qui rend possibles les zooms automatiques sur les clics.

### Filets de sécurité

- La vidéo est écrite par fragments. Si l'app plante ou si le courant est coupé, l'enregistrement est récupéré au lancement suivant, aux dernières secondes près, et Cliché propose de l'ouvrir.
- Quitter Cliché pendant un enregistrement termine d'abord le fichier.
- Le Mac ne se met pas en veille tant qu'un enregistrement est en cours.
- Le son et la caméra sont écrits dans leurs propres fichiers : un micro débranché en route ne fait pas perdre la vidéo de l'écran.
- Si le micro ou la caméra demandés ne répondent pas au départ, Cliché te prévient au lieu de démarrer sans eux.
- **Réglages › Enregistrement › Nettoyage automatique** : jamais (au départ), ou après 7, 30 ou 90 jours. Au lancement, les enregistrements plus vieux partent à la corbeille. Les vidéos que tu as exportées ne sont pas concernées.

### Où sont les enregistrements

Chaque enregistrement a son dossier dans `~/Movies/Cliché`, nommé d'après la date (`Enregistrement 2026-11-19 à 14.03.27`). Le dossier se change dans **Réglages › Enregistrement › Dossier**. Cliché ne déplace pas les anciens enregistrements : il ne liste que ceux du dossier choisi.

| Fichier | Contenu |
|---|---|
| `video.mov` | La vidéo brute de l'écran, sans le curseur |
| `cursor.json` | Le suivi de la souris : positions, clics, formes du curseur |
| `info.json` | Les informations de l'enregistrement : taille, durée, cadence, date |
| `micro.mov` | La bande son du micro, s'il était activé |
| `son-du-mac.mov` | La bande son du Mac, si elle était activée |
| `camera.mov` | La vidéo de la caméra, si elle était activée |
| `edit.json` | Le montage : passages, vitesses, zooms, curseur, volumes, pastille de la caméra |
| `cadre.json` | Les annotations, le recadrage et le cadre |
| `vignette.jpg` | La vignette affichée dans la fenêtre des enregistrements |
| `en-cours.json`, `souris-en-cours.jsonl` | Fichiers de travail, présents seulement pendant l'enregistrement. Ils servent à le récupérer s'il est interrompu |

Pour rouvrir un enregistrement : menu de l'icône › **Récents…**, onglet des enregistrements. Cette fenêtre montre aussi la place prise sur le disque et permet de renommer un enregistrement, de l'afficher dans le Finder ou de le mettre à la corbeille. Ces dossiers sont lourds : supprime ceux dont tu n'as plus besoin.

---

## Éditeur vidéo

Le même éditeur sert pour un enregistrement fait par Cliché et pour une vidéo que tu ouvres (MP4, MOV…). En haut à gauche, deux modes : **Aperçu** et **Annoter**.

### Mode « Aperçu » : monter

L'aperçu lit la vidéo montée. Ce que tu vois est ce qui sera exporté.

| Touche | Action |
|---|---|
| Espace | Lecture / pause |
| C | Couper le passage et le zoom à la tête de lecture |
| ← / → | Reculer / avancer d'une image (d'une seconde avec ⇧) |
| ⌫ | Supprimer le zoom ou le passage sélectionné |
| ⌘Z / ⇧⌘Z | Annuler / Rétablir |
| Pincer, ou ⌘ + défilement | Agrandir la ligne de temps |

- **Ligne de temps** : les vignettes de la vidéo, les passages, les zooms, et une barre par annotation. Les petits points marquent les clics. La réglette, un pincement ou ⌘ + défilement l'agrandissent pour travailler finement ; elle défile ensuite d'un côté à l'autre.
- **Coupes** : **Couper** (ou **C**) scinde la vidéo à la tête de lecture, ainsi que le zoom qui s'y trouve. Sélectionne un passage pour le supprimer ou changer sa **Vitesse** (de ×0,5 à ×4). Glisse le bord d'un passage pour le rogner.
- **Zooms** : pour un enregistrement de Cliché, un zoom est créé sur chaque clic (les clics rapprochés partagent le même zoom). Sur la ligne de temps, chaque zoom est un bloc à déplacer, étirer ou supprimer. **Zoom** en ajoute un à la tête de lecture. Un clic dans une zone vide de la piste des zooms en ajoute un à cet endroit : au survol, un bloc en pointillé montre où il se placera. **Zooms auto** recrée les zooms automatiques sans toucher aux tiens.
- **Réglages des zooms** (onglet **Zooms**) : force, durée d'entrée et de sortie, maintien après un clic, suivi de la souris, flou de mouvement. Pour le zoom sélectionné : sa force, sa **Cible** (glisse le cadre sur la mini-carte : le zoom reste alors sur cet endroit) et **Suivre la souris**.
- **Curseur** : l'afficher ou non, taille, lissage, effet au clic, masquage quand la souris ne bouge plus.
- **Cadre** : fond, marge, coins, ombre, recadrage, format et préréglages, comme pour une image, mais avec leurs propres réglages : ceux des vidéos ne changent pas ceux des captures, et inversement.
- **Son** : un volume par bande son (micro, son du Mac, ou le son de la vidéo importée), de 0 à 150 %. À 0 %, la bande son n'est pas dans la vidéo exportée.
- **Caméra** : afficher la pastille ou non, son coin, sa forme (ronde ou carrée arrondie), sa taille, l'effet miroir.

Les onglets **Curseur**, **Son** et **Caméra** n'apparaissent que s'il y a de quoi les remplir. Avec du son et une caméra, les deux partagent l'onglet **Médias**.

### Mode « Annoter » : dessiner sur la vidéo

- Les outils sont ceux des images. Tu dessines sur l'image où se trouve la tête de lecture, montrée sans zoom ni curseur.
- Une annotation reste visible pendant toute la vidéo, sauf si tu la limites à un passage. Sélectionne-la, puis ouvre le menu à l'horloge : **Apparaît ici**, **Disparaît ici**, **Pendant toute la vidéo**. Tu peux aussi tirer les bords de sa barre dans la ligne de temps ; glisser la barre déplace le passage.
- Dans la vidéo, les annotations et les flous suivent l'image pendant les zooms : un flou reste sur ce qu'il cache.
- Dans ce mode, les touches sont celles des outils (V, R, A…). Espace, C et les flèches du montage ne valent qu'en mode Aperçu.

### Exporter

- **Copier** (⌘C) : exporte en MP4 (H.264) et met le fichier dans le presse-papiers, à coller dans Slack, Mail ou le Finder. La définition se choisit dans **Réglages › Export › Vidéos copiées** (1080p au départ).
- **Enregistrer…** (⌘S) : MP4 (H.264), compatible partout ; MP4 (HEVC), plus léger ; GIF animé **net** (15 images par seconde) ; ou GIF animé **léger** (10 images par seconde, compression plus poussée : un peu moins fluide, à peine moins fin, environ un tiers de moins à télécharger). Le format choisi est retenu pour la fois suivante. Pour un MP4, le menu **Taille** propose : maximale (jusqu'à 4K), 1080p ou 720p.
- **Partager** : exporte la vidéo, puis ouvre le menu de partage de macOS.
- **Qualité des MP4** : **Réglages › Export › Qualité des vidéos**. « Équilibrée » (au départ) donne environ 40 Mo par minute en 1080p à 30 images par seconde ; « Légère » la moitié, pour partager ; « Maximale » le double, pour garder le texte fin bien net.
- Pendant un export, **Annuler** (ou Échap) l'interrompt. Fermer la fenêtre l'interrompt aussi.

Bon à savoir :
- un GIF est réduit à 1000 px au plus et à 15 images par seconde (10 pour le GIF léger), sans le son. Seul ce qui change d'une image à l'autre est enregistré : un écran qui bouge peu donne un GIF léger, mais les zooms et la vue qui suit le curseur redessinent toute l'image et l'alourdissent. Au-delà de 30 secondes, Cliché demande confirmation ; au-delà de 90 secondes, le GIF est refusé (net ou léger) ;
- le fond transparent devient noir, car une vidéo MP4 n'a pas de transparence ;
- la vidéo exportée est limitée à 4K (3840 × 2160).

### Ce qui est gardé

- **Tes réglages** : ce que tu règles sert la fois suivante, sans rien avoir à enregistrer. Cela vaut pour le cadre (fond, marge, coins, ombre, format), retenu à part pour les captures et pour les vidéos, l'outil et le style des annotations (communs aux captures et aux vidéos), les zooms et le curseur, la pastille de la caméra (coin, forme, taille, miroir, affichée ou non) et le volume du micro et du son du Mac. Une bande son coupée ne l'est que pour cet enregistrement. Un enregistrement que tu rouvres retrouve ses propres réglages ; seuls ceux que tu y changes deviennent ceux des suivants.
- **Enregistrement de Cliché** : le montage, les annotations, le recadrage et le cadre sont sauvegardés au fil de l'eau dans son dossier. Tu les retrouves à la réouverture.
- **Vidéo importée** : rien n'est gardé à la fermeture. Exporte avant de fermer la fenêtre.

### Vidéo importée

- Pour l'ouvrir : menu de l'icône › **Avancés › Ouvrir une image ou une vidéo…**, ou glisse la vidéo sur l'icône de l'app.
- Elle se monte comme un enregistrement : coupes, vitesses, zooms posés à la main, annotations, cadre.
- Il lui manque le suivi de la souris : pas d'onglet Curseur, pas de zooms automatiques.

**Retirer les bordures** analyse 6 images réparties dans la vidéo et ne retire que ce qui est une bordure sur toutes, pour qu'une scène sombre ne soit pas rognée par erreur.

### Fichiers MKV, WebM, AVI…

macOS ne lit pas ces formats. Cliché les convertit automatiquement en MP4 à l'ouverture grâce à **ffmpeg**, à installer une seule fois :

```bash
brew install ffmpeg        # Homebrew : https://brew.sh
```

Pour un MKV enregistré avec OBS, la conversion change seulement le conteneur et prend quelques secondes. Les autres codecs (VP9, AV1…) sont réencodés, ce qui est plus long.

Autre solution côté OBS : *Réglages › Sortie › Format d'enregistrement* en **MP4 fragmenté** ou **MOV fragmenté**. Cliché ouvre alors les enregistrements directement.

---

## Réglages et autres fenêtres

**Réglages…** est dans le menu de l'icône (⌘, quand une fenêtre de Cliché est au premier plan). Juste en dessous, **Raccourcis…** ouvre la même fenêtre sur l'onglet Raccourcis.

| Onglet | Ce qu'on y règle |
|---|---|
| Général | Ouvrir Cliché à la connexion ; quoi faire après une capture ; fermer l'éditeur après une copie ; taille de l'historique ; mises à jour et version installée |
| Raccourcis | Les six raccourcis globaux ; **Tous les raccourcis de l'app…** ouvre la fenêtre « Raccourcis clavier » |
| Export | Taille des images et des vidéos copiées ; qualité des vidéos (MP4) ; qualité des JPEG |
| Enregistrement | Compte à rebours ; cadence ; dossier des enregistrements ; nettoyage automatique |
| Autorisations | L'état des quatre autorisations, avec un bouton pour chacune ; **Dépannage** : revoir la prise en main, créer un rapport de diagnostic |

Le menu de l'icône, de haut en bas :

- **Copier une zone**, puis **Capturer** : une zone, une fenêtre, l'écran entier, la page web.
- **Enregistrer une zone**, puis **Enregistrer** : l'écran entier, une fenêtre, la page web, et **Choisir avec la barre…** (micro, son du Mac, caméra).
- **Récents…** : la fenêtre « Captures et enregistrements », avec un onglet pour chacun.
- **Réglages…** et **Raccourcis…**
- **Rechercher une mise à jour…** : seulement si ta copie de Cliché a une adresse de mise à jour.
- **Avancés** : le retardateur, **Ouvrir une image ou une vidéo…**, **Image du presse-papiers**.
- **À propos de Cliché** et **Quitter Cliché**.

Les autres fenêtres s'ouvrent depuis les Réglages :

- **Raccourcis › Tous les raccourcis de l'app…** : les raccourcis de l'app, au même endroit.
- **Autorisations › Revoir la prise en main…** : l'écran du premier lancement.
- **Autorisations › Créer un rapport de diagnostic…** : Cliché se teste pendant une quarantaine de secondes et range un fichier texte sur le Bureau. C'est ce fichier qu'il faut envoyer si quelque chose ne marche pas. Il contient des mesures, aucune image.

Tant qu'une fenêtre de Cliché est ouverte, l'app a aussi son icône dans le Dock et ses menus en haut de l'écran : Fichier, Édition, Outils, Présentation, Fenêtre, Aide. Le menu **Aide** donne aussi les raccourcis clavier, la prise en main et le rapport de diagnostic.

Où Cliché range ses fichiers :

- les enregistrements : `~/Movies/Cliché`, ou le dossier choisi dans les Réglages ;
- l'historique des captures, tes images de fond et tes préréglages de style (`Préréglages.json` pour les captures, `Préréglages vidéo.json` pour les vidéos) : `~/Library/Application Support/Cliché`.

---

## Partager l'app avec l'équipe

Cette partie est pour la personne qui distribue Cliché. Deux situations :

- **sans compte développeur Apple** : ça marche, mais macOS bloque l'app au premier lancement chez chaque collègue (points 1 à 3) ;
- **avec le compte d'un ami développeur** : l'app s'ouvre normalement partout (point 4).

### 1. Récupérer l'app sans la compiler

GitHub fabrique l'image disque (.dmg) à ta place, avec le workflow « Version à distribuer ».

1. Ouvre la page du dépôt sur GitHub, onglet **Actions**.
2. Dans la liste de gauche, clique **Version à distribuer**.
3. Clique l'exécution la plus récente qui porte une coche verte.
4. En bas de la page, sous **Artifacts**, clique **Cliche-dmg**.

Tu télécharges un zip. Il contient `Cliche-<version>.dmg`, à envoyer aux collègues, et `version.json`, qui sert aux mises à jour (point 5).

Pour fabriquer une version fraîche : à l'étape 2, bouton **Run workflow**, choisis la branche, puis **Run workflow**. Attends que la nouvelle exécution porte sa coche verte.

Bon à savoir :
- le dépôt est public : la page se consulte sans compte, mais télécharger l'artefact demande d'être connecté à GitHub ;
- GitHub garde ce fichier 30 jours ; passé ce délai, relance le workflow ;
- le workflow se lance aussi tout seul quand on pousse une modification de `build.sh`, `release.sh`, `VERSION`, `Resources/` ou du workflow lui-même, et quand on pousse une étiquette `v…` (point 6) ;
- le bouton **Run workflow** n'apparaît que si le workflow existe sur la branche par défaut du dépôt ;
- les exécutions sont gratuites tant que le dépôt est public.

Tant que les secrets du point 4 ne sont pas en place, cette image disque contient une app signée localement (point 3).

### 2. Compiler soi-même

```bash
./build.sh                  # compile, installe dans /Applications et lance l'app
./build.sh --no-install     # compile seulement : build/Cliché.app
./build.sh --universal      # app qui tourne sur les Mac Apple Silicon et Intel
./release.sh                # image disque à distribuer : build/Cliche-<version>.dmg
```

- `build.sh` : les deux options se combinent. Si `/Applications` n'est pas accessible en écriture, l'app est installée dans `~/Applications`.
- `release.sh` : lance `./build.sh --no-install --universal`, puis fabrique `build/Cliche-<version>.dmg` et `build/version.json`. La fenêtre de l'image disque montre l'app à gauche, une flèche, et le dossier Applications à droite, sur un fond dessiné par `Resources/dmg-background.swift`. Le script demande au Finder de la mettre en page : macOS peut demander une fois l'autorisation de contrôler le Finder. Si le Finder ne répond pas, l'image disque est fabriquée quand même, sans cette mise en page.

Variables facultatives, à écrire devant la commande :

| Variable | Lue par | Rôle |
|---|---|---|
| `SIGN_IDENTITY` | `build.sh`, `release.sh` | Identité de signature, par exemple `"Developer ID Application: Prénom Nom (ABCDE12345)"`. Sans elle, l'app est signée localement. |
| `NOTARY_PROFILE` | `release.sh` | Nom du profil `notarytool` enregistré dans le trousseau. Avec lui, l'image disque est validée par Apple. |
| `UPDATE_FEED_URL` | `build.sh`, donc aussi `release.sh` | Adresse https du fichier de mise à jour, inscrite dans l'app. Sans elle, l'app ne contacte jamais Internet. |
| `DOWNLOAD_URL` | `release.sh` | Adresse du .dmg, écrite dans `version.json`. |

### 3. Chez un collègue, avec une version non signée

Sans compte développeur Apple, l'app est « signée localement ». Elle marche, mais macOS ne sait pas d'où elle vient et la bloque au premier lancement.

Pour l'ouvrir quand même :

- clic droit sur l'app dans le dossier Applications › **Ouvrir** ;
- ou *Réglages Système › Confidentialité et sécurité*, puis **Ouvrir quand même**.

Selon la version de macOS, c'est l'une ou l'autre. Le blocage peut revenir à chaque nouvelle version que tu installes.

Ensuite, accorde les autorisations (voir « Premier lancement et autorisations »).

**Après une mise à jour** : `build.sh` signe l'app de façon que macOS la reconnaisse comme la même app d'une version à l'autre, pour que les autorisations soient conservées. Si macOS les redemande quand même, ou si les captures ne montrent plus que le fond d'écran : retire Cliché de la liste dans *Réglages Système › Confidentialité et sécurité*, relance l'app et accorde de nouveau l'autorisation (voir « Dépannage »).

### 4. Faire les choses bien, avec un compte Apple Developer

Avec un compte développeur Apple, l'app est signée « Developer ID » puis validée par Apple (la notarisation). Elle s'ouvre alors normalement sur tous les Mac, sans manipulation.

Ce qu'il faut de la part de ton ami :

- un certificat **Developer ID Application**, créé depuis son compte développeur ;
- son identifiant Apple et l'identifiant de son équipe (de la forme `ABCDE12345`) ;
- un « mot de passe pour app », créé sur account.apple.com.

**Ces informations permettent de signer des apps en son nom.** Elles vont dans le trousseau d'un Mac ou dans les réglages de GitHub. Jamais dans le dépôt, ni dans un chat, ni dans un e-mail.

Deux façons de faire.

**A. Ton ami fabrique la version sur son Mac.** Rien de secret ne quitte son Mac.

1. Il récupère le dépôt (il est public : `git clone https://github.com/linus-0/cliche`).
2. Il vérifie que son certificat est dans son trousseau. La commande doit afficher une ligne « Developer ID Application: … » :

   ```bash
   security find-identity -v -p codesigning
   ```

3. Une fois pour toutes, il enregistre ses identifiants de validation dans son trousseau. La commande demande le mot de passe pour app :

   ```bash
   xcrun notarytool store-credentials "cliche" --apple-id "…" --team-id "ABCDE12345"
   ```

4. À chaque version :

   ```bash
   SIGN_IDENTITY="Developer ID Application: Prénom Nom (ABCDE12345)" NOTARY_PROFILE="cliche" ./release.sh
   ```

5. Il t'envoie `build/Cliche-<version>.dmg`.

Le script signe l'app et l'image disque, soumet l'image disque à Apple, attend sa validation (quelques minutes) et la joint à l'image disque. Sans `NOTARY_PROFILE`, l'app est signée mais pas validée : macOS affichera un avertissement.

**B. GitHub signe et valide tout seul.** Le workflow « Version à distribuer » lit des secrets dans les réglages du dépôt : *Settings › Secrets and variables › Actions*.

Onglet **Secrets**, un secret par ligne :

| Secret | Valeur |
|---|---|
| `MACOS_CERTIFICATE_P12` | Le certificat « Developer ID Application » exporté en .p12, puis encodé en base64 |
| `MACOS_CERTIFICATE_PASSWORD` | Le mot de passe choisi à l'export du .p12 |
| `SIGN_IDENTITY` | `Developer ID Application: Prénom Nom (ABCDE12345)` |
| `NOTARY_APPLE_ID` | L'identifiant Apple du compte développeur |
| `NOTARY_TEAM_ID` | L'identifiant de l'équipe (`ABCDE12345`) |
| `NOTARY_PASSWORD` | Le « mot de passe pour app » créé sur account.apple.com |

Onglet **Variables**, facultatif : `UPDATE_FEED_URL`, l'adresse du fichier de mise à jour, et `DOWNLOAD_URL`, l'adresse où l'équipe télécharge le .dmg (point 5).

Pour préparer le premier secret, ton ami exporte son certificat en .p12 depuis l'app Trousseaux d'accès de son Mac, puis copie sa version base64 dans le presse-papiers :

```bash
base64 -i certificat.p12 | pbcopy
```

Saisissez ces valeurs ensemble, devant le même écran, plutôt que de les faire voyager. Une fois enregistré, un secret GitHub ne s'affiche plus.

Ce que fait le workflow selon ce qu'il trouve :

- aucun secret : signature locale, comme au point 3 ;
- les trois premiers : app signée Developer ID ;
- les six : app signée, puis validée par Apple. Le journal de l'étape « Fabrication » contient alors la ligne « Version validée par Apple ».

### 5. Mises à jour

Une copie de Cliché peut prévenir qu'une version plus récente existe. Il faut pour cela lui donner, à la fabrication, l'adresse d'un petit fichier : c'est `UPDATE_FEED_URL` (variable devant `./build.sh` ou `./release.sh`, ou variable GitHub du point 4).

À cette adresse, tu déposes un fichier JSON :

```json
{
  "version": "2.1.0",
  "url": "https://example.com/Cliche-2.1.0.dmg",
  "notes": "Ce qui change dans cette version."
}
```

Ce que fait l'app :

- au lancement, une fois par jour au plus, elle lit ce fichier. Cette vérification se coupe dans **Réglages › Général › Vérifier au lancement** ; **Vérifier maintenant** et le menu **Rechercher une mise à jour…** la lancent à la main ;
- si le numéro est plus récent que le sien, elle affiche « Cliché 2.1.0 est disponible », avec les notes et trois boutons : **Télécharger**, **Plus tard**, **Ignorer cette version** ;
- **Télécharger** ouvre l'adresse `url` dans le navigateur. L'app ne télécharge et n'installe rien elle-même : tu remplaces l'ancienne app par la nouvelle.

C'est le seul accès réseau de l'app. Elle lit ce fichier en https et n'envoie rien. Les deux adresses doivent commencer par `https://`, sinon elles sont ignorées. Une copie fabriquée sans `UPDATE_FEED_URL` ne contacte jamais Internet : elle se met à jour en réinstallant une version plus récente.

Pour publier une mise à jour :

1. Fabrique la nouvelle version : tu obtiens le .dmg et `version.json`.
2. Dépose le .dmg là où tes collègues peuvent le télécharger.
3. Dans `version.json`, remplis `url` (l'adresse du .dmg ou de sa page) et `notes`. `release.sh` remplit `url` tout seul si tu lui donnes `DOWNLOAD_URL` (sur GitHub : la variable `DOWNLOAD_URL` du point 4).
4. Dépose `version.json` à l'adresse de `UPDATE_FEED_URL`.

L'adresse de `UPDATE_FEED_URL` doit être lisible sans mot de passe : l'app n'envoie aucun identifiant. Un fichier de ce dépôt public convient, par son adresse `raw.githubusercontent.com`.

### 6. Numéro de version et étiquettes

Le numéro de version est dans le fichier `VERSION`, sur une ligne (`2.0.0`). `build.sh` l'inscrit dans l'app, `release.sh` s'en sert pour nommer l'image disque et remplir `version.json`. Le numéro entre parenthèses affiché dans **Réglages › Général › Version installée** est le nombre de commits : il augmente tout seul.

Pour publier la version 2.1.0 :

1. Écris `2.1.0` dans `VERSION`, commite, pousse.
2. Pose l'étiquette et pousse-la :

   ```bash
   git tag v2.1.0
   git push origin v2.1.0
   ```

3. GitHub lance « Version à distribuer » et crée une *release* « Cliché 2.1.0 », avec l'image disque et `version.json` en pièces jointes.

Bon à savoir :
- c'est l'étiquette qui déclenche la *release* ; elle doit commencer par `v` ;
- l'étiquette doit correspondre au fichier `VERSION` (`v2.1.0` pour `2.1.0`), sinon la fabrication s'arrête avec un message : mets d'abord le bon numéro dans `VERSION` ;
- pousser une modification de `VERSION` sans étiquette fabrique une image disque (point 1), mais pas de *release*.

---

## Dépannage

**macOS refuse d'ouvrir Cliché.**
C'est le blocage des versions non signées : voir « 3. Chez un collègue, avec une version non signée ».

**Les captures ne montrent que le fond d'écran, ou l'alerte d'autorisation revient sans cesse.**
`build.sh` signe l'app de façon que macOS la reconnaisse d'une compilation à l'autre : l'autorisation est normalement conservée. Si elle reste bloquée, retire Cliché de la liste « Enregistrement de l'écran » avec le bouton −, ou lance :

```bash
tccutil reset ScreenCapture fr.cliche.app
```

Relance ensuite Cliché et accepte de nouveau l'autorisation.

**« Capturer la page web » affiche « Page introuvable » ou redemande l'accessibilité.**
Vérifie que Cliché est activé dans *Réglages Système › Confidentialité et sécurité › Accessibilité*. Pour repartir de zéro :

```bash
tccutil reset Accessibility fr.cliche.app
```

Si la page reste introuvable, ce journal indique ce que Cliché a trouvé dans la fenêtre (tailles et positions seulement) :

```bash
/usr/bin/log show --last 5m --predicate 'subsystem == "fr.cliche.app"'
```

**Un raccourci ne fait rien.**
Une autre app utilise peut-être déjà ce raccourci. Quand macOS le signale, le menu de Cliché affiche « Raccourci indisponible » en première ligne. Choisis-en un autre dans **Réglages › Raccourcis**. Le menu, lui, fonctionne toujours.

**Le micro ou la caméra ne s'active pas.**
Si macOS a refusé l'accès, la barre d'enregistrement le dit et propose **Ouvrir les Réglages**. L'état des autorisations est aussi dans **Réglages › Autorisations**.

**Une vidéo MKV, WebM ou AVI ne s'ouvre pas.**
Il manque ffmpeg : voir « Fichiers MKV, WebM, AVI… ».

**Une capture s'ouvre vide, ou tu veux vérifier que tout fonctionne.**
**Réglages › Autorisations › Créer un rapport de diagnostic…**. Cliché contrôle ses autorisations, la capture de chaque écran, l'affichage de l'éditeur, le mode page web et l'enregistrement vidéo (pause et son compris), puis écrit un rapport texte sur le Bureau. Des fenêtres d'essai s'ouvrent un instant. Si tu as autorisé le micro et la caméra, ils s'allument quelques secondes. Aucune image ni vidéo n'est conservée. La même chose depuis le Terminal :

```bash
open -n "/Applications/Cliché.app" --args --diagnostic ~/Desktop/cliche-diagnostic.txt
```

**`build.sh` affiche « Swift est introuvable ».**
Lance `xcode-select --install`.

---

## Pour les développeurs

### Tests

```bash
./test.sh
```

Les arguments sont passés à `swift test`, par exemple `./test.sh --filter comparaisonDesVersions`.

Pour mesurer le poids des GIF sur un vrai enregistrement : `CLICHE_GIF_ENREGISTREMENT=<copie du dossier> CLICHE_GIF_ESSAIS="15:5,10:8" ./test.sh --filter gifMesureSurUnEnregistrement` (images par seconde : perte ; `CLICHE_GIF_DOSSIER=…` pour garder les GIF). Travaille sur une copie : le montage peut y être réécrit.

Les tests se lancent aussi tout seuls sur GitHub Actions, à chaque push, sur n'importe quelle branche (workflow « Tests » : compilation, puis tests, sur une machine macOS). Un nouveau push sur la même branche annule l'exécution précédente. Le dépôt étant public, ces exécutions ne consomment pas de minutes payantes.

Ce sont les seules vérifications automatiques : la compilation et les tests unitaires. Ils ne remplacent pas un essai de l'app sur un Mac.

Les tests couvrent la logique et le dessin hors écran : détection des bordures, mise en page, recadrage et annulation, annotations, historique des captures, tailles d'export, lecture du texte, réglages et raccourcis, préréglages de style, repérage et rognage de la page web, fichiers temporaires, écriture des enregistrements (pauses, bandes son, caméra), récupération d'un enregistrement interrompu, montage (coupes, vitesses, zooms automatiques, trajectoire de la vue et du curseur), ligne de temps, export vidéo (mise en page, couleurs, son, annotations limitées à un passage) et comparaison des numéros de version.

### Organisation du code

```
Sources/Cliche/

  L'app et ses fenêtres
    ClicheApp.swift               Point d'entrée : app de barre des menus
    AppDelegate.swift             Icône et menu de la barre des menus, menu principal, captures, ouverture des fichiers
    AppWindows.swift              Fenêtres uniques : Réglages, prise en main, bibliothèque, raccourcis
    HotKeys.swift                 Raccourcis clavier globaux (Carbon)
    Settings.swift                Réglages de l'app, raccourcis modifiables, tailles d'export
    SettingsWindow.swift          Fenêtre Réglages et ses cinq onglets
    Permissions.swift             Autorisations de macOS, écran de prise en main, relance de l'app
    HelpWindow.swift              Fenêtre « Raccourcis clavier »
    LibraryWindow.swift           Fenêtre « Captures et enregistrements »
    UpdateChecker.swift           Recherche de mise à jour (le seul accès au réseau)
    Diagnostic.swift              Auto-diagnostic (option --diagnostic)

  Captures
    Capture.swift                 Appel à screencapture, chargement des images
    WebPageCapture.swift          Page web seule : repérage par l'accessibilité, capture, rognage
    CaptureHUD.swift              Petite fenêtre de la capture express
    CaptureHistory.swift          Historique des captures, avec leurs annotations
    TextRecognition.swift         Lecture du texte d'une capture (Vision)

  Éditeur
    Model.swift                   Outils, annotations, couleurs, fonds, formats
    EditorDocument.swift          État d'un éditeur : image ou vidéo, annotations, cadre, recadrage, annulation
    EditorWindowController.swift  Fenêtre, clavier du montage, copier, enregistrer, partager
    EditorView.swift              Interface SwiftUI : barres du haut, outils, panneau de droite
    CanvasView.swift              Zone de dessin : souris, clavier, texte, zoom dans l'image
    CropView.swift                Recadrage à la souris
    Renderer.swift                Dessin de la composition, identique à l'écran et à l'export
    StylePresets.swift            Images de fond perso, préréglages de style (.clichestyle)
    BorderDetector.swift          Détection des bandes noires et des bordures
    Geometry.swift                Utilitaires géométriques

  Enregistrement de l'écran
    RecordingController.swift     Déroulé d'un enregistrement, du choix du mode à l'éditeur
    RecordingPicker.swift         Barre de lancement, sélection d'une zone ou d'une fenêtre
    RecordingOverlays.swift       Compte à rebours, cadre autour de la zone, repères d'écran, touche Échap
    RecordingHUD.swift            Pupitre pendant l'enregistrement, pastille de la caméra
    ScreenRecorder.swift          Capture de l'écran (ScreenCaptureKit), fichier écrit par fragments
    MediaCapture.swift            Micro et caméra : appareils, autorisations, capture
    SideTrackWriter.swift         Fichiers à part pour le son du Mac, le micro et la caméra
    CursorTracker.swift           Suivi de la souris : positions, clics, formes du curseur
    CursorJournal.swift           Journal de la souris, écrit au fil de l'eau
    RecordingStore.swift          Dossiers des enregistrements, nettoyage
    RecordingRecovery.swift       Récupération d'un enregistrement interrompu
    RecordingModel.swift          Données d'un enregistrement, pauses, réglages et état du montage

  Montage et export vidéo
    RecordingTimelineView.swift   Ligne de temps : passages, zooms, annotations, tête de lecture
    RecordingInspector.swift      Réglages des zooms, du curseur, du son et de la caméra
    RecordingPlayer.swift         Lecture du montage dans l'éditeur
    Filmstrip.swift               Vignettes de la ligne de temps
    ZoomEngine.swift              Zooms automatiques et trajectoire de la vue
    CursorMotion.swift            Trajectoire lissée du curseur, effets de clic
    RecordingRenderer.swift       Zoom, curseur et flou de mouvement, image par image
    VideoSource.swift             Lecture d'une vidéo : pistes, durée, images, bandes son
    VideoRenderer.swift           Composition image par image, aperçu, export MP4
    VideoExporter.swift           Export MP4 au débit choisi (qualité légère, équilibrée, maximale)
    GIFExporter.swift             Export en GIF animé (deux passes sur la vidéo)
    GIFEncoder.swift              Encodeur GIF : palette commune, seules les zones qui changent, LZW
    VideoConverter.swift          Conversion MKV/WebM/AVI → MP4 avec ffmpeg
    TemporaryFiles.swift          Nettoyage des fichiers de travail

Tests/ClicheTests/                Tests (lancés par ./test.sh)
Resources/                        Info.plist, droits micro et caméra pour la signature, icône, fond de l'image disque
build.sh, release.sh, VERSION     Fabrication de l'app et de l'image disque
install.sh                        Installation en une ligne : outils Apple, téléchargement, compilation
.github/workflows/                tests.yml (tests) et release.yml (version à distribuer)
```

### Personnaliser

- **Dégradés** : liste `GradientPreset.all` dans `Sources/Cliche/Model.swift`.
- **Couleurs d'annotation** : `RGBA.annotationPalette` dans le même fichier.
- **Raccourcis d'origine** : `ShortcutAction.defaultShortcut` dans `Sources/Cliche/Settings.swift`.
- **Navigateurs reconnus** pour la page web : `WebPageCapture.browserBundleIDs` dans `Sources/Cliche/WebPageCapture.swift`.

Relance ensuite `./build.sh`.

---

## Limites connues

- L'interface est en français, et seulement en français.
- Il faut macOS 14 (Sonoma) ou plus récent.
- Une version non signée est bloquée par macOS au premier lancement (voir « 3. Chez un collègue, avec une version non signée »).
- En mode **Fenêtre** ou **Page web**, la vidéo ne montre ni les menus ni les fenêtres secondaires de l'app filmée.
- **Capturer la page web** ne prend que la partie visible de la page.
- Un GIF est limité à 1000 px et 15 images par seconde (10 pour le GIF léger), sans le son, et refusé au-delà de 90 secondes.
- Les fichiers MKV, WebM, AVI… ont besoin de ffmpeg.
- Une vidéo importée n'a ni curseur redessiné ni zooms automatiques, et son montage n'est pas gardé à la fermeture.
- En vidéo, l'export est limité à 4K et le fond transparent devient noir.
- Les seules vérifications automatiques sont la compilation et les tests unitaires sur GitHub Actions.
