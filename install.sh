#!/usr/bin/env bash
# Installe (ou met à jour) Cliché sur ce Mac, en le compilant sur place.
#
# À coller dans le Terminal :
#   curl -fsSL https://raw.githubusercontent.com/linus-0/cliche/claude/stoic-dijkstra-z9poso/install.sh | bash
#
# Pourquoi compiler plutôt qu'ouvrir un .dmg : une app compilée sur le Mac lui-même n'est pas
# « téléchargée », macOS ne la bloque donc pas, même sur un Mac géré par l'entreprise.
#
# Le script : installe les outils de développement Apple s'il le faut (et attend la fin de leur
# installation), télécharge le projet dans ~/cliche (ou le met à jour), compile, installe dans
# /Applications et lance Cliché. On peut le relancer autant de fois qu'on veut.
set -eo pipefail

BRANCH="${CLICHE_BRANCH:-claude/stoic-dijkstra-z9poso}"
REPO="https://github.com/linus-0/cliche"
DEST="${CLICHE_DIR:-$HOME/cliche}"

say()  { printf '\n\033[1m%s\033[0m\n' "$1"; }
fail() { printf '\n❌ %s\n' "$1"; exit 1; }

[ "$(uname)" = "Darwin" ] || fail "Ce script ne marche que sur un Mac."

# 1. Outils de développement Apple (compilateur Swift et git).
if ! xcode-select -p >/dev/null 2>&1 || ! command -v swift >/dev/null 2>&1; then
  say "1/3 · Installation des outils de développement Apple"
  echo "Une fenêtre va s'ouvrir : clique « Installer », puis accepte la licence."
  echo "Le téléchargement prend 5 à 20 minutes. Laisse cette fenêtre du Terminal ouverte :"
  echo "l'installation de Cliché reprendra toute seule à la fin."
  xcode-select --install >/dev/null 2>&1 || true
  waited=0
  until xcode-select -p >/dev/null 2>&1 && command -v swift >/dev/null 2>&1; do
    sleep 10
    waited=$((waited + 10))
    if [ $((waited % 60)) -eq 0 ]; then echo "   … toujours en cours ($((waited / 60)) min)"; fi
    if [ "$waited" -ge 3600 ]; then
      fail "Les outils ne sont toujours pas installés après une heure. Relance cette commande une fois leur installation terminée."
    fi
  done
  echo "✅ Outils installés."
else
  say "1/3 · Outils de développement Apple : déjà installés"
fi

# 2. Le projet.
if [ -d "$DEST/.git" ]; then
  say "2/3 · Mise à jour de Cliché"
  git -C "$DEST" fetch --quiet origin "$BRANCH"
  git -C "$DEST" checkout --quiet "$BRANCH"
  git -C "$DEST" pull --quiet --ff-only origin "$BRANCH" \
    || fail "Le dossier $DEST contient des modifications locales. Mets-le de côté (renomme-le) et relance la commande."
elif [ -e "$DEST" ]; then
  fail "Le dossier $DEST existe déjà mais ne contient pas Cliché. Renomme-le, puis relance la commande."
else
  say "2/3 · Téléchargement de Cliché dans $DEST"
  git clone --quiet --branch "$BRANCH" "$REPO" "$DEST"
fi

# 3. Compilation, installation, lancement.
say "3/3 · Compilation (2 à 5 minutes, du texte va défiler : c'est normal)"
"$DEST/build.sh"

say "✅ Cliché est installé dans Applications et vient de se lancer."
echo "Cherche son icône (un viseur) en haut à droite de l'écran, dans la barre des menus."
echo "Au premier lancement, autorise « Enregistrement de l'écran » quand macOS le demande, puis relance Cliché."
echo "Pour mettre Cliché à jour plus tard : recolle la même commande."
