#!/bin/sh
# Testes do pacote no Mac. Sem Xcode, aponta para o Swift Testing das ferramentas de linha de comando.
cd "$(dirname "$0")/../LidarKit" || exit 1
if xcodebuild -version >/dev/null 2>&1; then exec swift test "$@"; fi
D=$(xcode-select -p)/Library/Developer
exec swift test -Xswiftc -F -Xswiftc "$D/Frameworks" \
  -Xlinker -rpath -Xlinker "$D/Frameworks" -Xlinker -rpath -Xlinker "$D/usr/lib" "$@"
