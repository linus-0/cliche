#!/usr/bin/env bash
# Compile Cliché et produit Cliché.app.
#   ./build.sh               → compile, installe dans /Applications et lance l'app
#   ./build.sh --no-install  → compile seulement (build/Cliché.app)
set -eo pipefail
cd "$(dirname "$0")"

APP_NAME="Cliché"
EXEC_NAME="Cliche"
BUILD_DIR="build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
INSTALL=1
for arg in "$@"; do
  if [ "$arg" = "--no-install" ]; then INSTALL=0; fi
done

if ! command -v swift >/dev/null 2>&1; then
  echo "❌ Swift est introuvable. Installe les outils de développement Apple :"
  echo "   xcode-select --install"
  exit 1
fi

echo "▸ Compilation (release)…"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

echo "▸ Assemblage de $APP_NAME.app…"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_DIR/$EXEC_NAME" "$APP_DIR/Contents/MacOS/$EXEC_NAME"
cp Resources/Info.plist "$APP_DIR/Contents/Info.plist"

echo "▸ Icône…"
ICONSET="$BUILD_DIR/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

echo "▸ Signature locale…"
# Exigence de signature fixe (basée sur l'identifiant de l'app) : macOS reconnaît ainsi
# Cliché comme la même app après chaque recompilation, et garde l'autorisation
# « Enregistrement de l'écran » au lieu de la redemander.
codesign --force --deep --sign - \
  --requirements '=designated => identifier "fr.cliche.app"' \
  "$APP_DIR"

if [ "$INSTALL" -eq 1 ]; then
  DEST="/Applications"
  if [ ! -w "$DEST" ]; then
    DEST="$HOME/Applications"
    mkdir -p "$DEST"
  fi
  pkill -x "$EXEC_NAME" 2>/dev/null || true
  sleep 0.5
  rm -rf "$DEST/$APP_NAME.app"
  cp -R "$APP_DIR" "$DEST/"
  echo "✅ Installé : $DEST/$APP_NAME.app"
  open "$DEST/$APP_NAME.app"
else
  echo "✅ App prête : $APP_DIR"
fi
