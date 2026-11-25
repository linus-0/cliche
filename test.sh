#!/usr/bin/env bash
# Lance les tests de Cliché :  ./test.sh
set -eo pipefail
cd "$(dirname "$0")"

# Avec les seuls outils en ligne de commande (sans Xcode complet), Swift ne trouve pas
# tout seul le framework « Testing » : on lui indique où il est rangé.
DEV="$(xcode-select -p)/Library/Developer"
if [ -d "$DEV/Frameworks/Testing.framework" ]; then
  # Certaines versions de ces outils livrent « _Testing_Foundation » sans son module :
  # « import Foundation » + « import Testing » échoue alors à la compilation.
  # Les tests n'en ont pas besoin : on demande à Swift de ne pas le charger.
  EXTRA=()
  if [ ! -d "$DEV/Frameworks/_Testing_Foundation.framework/Modules" ]; then
    EXTRA=(-Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays)
  fi
  swift test \
    "${EXTRA[@]}" \
    -Xswiftc -F -Xswiftc "$DEV/Frameworks" \
    -Xlinker -F -Xlinker "$DEV/Frameworks" \
    -Xlinker -rpath -Xlinker "$DEV/Frameworks" \
    -Xlinker -rpath -Xlinker "$DEV/usr/lib" \
    "$@"
else
  swift test "$@"
fi
