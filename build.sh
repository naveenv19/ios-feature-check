#!/bin/bash
# build.sh phone: an unsigned FeatureCheck.ipa. build.sh simulator: an app for the simulator.
set -euo pipefail
cd "$(dirname "$0")"
case "$1" in
  phone) sdk=iphoneos; target=arm64-apple-ios17.0 ;;
  simulator) sdk=iphonesimulator; target=$(uname -m)-apple-ios17.0-simulator ;;
esac
app="build/$1/Payload/FeatureCheck.app"
rm -rf "build/$1"; mkdir -p "$app"
cp Info.plist "$app/"
[ "$1" = phone ] || plutil -replace CFBundleSupportedPlatforms -json '["iPhoneSimulator"]' "$app/Info.plist"
xcrun --sdk $sdk swiftc -swift-version 5 -parse-as-library -O -module-name FeatureCheck -target $target Sources/*.swift -o "$app/FeatureCheck"
printf 'APPL????' > "$app/PkgInfo"
codesign --force --sign - "$app"
if [ "$1" = phone ]; then (cd build/phone && zip -qry ../../FeatureCheck.ipa Payload); fi
