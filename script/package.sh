#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
VIDISTUDIO_CONFIGURATION=Release ./script/build_and_run.sh --build-only
mkdir -p dist
APP="$PWD/build/DerivedData.noindex/Build/Products/Release/VidiStudio.app"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" dist/VidiStudio-macOS-arm64.zip
python3 script/youtube_release.py --verify dist/VidiStudio-macOS-arm64.zip
STAGE="$(mktemp -d "$PWD/build/dmg-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
/usr/bin/ditto "$APP" "$STAGE/VidiStudio.app"
ln -s /Applications "$STAGE/Applications"
cp README.md "$STAGE/Read Me.md"
hdiutil create -volname VidiStudio -srcfolder "$STAGE" -ov -format UDZO dist/VidiStudio-macOS-arm64.dmg
# Read the final image back independently of the ZIP and build directory.
IMAGE_MOUNT="$(mktemp -d "$PWD/build/dmg-check.XXXXXX")"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$IMAGE_MOUNT" dist/VidiStudio-macOS-arm64.dmg
trap 'hdiutil detach "$IMAGE_MOUNT"; rmdir "$IMAGE_MOUNT"; rm -rf "$STAGE"' EXIT
python3 script/youtube_release.py --verify "$IMAGE_MOUNT/VidiStudio.app/Contents/Resources/youtube-config.json"
printf 'Created local-install ZIP and DMG in %s/dist\n' "$PWD"
