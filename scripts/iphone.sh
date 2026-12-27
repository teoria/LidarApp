#!/bin/sh
# Compila, assina e instala no iPhone ligado ao Mac. Uso: TIME=<id do time Apple> scripts/iphone.sh <UDID>
# O UDID aparece em: xcrun devicectl list devices, ou no Finder.
cd "$(dirname "$0")/.." || exit 1
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
: "${TIME:?defina TIME}" "${1:?informe o UDID}"
xcodebuild -project LidarApp.xcodeproj -scheme LidarApp -configuration Debug -destination "id=$1" -derivedDataPath .build/dd \
  DEVELOPMENT_TEAM="$TIME" -allowProvisioningUpdates -allowProvisioningDeviceRegistration -quiet build || exit 1
[ -n "$SO_COMPILAR" ] || xcrun devicectl device install app --device "$1" .build/dd/Build/Products/Debug-iphoneos/LidarApp.app
