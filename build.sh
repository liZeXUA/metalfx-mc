#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
MC_DIR="${MC_DIR:-$(cd "$ROOT_DIR/../.minecraft" && pwd)}"
VERSION_NAME="${VERSION_NAME:-26.4.1-Fabric}"
VERSION_DIR="$MC_DIR/versions/$VERSION_NAME"
BUILD_DIR="$ROOT_DIR/build"
CLASSES_DIR="$BUILD_DIR/classes"
NATIVES_DIR="$BUILD_DIR/natives"
MOD_JAR="$BUILD_DIR/metalfx-mc-0.1.0+mc26.4.1.jar"

if [[ -z "${JDK_HOME:-}" ]]; then
  if [[ -d "/opt/homebrew/Cellar/openjdk/27.0.1.1/libexec/openjdk.jdk/Contents/Home" ]]; then
    JDK_HOME="/opt/homebrew/Cellar/openjdk/27.0.1.1/libexec/openjdk.jdk/Contents/Home"
  elif [[ -n "${JAVA_HOME:-}" ]]; then
    JDK_HOME="$JAVA_HOME"
  else
    JDK_HOME="$(/usr/libexec/java_home -v 25+ 2>/dev/null || /usr/libexec/java_home)"
  fi
fi

JAVAC="$JDK_HOME/bin/javac"
JAR_BIN="$JDK_HOME/bin/jar"

echo "==> Using JDK: $JDK_HOME"
echo "==> Using MC_DIR: $MC_DIR ($VERSION_NAME)"

echo "==> [1/4] Building native MetalFX bridge (libmetalfx_mc.dylib)..."
mkdir -p "$NATIVES_DIR" "$CLASSES_DIR"
clang++ -std=c++20 -O2 -fobjc-arc -shared -Wall -Wno-unused-parameter \
  -I"$JDK_HOME/include" -I"$JDK_HOME/include/darwin" \
  -framework Foundation -framework Metal -framework MetalFX -framework QuartzCore -framework CoreGraphics -framework ImageIO -framework UniformTypeIdentifiers \
  "$ROOT_DIR/native/metalfx_bridge.mm" \
  -o "$NATIVES_DIR/libmetalfx_mc.dylib"

echo "==> [2/4] Assembling compile classpath from .minecraft..."
CP="$VERSION_DIR/$VERSION_NAME.jar"
while IFS= read -r jar_file; do
  CP="$CP:$jar_file"
done < <(find "$MC_DIR/libraries" -name "*.jar" | sort)

echo "==> [3/4] Compiling Fabric mod Java sources..."
rm -rf "$CLASSES_DIR" && mkdir -p "$CLASSES_DIR"
find "$ROOT_DIR/src/main/java" -name "*.java" > "$BUILD_DIR/sources.list"
"$JAVAC" --release 25 -encoding UTF-8 -cp "$CP" -d "$CLASSES_DIR" @"$BUILD_DIR/sources.list"

echo "==> [4/4] Packaging JAR and installing to mods folder..."
cp -r "$ROOT_DIR/src/main/resources/"* "$CLASSES_DIR/"
mkdir -p "$CLASSES_DIR/natives/macos-arm64"
cp "$NATIVES_DIR/libmetalfx_mc.dylib" "$CLASSES_DIR/natives/macos-arm64/libmetalfx_mc.dylib"

"$JAR_BIN" cf "$MOD_JAR" -C "$CLASSES_DIR" .
if [[ -d "$VERSION_DIR/mods" ]]; then
  cp "$MOD_JAR" "$VERSION_DIR/mods/metalfx-mc-0.1.0+mc26.4.1.jar"
  echo "==> SUCCESS: Installed $VERSION_DIR/mods/metalfx-mc-0.1.0+mc26.4.1.jar"
else
  echo "==> SUCCESS: Built $MOD_JAR"
fi
ls -lh "$MOD_JAR"
