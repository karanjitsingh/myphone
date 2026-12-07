#!/bin/bash
# Rebuilds phone/phone.jar. Only needed after changing the Java files here.
# Usage: JAVA_HOME=/path/to/jdk R8=/path/to/r8.jar phone/helper/build.sh
set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d)
"$JAVA_HOME/bin/javac" --release 11 -d "$out" *.java
"$JAVA_HOME/bin/java" -cp "$R8" com.android.tools.r8.D8 --release --min-api 30 --output ../phone.jar "$out"/*.class
rm -r "$out"
