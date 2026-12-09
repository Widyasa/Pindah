#!/bin/sh
set -eu
cd "$(dirname "$0")"

app="build/Pindah.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/Pindah.iconset
cp Info.plist "$app/Contents/Info.plist"

for size in 16 32 128 256 512; do
    sips -z "$size" "$size" assets/Pindah.png --out "build/Pindah.iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" assets/Pindah.png --out "build/Pindah.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns build/Pindah.iconset -o "$app/Contents/Resources/Pindah.icns"

for arch in arm64 x86_64; do
    xcrun swiftc -O -warnings-as-errors -target "$arch-apple-macos13.0" main.swift CutAppearance.swift -o "build/Pindah-$arch"
done
xcrun lipo -create build/Pindah-arm64 build/Pindah-x86_64 -output "$app/Contents/MacOS/Pindah"
codesign --force --sign - "$app"
"$app/Contents/MacOS/Pindah" --self-test

if [ "${1:-}" = "--dmg" ]; then
    version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
    staging=$(mktemp -d "build/dmg.XXXXXX")
    trap 'rm -r "$staging"' EXIT
    ditto "$app" "$staging/Pindah.app"
    ln -s /Applications "$staging/Applications"
    hdiutil create -ov -format UDZO -volname Pindah -srcfolder "$staging" "build/Pindah-$version.dmg"
fi
