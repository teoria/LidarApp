#!/bin/sh
# Confere os tipos do app sem Xcode, contra o ARKit e o RoomPlan do SDK do macOS (Mac Catalyst).
# Não substitui a compilação para iOS: não gera binário nem confere recursos e assinatura.
set -e
cd "$(dirname "$0")/.."
SDK=$(xcrun --show-sdk-path)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
FLAGS="-target arm64-apple-ios18.0-macabi -sdk $SDK -Fsystem $SDK/System/iOSSupport/System/Library/Frameworks -D DEBUG"
swiftc $FLAGS -swift-version 6 -emit-module -module-name LidarCore -o "$OUT/LidarCore.swiftmodule" LidarKit/Sources/LidarCore/*.swift
swiftc $FLAGS -swift-version 5 -typecheck -parse-as-library -I "$OUT" App/*.swift
echo "tipos ok"
