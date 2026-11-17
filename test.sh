#!/usr/bin/env bash
# Lance les tests de Cliché :  ./test.sh
set -eo pipefail
cd "$(dirname "$0")"

# Avec les seuls outils en ligne de commande (sans Xcode complet), Swift ne trouve pas
# tout seul le framework « Testing » : on lui indique où il est rangé.
DEV="$(xcode-select -p)/Library/Developer"
if [ -d "$DEV/Frameworks/Testing.framework" ]; then
  swift test \
    -Xswiftc -F -Xswiftc "$DEV/Frameworks" \
    -Xlinker -F -Xlinker "$DEV/Frameworks" \
    -Xlinker -rpath -Xlinker "$DEV/Frameworks" \
    -Xlinker -rpath -Xlinker "$DEV/usr/lib" \
    "$@"
else
  swift test "$@"
fi
