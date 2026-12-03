#!/usr/bin/env bash
# Prépare une version de Cliché à distribuer à l'équipe : une image disque (.dmg) à double-cliquer.
#
#   ./release.sh
#
# Sans rien d'autre, l'image contient une app signée localement : elle marche, mais macOS la bloque
# au premier lancement chez tes collègues (clic droit › Ouvrir, ou Réglages Système › Confidentialité
# et sécurité › « Ouvrir quand même »).
#
# Pour une app qui s'ouvre normalement partout, il faut un compte développeur Apple, et deux variables :
#
#   SIGN_IDENTITY    "Developer ID Application: Prénom Nom (ABCDE12345)"
#                    (le certificat doit être dans le trousseau de ce Mac : `security find-identity -v -p codesigning`)
#   NOTARY_PROFILE   nom d'un profil créé une fois pour toutes avec :
#                    xcrun notarytool store-credentials "cliche" --apple-id "…" --team-id "ABCDE12345"
#                    (la commande demande un « mot de passe pour app », créé sur account.apple.com)
#
#   SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE="cliche" ./release.sh
#
# Facultatif : UPDATE_FEED_URL, l'adresse https où tu déposeras build/version.json. Les copies de
# Cliché construites avec cette adresse y liront le numéro de la dernière version et proposeront
# de la télécharger. DOWNLOAD_URL est l'adresse du .dmg écrite dans ce fichier.
set -eo pipefail
cd "$(dirname "$0")"

APP_NAME="Cliché"
VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD_DIR="build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
DMG="$BUILD_DIR/Cliche-$VERSION.dmg"

./build.sh --no-install --universal

echo "▸ Image disque…"
STAGING="$BUILD_DIR/dmg"
rm -rf "$STAGING" "$DMG"
mkdir -p "$STAGING"
cp -R "$APP_DIR" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
VOLUME="$APP_NAME $VERSION"

# Fenêtre soignée : un fond avec une flèche, l'app à gauche, Applications à droite. Si l'une des étapes
# échoue (Finder injoignable sur une machine sans écran, par exemple), l'image disque reste simple.
styled_dmg() {
  local rw="$BUILD_DIR/dmg-travail.dmg" mount=""
  rm -f "$rw"
  swift Resources/dmg-background.swift "$STAGING/.background" || return 1
  hdiutil create -volname "$VOLUME" -srcfolder "$STAGING" -ov -format UDRW -fs HFS+ "$rw" >/dev/null || return 1
  mount="$(hdiutil attach "$rw" -readwrite -noverify -noautoopen | sed -n 's|^.*\(/Volumes/.*\)$|\1|p' | tail -n 1)"
  [ -n "$mount" ] || return 1
  # Les positions sont celles du dessin : voir Resources/dmg-background.swift.
  if ! osascript >/dev/null <<APPLESCRIPT
tell application "Finder"
  tell disk "$(basename "$mount")"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 860, 548}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 128
    set text size of viewOptions to 13
    set background picture of viewOptions to file ".background:fond.png"
    set position of item "$APP_NAME.app" of container window to {170, 190}
    set position of item "Applications" of container window to {490, 190}
    update without registering applications
    delay 1
    -- Le Finder n'enregistre la taille de la fenêtre qu'à sa fermeture : on la ferme, on la rouvre
    -- et on redonne la taille, sinon elle se rouvre plus grande que le fond.
    close
    open
    delay 1
    set the bounds of container window to {200, 120, 860, 548}
    delay 2
    close
  end tell
end tell
APPLESCRIPT
  then
    hdiutil detach "$mount" -quiet -force || true
    rm -f "$rw"
    return 1
  fi
  sync
  hdiutil detach "$mount" -quiet || hdiutil detach "$mount" -quiet -force || return 1
  hdiutil convert "$rw" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG" >/dev/null || return 1
  rm -f "$rw"
}

if ! styled_dmg; then
  echo "⚠️  Mise en page de la fenêtre impossible ici : image disque simple."
  rm -rf "$STAGING/.background" "$BUILD_DIR/dmg-travail.dmg" "$DMG"
  hdiutil create -volname "$VOLUME" -srcfolder "$STAGING" -ov -format UDZO "$DMG" >/dev/null
fi
rm -rf "$STAGING"

if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
  if [ -n "${NOTARY_PROFILE:-}" ]; then
    echo "▸ Validation par Apple (quelques minutes)…"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
    echo "✅ Version validée par Apple : elle s'ouvre normalement sur tous les Mac."
  else
    echo "⚠️  Signée mais pas validée par Apple (NOTARY_PROFILE absent) : macOS affichera un avertissement."
  fi
else
  echo "⚠️  Signature locale : chez tes collègues, macOS bloquera l'app au premier lancement"
  echo "    (clic droit sur l'app › Ouvrir, ou Réglages Système › Confidentialité et sécurité › « Ouvrir quand même »)."
fi

# Fichier lu par « Rechercher une mise à jour… ».
cat > "$BUILD_DIR/version.json" <<JSON
{
  "version": "$VERSION",
  "url": "${DOWNLOAD_URL:-}",
  "notes": ""
}
JSON

echo "✅ $DMG"
echo "   $BUILD_DIR/version.json (à déposer à l'adresse de mise à jour, après avoir rempli « url » et « notes »)"
