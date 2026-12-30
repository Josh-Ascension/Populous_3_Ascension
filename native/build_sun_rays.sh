#!/usr/bin/env bash
# Build the traced sun shadows (native/sun_rays/, docs/ascension/ray_tracing.md): a
# small Mac library, one for debug and release alike. Needs the Xcode command line
# tools and the project's Godot, which writes out the header it is built against.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
[ "$(uname)" = Darwin ] || { echo "Mac only"; exit 1; }
GODOT="${GODOT:-$(tools/godot_bin.sh)}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
(cd "$TMP" && "$GODOT" --headless --dump-gdextension-interface >/dev/null 2>&1)
[ -s "$TMP/gdextension_interface.h" ] || { echo "FAILED: $GODOT wrote no gdextension_interface.h"; exit 1; }
mkdir -p native/bin
OUT=native/bin/libsun_rays.macos.arm64.dylib
clang++ -std=c++17 -O2 -fobjc-arc -fvisibility=hidden -Wall -arch arm64 -mmacosx-version-min=12.0 \
	-dynamiclib -install_name "@rpath/$(basename "$OUT")" -I"$TMP" \
	native/sun_rays/sun_rays.mm -framework Foundation -framework Metal -o "$OUT"
codesign -s - -f "$OUT" 2>/dev/null || true
echo "OK: $OUT ($(wc -c < "$OUT" | tr -d ' ') bytes)"
