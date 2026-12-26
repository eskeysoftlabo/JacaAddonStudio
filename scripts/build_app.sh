#!/bin/bash
# Builds "dist/JACA Addon Studio.app".
#   scripts/build_app.sh             release build
#   scripts/build_app.sh --debug     debug build, which can run against scripts/mock_bnet.py
# SIGN_IDENTITY picks a code signing identity; the default is an ad-hoc signature.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG=release; APP="dist/JACA Addon Studio.app"
if [[ "${1:-}" == "--debug" ]]; then CONFIG=debug; APP=".build/debug-app/JACA Addon Studio TEST.app"; fi
KEY=Resources/bnet-client.key
if [[ ! -s "$KEY" ]]; then
    # The script that makes the key is kept out of the repository, like the key itself.
    [[ -f scripts/extract_client_key.py && -f ESOAddOnUploader.exe ]] || { echo "error: $KEY is missing; put the API client key there" >&2; exit 1; }
    /usr/bin/python3 -I scripts/extract_client_key.py ESOAddOnUploader.exe "$KEY"
fi

if [[ ! -s Resources/AppIcon.icns || icon.png -nt Resources/AppIcon.icns ]]; then
    TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
    mkdir "$TMP/AppIcon.iconset"
    /usr/bin/swift scripts/make_icon.swift icon.png "$TMP/full.png" 256 0 1024
    /usr/bin/swift scripts/make_icon.swift icon.png "$TMP/small.png" 368 60 800     # closer, for the tiny sizes
    for size in 16 32 128 256 512; do
        for scale in 1 2; do
            pixels=$((size * scale)); from=full; [[ $pixels -le 32 ]] && from=small
            suffix=""; [[ $scale == 2 ]] && suffix="@2x"
            sips -z $pixels $pixels "$TMP/$from.png" --out "$TMP/AppIcon.iconset/icon_${size}x${size}$suffix.png" >/dev/null
        done
    done
    iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns
fi

swift build -c "$CONFIG" --product JacaAddonStudio
BIN=$(swift build -c "$CONFIG" --show-bin-path)
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/JacaAddonStudio" "$APP/Contents/MacOS/"
cp Resources/AppIcon.icns Resources/Castle.png "$KEY" "$APP/Contents/Resources/"
cp Resources/Info.plist "$APP/Contents/"
if [[ $CONFIG == debug ]]; then          # its own name and settings, so it is never taken for the real app
    plutil -replace CFBundleIdentifier -string net.eskeysoft.JacaAddonStudio.test "$APP/Contents/Info.plist"
    plutil -replace CFBundleName -string "JACA Addon Studio TEST" "$APP/Contents/Info.plist"
fi
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" "$APP"
echo "built: $APP"
