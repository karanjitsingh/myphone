#!/bin/bash
# Rebuilds share.apk, the "Send to Mac" item in the phone's Share menu. Install it with: adb install -r phone/share.apk
# Usage: JAVA_HOME=/path/to/jdk R8=/path/to/r8.jar phone/share/build.sh
set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d)
key=share.keystore # not in git; updates must be signed with the same one
[ -e $key ] || "$JAVA_HOME/bin/keytool" -genkeypair -keystore $key -storepass myphone -alias share -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=My Phone"
mkdir "$out/stubs" "$out/app"
"$JAVA_HOME/bin/javac" --release 11 -nowarn -d "$out/stubs" $(find stubs -name '*.java')
"$JAVA_HOME/bin/javac" --release 11 -nowarn -cp "$out/stubs" -d "$out/app" src/*.java
"$JAVA_HOME/bin/java" -cp "$R8" com.android.tools.r8.D8 --release --min-api 30 --classpath "$out/stubs" --output "$out" $(find "$out/app" -name '*.class')
swiftc ../../icon.swift -o "$out/icon"
mkdir "$out/icon.iconset"
"$out/icon" "$out"
python3 package.py "$out/classes.dex" "$out/icon.iconset/icon_256x256.png" "$out/share.apk"
"$JAVA_HOME/bin/jarsigner" -keystore $key -storepass myphone -digestalg SHA-256 -sigalg SHA256withRSA "$out/share.apk" share >/dev/null
cp "$out/share.apk" ../share.apk
rm -r "$out"
