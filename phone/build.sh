#!/bin/bash
# Rebuilds icon.jar. Only needed after changing AppIcon.java.
# Usage: JAVA_HOME=/path/to/jdk R8=/path/to/r8.jar phone/build.sh
set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d)
"$JAVA_HOME/bin/javac" --release 11 -d "$out" AppIcon.java
"$JAVA_HOME/bin/java" -cp "$R8" com.android.tools.r8.D8 --release --min-api 30 --output icon.jar "$out/AppIcon.class"
rm -r "$out"
