#!/usr/bin/env bash
# Compile Cliché et produit Cliché.app.
#   ./build.sh               → compile, installe dans /Applications et lance l'app
#   ./build.sh --no-install  → compile seulement (build/Cliché.app)
#   ./build.sh --universal   → app qui tourne sur les Mac Apple Silicon et Intel (pour la distribuer)
#
# Variables facultatives :
#   SIGN_IDENTITY     identité de signature, par ex. "Developer ID Application: Prénom Nom (ABCDE12345)".
#                     Sans elle, l'app est signée localement : parfaite pour ce Mac, bloquée sur les autres.
#   UPDATE_FEED_URL   adresse https du fichier de mise à jour (voir release.sh). Sans elle, l'app ne
#                     contacte jamais Internet.
set -eo pipefail
cd "$(dirname "$0")"

APP_NAME="Cliché"
EXEC_NAME="Cliche"
BUNDLE_ID="fr.cliche.app"
BUILD_DIR="build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
INSTALL=1
UNIVERSAL=0
for arg in "$@"; do
  case "$arg" in
    --no-install) INSTALL=0 ;;
    --universal) UNIVERSAL=1 ;;
  esac
done

if ! command -v swift >/dev/null 2>&1; then
  echo "❌ Swift est introuvable. Installe les outils de développement Apple :"
  echo "   xcode-select --install"
  exit 1
fi

VERSION="$(tr -d '[:space:]' < VERSION 2>/dev/null || true)"
VERSION="${VERSION:-1.0.0}"
# Numéro de build : le nombre de commits, pour qu'il augmente tout seul.
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

echo "▸ Compilation de Cliché $VERSION ($BUILD_NUMBER)…"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
if [ "$UNIVERSAL" -eq 1 ]; then
  # Une compilation par architecture, réunies ensuite dans un seul fichier.
  swift build -c release --arch arm64
  swift build -c release --arch x86_64
  lipo -create \
    "$(swift build -c release --arch arm64 --show-bin-path)/$EXEC_NAME" \
    "$(swift build -c release --arch x86_64 --show-bin-path)/$EXEC_NAME" \
    -output "$APP_DIR/Contents/MacOS/$EXEC_NAME"
else
  swift build -c release
  cp "$(swift build -c release --show-bin-path)/$EXEC_NAME" "$APP_DIR/Contents/MacOS/$EXEC_NAME"
fi

echo "▸ Assemblage de $APP_NAME.app…"
PLIST="$APP_DIR/Contents/Info.plist"
cp Resources/Info.plist "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$PLIST"
if [ -n "${UPDATE_FEED_URL:-}" ]; then
  /usr/libexec/PlistBuddy -c "Add :ClicheUpdateFeedURL string $UPDATE_FEED_URL" "$PLIST"
fi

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

if [ -n "${SIGN_IDENTITY:-}" ]; then
  echo "▸ Signature avec « $SIGN_IDENTITY »…"
  # Signature reconnue par macOS sur n'importe quel Mac (une fois l'app validée par Apple, voir release.sh).
  codesign --force --options runtime --timestamp \
    --entitlements Resources/Cliche.entitlements \
    --sign "$SIGN_IDENTITY" "$APP_DIR"
else
  echo "▸ Signature locale…"
  # Exigence de signature fixe (basée sur l'identifiant de l'app) : macOS reconnaît ainsi
  # Cliché comme la même app après chaque recompilation, et garde l'autorisation
  # « Enregistrement de l'écran » au lieu de la redemander.
  codesign --force --deep --sign - \
    --requirements "=designated => identifier \"$BUNDLE_ID\"" \
    "$APP_DIR"
fi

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
  echo "✅ Installé : $DEST/$APP_NAME.app (version $VERSION)"
  open "$DEST/$APP_NAME.app"
else
  echo "✅ App prête : $APP_DIR (version $VERSION)"
fi
