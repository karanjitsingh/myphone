#!/bin/bash
# ./build.sh          build build/My Phone.app
# ./build.sh install  build, copy to /Applications and open it (extra options go to the app)
# Needs: brew install scrcpy && brew install --cask android-platform-tools
set -euo pipefail
cd "$(dirname "$0")"
APP="build/My Phone.app"
RES="$APP/Contents/Resources"
DEST="/Applications/My Phone.app"

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$RES/icons" build/icon.iconset
cp Info.plist "$APP/Contents/"

cp phone/icon.jar "$RES/" # built from phone/AppIcon.java by phone/build.sh

swiftc icon.swift -o build/icon
build/icon build
iconutil -c icns build/icon.iconset -o "$RES/icon.icns"
cp build/icon.iconset/icon_256x256.png "$RES/icons/scrcpy.png"
cp "$(brew --prefix scrcpy)/share/icons/hicolor/256x256/apps/disconnected.png" "$RES/icons/"

clang -O2 -dynamiclib -fobjc-arc -I"$(brew --prefix sdl3)/include" -framework AppKit src/scroll.m -o "$RES/scroll.dylib"
swiftc -O src/*.swift -o "$APP/Contents/MacOS/MyPhone"
codesign --force --sign - "$RES/scroll.dylib"
codesign --force --sign - "$APP"

if [ "${1:-}" = install ]; then
  pkill -x MyPhone || true
  pkill -x scrcpy || true
  while pgrep -x 'MyPhone|scrcpy' >/dev/null; do sleep 0.5; done
  # Delete first: overwriting a signed file in place makes macOS kill the app.
  rm -rf "$DEST"
  ditto "$APP" "$DEST"
  shift
  open "$DEST" --args "$@"
fi
