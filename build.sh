#!/bin/bash
# ./build.sh          build build/My Phone.app
# ./build.sh install  build, copy to /Applications and open it (extra options go to the app)
# ./build.sh share    build, and make build/My Phone.zip to send to someone
# Needs a Mac with Apple silicon and Homebrew. Installs scrcpy and adb if they're missing.
set -euo pipefail
cd "$(dirname "$0")"
APP="build/My Phone.app"
RES="$APP/Contents/Resources"
DEST="/Applications/My Phone.app"

command -v brew >/dev/null || { echo "Install Homebrew first: https://brew.sh"; exit 1; }
xcode-select -p >/dev/null 2>&1 || { echo "Install Apple's command line tools first: xcode-select --install"; exit 1; }
[ -e "$(brew --prefix)/bin/scrcpy" ] || brew install scrcpy
[ -e "$(brew --prefix)/bin/adb" ] || brew install --cask android-platform-tools

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$RES/icons" build/icon.iconset
cp mac/Info.plist "$APP/Contents/"

cp phone/phone.jar phone/share.apk "$RES/" # built by phone/helper/build.sh and phone/app/build.sh

swiftc tools/icon.swift -o build/icon
build/icon build
iconutil -c icns build/icon.iconset -o "$RES/icon.icns"
cp build/icon.iconset/icon_256x256.png "$RES/icons/scrcpy.png"
cp "$(brew --prefix scrcpy)/share/icons/hicolor/256x256/apps/disconnected.png" "$RES/icons/"

clang -O2 -mmacosx-version-min=14.0 -dynamiclib -fobjc-arc -I"$(brew --prefix sdl3)/include" -framework AppKit -framework QuartzCore mac/InScrcpy/*.m -o "$RES/scroll.dylib"
swiftc -O -target arm64-apple-macos14.0 mac/*/*.swift -o "$APP/Contents/MacOS/MyPhone"
tools/sign.sh "$RES/scroll.dylib"
tools/sign.sh "$APP"

if [ "${1:-}" = share ]; then
  mkdir "build/My Phone"
  ditto "$APP" "build/My Phone/My Phone.app"
  grep -v "^!\[" README.md | cat -s > "build/My Phone/Read me first.txt" # without the pictures
  cp LICENSE "build/My Phone/License.txt"
  ditto -c -k --norsrc --keepParent "build/My Phone" "build/My Phone.zip"
  rm -r "build/My Phone"
fi

if [ "${1:-}" = install ]; then
  pkill -x MyPhone || true
  pkill -x 'scrcpy|My Phone' || true # the phone window
  for i in {1..30}; do
    pgrep -x 'MyPhone|scrcpy|My Phone' >/dev/null || break
    [ $i -lt 30 ] || pkill -9 -x 'MyPhone|scrcpy|My Phone' || true # stuck
    sleep 0.5
  done
  # Delete first: overwriting a signed file in place makes macOS kill the app.
  rm -rf "$DEST"
  ditto "$APP" "$DEST"
  shift
  open "$DEST" --args "$@"
fi
