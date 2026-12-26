#!/bin/sh
# Compila para o Simulador, instala e abre. Uso: scripts/simulador.sh [aparelho]
cd "$(dirname "$0")/.." || exit 1
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
D="${1:-booted}"; OUT="$PWD/.build/xc"
xcodebuild -target LidarApp -configuration Debug -sdk iphonesimulator -arch arm64 SYMROOT="$OUT" OBJROOT="$OUT/obj" -quiet build || exit 1
xcrun simctl install "$D" "$OUT/Debug-iphonesimulator/LidarApp.app" && xcrun simctl launch --terminate-running-process "$D" com.teoria.lidarapp
