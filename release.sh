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
hdiutil create -volname "$APP_NAME $VERSION" -srcfolder "$STAGING" -ov -format UDZO "$DMG" >/dev/null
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
