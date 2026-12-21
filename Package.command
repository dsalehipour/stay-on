#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
name="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' Assets/Info.plist)"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Assets/Info.plist)"
dest="${1:-$PWD/Packages}"
mkdir -p "$dest"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/StayOnHelper.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
app="$tmp/$name.app"
contents="$app/Contents"
iconset="$tmp/AppIcon.iconset"
mkdir -p "$contents"/{Helpers,MacOS,Resources} "$iconset"
cp Assets/Info.plist "$contents/"
if [[ -n "${STAY_ON_RELEASE_TAG:-}" ]]; then
    plutil -insert StayOnReleaseTag -string "$STAY_ON_RELEASE_TAG" "$contents/Info.plist"
fi
cp Assets/Defaults.plist "$contents/Resources/"
plutil -lint "$contents/Info.plist" "$contents/Resources/Defaults.plist"
echo "Building the app icon..."
for point in 16 32 128 256 512; do
    for scale in 1 2; do
        size=$((point*scale)); suffix=""
        if [ "$scale" = 2 ]; then suffix="@2x"; fi
        sips -s format png -z "$size" "$size" Assets/AppIcon.png --out "$iconset/icon_${point}x${point}${suffix}.png" >/dev/null
    done
done
iconutil -c icns "$iconset" -o "$contents/Resources/AppIcon.icns"
echo "Building the universal helper..."
xcrun clang -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 -Wall -Werror -fobjc-arc -O2 Source/StayOnHelper.m -o "$contents/Helpers/StayOnHelper" -framework IOKit -framework CoreGraphics -framework Foundation -lsqlite3
for cpu in arm64 x86_64; do
    echo "Building the menu app for $cpu..."
    xcrun swiftc -swift-version 5 -target "$cpu-apple-macosx14.0" -O -parse-as-library -module-name StayOn Source/*.swift -o "$tmp/App-$cpu"
done
lipo -create "$tmp/App-arm64" "$tmp/App-x86_64" -output "$contents/MacOS/$name"
for file in "$contents/Helpers/StayOnHelper" "$contents/MacOS/$name"; do
    lipo "$file" -verify_arch arm64 x86_64
done
identity="${SIGNING_IDENTITY:--}"
codesign --force --sign "$identity" --options runtime --identifier local.stayon.helper "$contents/Helpers/StayOnHelper"
codesign --force --sign "$identity" --options runtime "$app"
codesign --verify --deep --strict --verbose=2 "$app"
output="$dest/$name $version.zip"
if [ -e "$output" ] || [ -e "$dest/$name.app" ]; then
    dest="$dest/$(date +%Y%m%d-%H%M%S)"
    mkdir "$dest"
    output="$dest/$name $version.zip"
fi
ditto -c -k --keepParent --norsrc "$app" "$output"
ditto -x -k "$output" "$dest"
codesign --verify --deep --strict "$dest/$name.app"
echo "Ready in $dest"
echo "  $name.app"
echo "  $name $version.zip"
