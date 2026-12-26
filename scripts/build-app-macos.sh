#!/bin/bash
# Build the game-free macOS app that sets up, launches and updates the game (src/app).
# Pass --arch arm64 or --arch x86_64 to choose explicitly.
# Never analyzes or builds a dump. Needs the Xcode Command Line Tools and Python 3.11+;
# pass --development for a local prototype from a dirty checkout (release workflows must not).
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
DEVELOPMENT=()
ARCH="$(uname -m)"
while [ "$#" -gt 0 ]; do
    case "$1" in
        --development) DEVELOPMENT=(--development); shift ;;
        --arch) [ "$#" -ge 2 ] || { echo "--arch needs arm64 or x86_64" >&2; exit 1; }; ARCH="$2"; shift 2 ;;
        --arch=*) ARCH="${1#*=}"; shift ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
done
case "$ARCH" in
    arm64|x86_64) ;;
    *) echo "Unsupported macOS architecture: $ARCH (use arm64 or x86_64)" >&2; exit 1 ;;
esac
PLATFORM="macos-$ARCH"
TARGET="$ARCH-apple-macos11.0"
VERSION=$(sed -n 's/^project(defjam_recomp VERSION \([0-9.]*\).*/\1/p' CMakeLists.txt)
OUT="$ROOT/build/app-$PLATFORM"
rm -rf "$OUT"
mkdir -p "$OUT"
# Python 3.11 or newer (the system's python3 is older): $PYTHON, or the first one found.
if [ -z "${PYTHON:-}" ]; then
    for candidate in python3.14 python3.13 python3.12 python3.11 python3; do
        if command -v "$candidate" > /dev/null && "$candidate" -c 'import sys; sys.exit(sys.version_info < (3, 11))'; then
            PYTHON="$candidate"; break
        fi
    done
fi
[ -n "${PYTHON:-}" ] || { echo "Python 3.11 or newer is required" >&2; exit 1; }

# 1. The launcher app that setup copies next to the game.
LAUNCHER="$OUT/launcher/Def Jam Recompiled.app"
mkdir -p "$LAUNCHER/Contents/MacOS" "$LAUNCHER/Contents/Resources"
sed "s/@VERSION@/$VERSION/g" setup/macos/Launcher/Info.plist > "$LAUNCHER/Contents/Info.plist"
cp branding/icon/macos/defjam.icns "$LAUNCHER/Contents/Resources/defjam.icns"
swiftc -O -target "$TARGET" setup/macos/Launcher/main.swift -o "$LAUNCHER/Contents/MacOS/DefJamLauncher"
codesign --force --sign - "$LAUNCHER"

# 2. The payload: source, Python, CMake, Ninja, the runtime libraries and that launcher.
"$PYTHON" scripts/package-setup.py --platform "$PLATFORM" --launcher "$LAUNCHER" \
    --output "$OUT/setup-payload.zip" "${DEVELOPMENT[@]+"${DEVELOPMENT[@]}"}"

# 3. The app (src/app): built with the payload's own CMake, Ninja, SDL3 and Dear ImGui source and
# nothing else on this computer, then bundled with that payload, whose SDL3 it uses.
PAYLOAD="$OUT/app-payload"
ditto -x -k "$OUT/setup-payload.zip" "$PAYLOAD"
IMGUI=$(cd "$PAYLOAD/source" && ls -d setup-deps/imgui/imgui-*)
"$PAYLOAD/tools/bin/cmake" -S "$ROOT" -B "$OUT/app-build" -G Ninja -DCMAKE_MAKE_PROGRAM="$PAYLOAD/tools/bin/ninja" \
    -DCMAKE_BUILD_TYPE=Release -DDEFJAM_BUILD_GAME=OFF -DCMAKE_PREFIX_PATH="$PAYLOAD/deps" \
    -DCMAKE_FIND_USE_CMAKE_SYSTEM_PATH=OFF -DVulkan_LIBRARY="$PAYLOAD/deps/lib/libMoltenVK.dylib" \
    -DVulkan_INCLUDE_DIR="$PAYLOAD/deps/include" -DCMAKE_OSX_ARCHITECTURES="$ARCH" -DCMAKE_OSX_DEPLOYMENT_TARGET=11.0 \
    -DFETCHCONTENT_SOURCE_DIR_IMGUI="$PAYLOAD/source/$IMGUI" > "$OUT/app-configure.log"
"$PAYLOAD/tools/bin/cmake" --build "$OUT/app-build" --target defjam_app
"$PYTHON" scripts/package-app.py --program "$OUT/app-build/defjam_app" --payload "$PAYLOAD" --out "$OUT/app" \
    --zip "$OUT/DefJamRecompiled.zip"

# 4. Inventory, checksum and provenance of the app release asset.
"$PYTHON" scripts/check-setup-assets.py --payload "$OUT/setup-payload.zip" \
    --app "$OUT/DefJamRecompiled.zip" --output-dir "$OUT/setup-assets" "${DEVELOPMENT[@]+"${DEVELOPMENT[@]}"}"
echo "Built $OUT/setup-assets"
