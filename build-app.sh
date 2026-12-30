#!/bin/bash
# Builds "build/PS5 Gallery.app" for Apple silicon and Intel, and PS5-Gallery-macOS.zip.
# Needs Helpers/ffmpeg (tools/build-ffmpeg.sh). EXTRA="-Xswiftc -DDRIVE" makes the one the window test uses.
set -euo pipefail; cd "$(dirname "$0")"
out=${OUT:-build}; app="$out/PS5 Gallery.app"; c="$app/Contents"
for a in ${ARCHS:-arm64 x86_64}; do
  swift build -c release --product PS5Gallery --triple "$a-apple-macosx15.0" --scratch-path ".build/$a${EXTRA:+-extra}" ${EXTRA:-} 2>&1 | grep -E "error|complete" &
done; wait
rm -rf "$app"; mkdir -p "$c/MacOS" "$c/Helpers" "$c/Resources"
bins=(); for a in ${ARCHS:-arm64 x86_64}; do bins+=(".build/$a${EXTRA:+-extra}/$a-apple-macosx/release/PS5Gallery"); done
lipo -create "${bins[@]}" -output "$c/MacOS/PS5Gallery"
[ -f "$out/AppIcon.icns" ] || { swift tools/icon.swift "$out/AppIcon.iconset"; iconutil -c icns "$out/AppIcon.iconset" -o "$out/AppIcon.icns"; }
cp Helpers/ffmpeg "$c/Helpers/"; cp Resources/Info.plist "$c/"; cp "$out/AppIcon.icns" "$c/Resources/"
cp LICENSE THIRD_PARTY_NOTICES.md licenses/{jxrlib-BSD,LGPL-2.1}.txt "$c/Resources/"
codesign --force --sign - "$c/Helpers/ffmpeg"; codesign --force --sign - "$app"; codesign --verify --strict "$app"
(cd "$out" && rm -f PS5-Gallery-macOS.zip && ditto -c -k --keepParent "PS5 Gallery.app" PS5-Gallery-macOS.zip)
lipo -archs "$c/MacOS/PS5Gallery"; du -sh "$app" | cut -f1
