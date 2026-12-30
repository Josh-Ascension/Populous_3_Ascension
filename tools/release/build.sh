#!/usr/bin/env bash
# Build a TESTER build end to end (docs/release/README.md 3.4):
#
#   tools/release/build.sh mac --ffmpeg DIR --innoextract DIR [--out DIR]
#   tools/release/build.sh mac --converter DIR [--out DIR]    (an earlier package's)
#   tools/release/build.sh win --converter DIR [--out DIR]
#   tools/release/build.sh linux --converter DIR [--out DIR]      (x86_64)
#
# 1. Stage HEAD with `git archive` (committed files only; no gamedata/,
#    gamefiles/, docs/ or authoring folders), so the export never sees the
#    checkout's symlinks, untracked files or the original game, and never
#    writes .import/.uid churn into it.
# 2. Export the platform's "(tester)" preset from the stage, with Godot's
#    window open, to pre-build the shaders.
# 3. Pack our own assets RAW into a stored ascension_data.zip (the game reads
#    them with GLTFDocument/Image.load_from_file/FileAccess, which an exported
#    PCK cannot serve; DataMount.mount_own_assets mounts this zip).
# 4. The converter. mac: freeze it here (freeze_converter.sh) into
#    Contents/Resources/converter (codesign cannot seal PyInstaller's layout
#    under Contents/MacOS; SetupModel.converter_command looks in Resources).
#    win: PyInstaller cannot cross-build, so --converter names a convert_all/
#    folder frozen ON WINDOWS (tools/release/freeze_converter.sh there, or the
#    windows-converter CI job); it goes in converter/ beside the .exe.
#    linux: the same, frozen on Linux; .github/workflows/linux-build.yml makes
#    it and runs this script on the same runner.
#    ffmpeg: the minimal LGPL build (build_ffmpeg.sh; CI artifacts ffmpeg-macos /
#    ffmpeg-windows) in converter/ffmpeg/. mac takes it as --ffmpeg; the
#    Windows converter artifact already holds it. Without it a tester's
#    conversion skips the drone music and the FMV, so the build refuses.
#    innoextract: Setup's GOG-installer route (tools/convert_all.py
#    unpack_installer) in converter/innoextract/ (get_innoextract.sh: the
#    official 1.9 build on win/linux, inside their converter artifacts; on mac
#    built from source for macOS 11 and passed as --innoextract). Required.
#    native: the route planner's release library (native/README.md) goes
#    beside the executable (mac: Contents/Frameworks), where Godot's loader
#    finds it when the PCK cannot serve it. --native DIR, default native/bin/.
#    (Loading it there: D. Can Celasun's Linux build, PR #1 on the public repo.)
# 5. mac: ad-hoc sign and check. Then zip (linux: .tar.gz, which keeps the
#    executable bits whatever unpacks it).
# 6. List the PCK and FAIL if anything derived from the original game is in it
#    (the one sanctioned exception: release/level_variants.json, step 1).
#
# Needs: Godot 4.8 with the platform's export template installed, python3
# (mac: with pyinstaller/pefile/capstone/Pillow). Outputs are never committed.
set -euo pipefail

PLATFORM="${1:-}"; shift || true
case "$PLATFORM" in
	mac) PRESET="macOS (tester)"; SUFFIX="macos" ;;
	win) PRESET="Windows (tester)"; SUFFIX="windows" ;;
	linux) PRESET="Linux (tester)"; SUFFIX="linux" ;;
	*) echo "usage: $0 mac|win|linux [--converter DIR] [--ffmpeg DIR] [--innoextract DIR] [--native DIR] [--out DIR]"; exit 2 ;;
esac
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$PROJ/build/tester/$SUFFIX"
CONVERTER=""
FFMPEG=""
INNO=""
while [ $# -gt 0 ]; do
	case "$1" in
		--out) OUT="$2"; shift 2 ;;
		--converter) CONVERTER="$(cd "$2" && pwd)"; shift 2 ;;
		--ffmpeg) FFMPEG="$(cd "$2" && pwd)"; shift 2 ;;
		--native) NATIVE_DIR="$(cd "$2" && pwd)"; shift 2 ;;
		--innoextract) INNO="$(cd "$2" && pwd)"; shift 2 ;;
		*) echo "unknown argument $1"; exit 2 ;;
	esac
done
if [ "$PLATFORM" = win ] && [ ! -f "$CONVERTER/convert_all.exe" ]; then
	echo "BUILD FAILED: win needs --converter <dir holding convert_all.exe> (frozen on Windows)"; exit 2
fi
if [ "$PLATFORM" = win ] && [ ! -f "$CONVERTER/ffmpeg/ffmpeg.exe" ]; then
	echo "BUILD FAILED: $CONVERTER has no ffmpeg/ffmpeg.exe (use the windows-converter CI artifact)"; exit 2
fi
if [ "$PLATFORM" = linux ] && { [ ! -x "$CONVERTER/convert_all" ] || [ ! -x "$CONVERTER/ffmpeg/ffmpeg" ] || [ ! -x "$CONVERTER/ffmpeg/ffprobe" ]; }; then
	echo "BUILD FAILED: linux needs --converter <dir holding executable convert_all and ffmpeg/ffmpeg + ffprobe> (linux-build CI)"; exit 2
fi
# mac may take --converter too: the converter folder out of an earlier package
# (nothing under tools/convert* changed since), which holds its ffmpeg and
# innoextract already.
if [ "$PLATFORM" = mac ] && [ -n "$CONVERTER" ]; then
	for f in convert_all ffmpeg/ffmpeg ffmpeg/ffprobe innoextract/innoextract; do
		[ -x "$CONVERTER/$f" ] || { echo "BUILD FAILED: $CONVERTER has no executable $f"; exit 2; }
	done
fi
if [ "$PLATFORM" = mac ] && [ -z "$CONVERTER" ] && { [ ! -f "$FFMPEG/ffmpeg" ] || [ ! -f "$FFMPEG/ffprobe" ]; }; then
	echo "BUILD FAILED: mac needs --ffmpeg <dir holding ffmpeg + ffprobe> (build_ffmpeg.sh, or the ffmpeg-macos CI artifact)"; exit 2
fi
# innoextract for the GOG-installer route: mac takes it as --innoextract;
# win/linux converter artifacts carry it in innoextract/ already.
if [ "$PLATFORM" = mac ] && [ -z "$CONVERTER" ] && [ ! -x "$INNO/innoextract" ]; then
	echo "BUILD FAILED: mac needs --innoextract <dir holding innoextract> (tools/release/get_innoextract.sh OUT --mac)"; exit 2
fi
if [ "$PLATFORM" = win ] && [ ! -f "$CONVERTER/innoextract/innoextract.exe" ]; then
	echo "BUILD FAILED: $CONVERTER has no innoextract/innoextract.exe (get_innoextract.sh --windows)"; exit 2
fi
if [ "$PLATFORM" = linux ] && [ ! -x "$CONVERTER/innoextract/innoextract" ]; then
	echo "BUILD FAILED: $CONVERTER has no executable innoextract/innoextract (get_innoextract.sh --linux)"; exit 2
fi
# The native route planner (native/README.md): every build ships the release
# library, so players get the C++ search rather than the GDScript fallback.
# --native names a folder holding it (CI artifacts); default native/bin/.
case "$PLATFORM" in
	mac) NATIVE_LIB="libpopulous_native.macos.template_release.arm64.dylib" ;;
	win) NATIVE_LIB="libpopulous_native.windows.template_release.x86_64.dll" ;;
	linux) NATIVE_LIB="libpopulous_native.linux.template_release.x86_64.so" ;;
esac
NATIVE_DIR="${NATIVE_DIR:-$PROJ/native/bin}"
[ -f "$NATIVE_DIR/$NATIVE_LIB" ] || {
	echo "BUILD FAILED: no $NATIVE_DIR/$NATIVE_LIB (scons -C native platform=... target=template_release; native/README.md)"; exit 2; }
# The Mac's traced sun shadows for the High quality look (render/SunRays.gd).
RAYS_LIB="libsun_rays.macos.arm64.dylib"
[ "$PLATFORM" != mac ] || [ -f "$PROJ/native/bin/$RAYS_LIB" ] || {
	echo "BUILD FAILED: no native/bin/$RAYS_LIB (native/build_sun_rays.sh)"; exit 2; }
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/../godot_bin.sh")}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/popbuild.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
STAGE="$WORK/stage"
mkdir -p "$STAGE" "$OUT"

cd "$PROJ"
# BUILD_REV: the commit to build (default HEAD). To try uncommitted work
# without committing it: BUILD_REV=$(git stash create) tools/release/build.sh ...
REV="${BUILD_REV:-HEAD}"
ID="$(git rev-parse --short=8 "$REV")"
[ "$REV" = HEAD ] && { git diff --quiet HEAD -- . || echo "WARNING: uncommitted changes are NOT in this build (it builds HEAD $ID)"; }

echo "== 1. stage $REV $ID"
git archive "$REV" -- . \
	':!gamedata' ':!gamefiles' ':!docs' ':!populous_menu_screenshots' \
	':!enhanced' ':!footage' ':!reference' ':!ascension_data' ':!ascension' \
	| tar -x -C "$STAGE"
cp tools/release/export_presets.template.cfg "$STAGE/export_presets.cfg"
printf '{"id": "%s", "date": "%s"}\n' "$ID" "$(date +%Y-%m-%d)" > "$STAGE/build_info.json"
# The level variants table: derived from the original's levels, but the
# player's converter cannot make it (it runs the exe in Unicorn), so the
# build carries the committed one. A 0/1/2 per hut slot (Main._variants_ready).
mkdir -p "$STAGE/release"
# A checkout without the committed table (the public repository) takes the
# one its own convert_assets.sh run wrote.
if ! git show "$REV":gamedata/level_variants.json > "$STAGE/release/level_variants.json" 2>/dev/null; then
	[ -s gamedata/level_variants.json ] || {
		echo "BUILD FAILED: no gamedata/level_variants.json, committed or local (run tools/convert_assets.sh)"; exit 1; }
	cp gamedata/level_variants.json "$STAGE/release/level_variants.json"
	echo "level_variants.json: the local gamedata/ copy (not committed in this checkout)"
fi

echo "== 2. export $PRESET (first import of the stage takes a few minutes)"
# Pre-built shaders (the presets' shader_baker/enabled), so a first launch
# compiles less. Godot bakes only when it runs with a real renderer, so the
# export opens its window for a minute; --headless would skip the baking without
# a word. And it bakes for the driver IT runs on, not the one the build will
# use: exported from a Mac on Metal, a Windows build silently carried Metal
# shaders. Hence --rendering-driver below, and the format check after. (Linux
# without a screen: run this under xvfb-run with a software Vulkan driver.)
# Ours are assembled in play, so they are written out for the baker first.
mkdir -p "$STAGE/ascension_data"
git show "$REV":ascension_data/shader_manifest.json > "$STAGE/ascension_data/shader_manifest.json"
"$GODOT" --headless --path "$STAGE" -s res://tools/release/bake_shaders.gd -- \
	res://release/baked_shaders.tres $([ "$PLATFORM" = mac ] && echo --rays) > "$WORK/bake.log" 2>&1 || {
	tail -20 "$WORK/bake.log"; echo "BUILD FAILED: no shader list to bake"; exit 1; }
if [ "$PLATFORM" = mac ]; then
	"$GODOT" --path "$STAGE" --rendering-driver metal --export-release "$PRESET" "$WORK/export.zip" \
		> "$WORK/export.log" 2>&1 || true
	[ -s "$WORK/export.zip" ] || { grep -E "ERROR" -A2 "$WORK/export.log" | head -30
		echo "BUILD FAILED: export produced nothing (log above)"; exit 1; }
	mkdir -p "$WORK/app"
	ditto -x -k "$WORK/export.zip" "$WORK/app"
	APP="$(find "$WORK/app" -maxdepth 1 -name '*.app' | head -1)"
	# The bundle's FILE name carries no colon (Finder shows ':' as '/', and
	# Godot's safe-name pass would turn it into '_'); the name a player reads
	# (menu bar, Dock, Finder's display name) keeps "Populous: Ascension".
	if [ "$(basename "$APP")" != "Populous Ascension.app" ]; then
		mv "$APP" "$WORK/app/Populous Ascension.app"; APP="$WORK/app/Populous Ascension.app"
	fi
	plutil -replace CFBundleName -string "Populous: Ascension" "$APP/Contents/Info.plist"
	plutil -replace CFBundleDisplayName -string "Populous: Ascension" "$APP/Contents/Info.plist"
	DEST="$APP/Contents/Resources"            # ascension_data.zip + converter/
	# Godot's loader looks in Contents/Frameworks for a library the PCK cannot
	# hold (sim/NativeRoute.gd beside_exe); codesign (step 5) seals it there.
	mkdir -p "$APP/Contents/Frameworks"
	cp "$NATIVE_DIR/$NATIVE_LIB" "$PROJ/native/bin/$RAYS_LIB" "$APP/Contents/Frameworks/"
	PCK="$(find "$DEST" -maxdepth 1 -name '*.pck' | head -1)"
	python3 tools/release/check_baked_shaders.py "$PCK" ascension_data/shader_manifest.json metal
	python3 tools/release/check_baked_shaders.py "$PCK" ascension_data/shader_manifest_high.json metal
else
	APP="$WORK/PopulousAscension"
	EXE="PopulousAscension.exe"; [ "$PLATFORM" = linux ] && EXE="PopulousAscension.x86_64"
	mkdir -p "$APP"
	"$GODOT" --path "$STAGE" --rendering-driver vulkan --export-release "$PRESET" "$APP/$EXE" \
		> "$WORK/export.log" 2>&1 || true
	[ -s "$APP/$EXE" ] && [ -s "$APP/PopulousAscension.pck" ] || {
		grep -E "ERROR" -A2 "$WORK/export.log" | head -30
		echo "BUILD FAILED: export produced no exe + pck (log above)"; exit 1; }
	DEST="$APP"                               # everything beside the executable
	cp "$NATIVE_DIR/$NATIVE_LIB" "$APP/"      # sim/NativeRoute.gd beside_exe
	PCK="$APP/PopulousAscension.pck"
	python3 tools/release/check_baked_shaders.py "$PCK" ascension_data/shader_manifest.json vulkan
	python3 tools/release/check_baked_shaders.py "$PCK" ascension_data/shader_manifest_high.json vulkan
fi

echo "== 3. ascension_data.zip"
python3 - "$PROJ" "$DEST/ascension_data.zip" <<'EOF'
import os, sys, subprocess, zipfile
proj, out = sys.argv[1], sys.argv[2]
def want(rel):
    if rel.endswith((".import", ".gdignore", ".uid", ".md", ".blend", ".blend1")) or "/source/" in rel:
        return False
    if rel == "ascension_data/models/monuments.glb":
        return False      # original faces + upscaled original tiles (docs/release/README.md item 6)
    if rel.startswith("ascension_data/"):
        return True
    if rel.startswith(("ascension/spell_icons/", "ascension/spell_cursors/", "ascension/ground/")):
        return True
    return rel.startswith("ascension/sounds/") and rel.endswith(".wav")
files = subprocess.run(["git", "-C", proj, "ls-files", "ascension_data", "ascension"],
                       capture_output=True, text=True, check=True).stdout.split("\n")
n = size = 0
with zipfile.ZipFile(out, "w", zipfile.ZIP_STORED) as z:
    for rel in sorted(f for f in files if f and want(f)):
        z.write(os.path.join(proj, rel), rel); n += 1; size += os.path.getsize(os.path.join(proj, rel))
print(f"ascension_data.zip: {n} files, {size/1e6:.0f} MB")
EOF

echo "== 4. converter"
if [ "$PLATFORM" = mac ] && [ -z "$CONVERTER" ]; then
	"$PROJ/tools/release/freeze_converter.sh" "$WORK/freeze/dist" > "$WORK/freeze.log" 2>&1 \
		|| { tail -20 "$WORK/freeze.log"; echo "BUILD FAILED: freeze"; exit 1; }
	cp -R "$WORK/freeze/dist/convert_all" "$DEST/converter"
	cp -R "$FFMPEG" "$DEST/converter/ffmpeg"
	chmod +x "$DEST/converter/ffmpeg/ffmpeg" "$DEST/converter/ffmpeg/ffprobe"   # artifact zips drop it
	"$DEST/converter/ffmpeg/ffmpeg" -hide_banner -version | head -1
	cp -R "$INNO" "$DEST/converter/innoextract"
	chmod +x "$DEST/converter/innoextract/innoextract"
	"$DEST/converter/innoextract/innoextract" --version | head -1
else
	cp -R "$CONVERTER" "$DEST/converter"
	echo "converter: $(du -sh "$DEST/converter" | cut -f1) from $CONVERTER"
fi

echo "== 5. package"
if [ "$PLATFORM" = mac ]; then
	codesign --force -s - "$APP"
	codesign -v --strict "$APP"
fi

echo "== 6. PCK allowlist"
python3 "$PROJ/tools/release/pck_list.py" "$PCK" > "$WORK/pck.txt"
if grep -E " (res://)?(gamedata|gamefiles|oldgamefiles|tests|docs)/" "$WORK/pck.txt"; then
	echo "BUILD FAILED: the PCK carries files it must not (above)"; exit 1
fi
grep -q "native/populous_native.gdext.cfg" "$WORK/pck.txt" || {
	echo "BUILD FAILED: the PCK has no native/populous_native.gdext.cfg (the route library would never load)"; exit 1; }
grep -q "native/sun_rays.gdext.cfg" "$WORK/pck.txt" || {
	echo "BUILD FAILED: the PCK has no native/sun_rays.gdext.cfg (High's shadows would never be traced)"; exit 1; }
echo "PCK: $(wc -l < "$WORK/pck.txt") entries, $(du -h "$PCK" | cut -f1)"

ZIP="$OUT/PopulousAscension-$ID-$SUFFIX.zip"
[ "$PLATFORM" = linux ] && ZIP="${ZIP%.zip}.tar.gz"
rm -f "$ZIP"
if [ "$PLATFORM" = mac ]; then
	ditto -c -k --keepParent "$APP" "$ZIP"
elif [ "$PLATFORM" = linux ]; then
	chmod +x "$APP/$EXE"
	# COPYFILE_DISABLE: on a Mac, tar would add a ._ metadata file per file.
	COPYFILE_DISABLE=1 tar -C "$WORK" --owner=0 --group=0 -czf "$ZIP" PopulousAscension
else
	# A plain zip (no macOS metadata), the folder at its root.
	(cd "$WORK" && python3 -c 'import shutil,sys; shutil.make_archive(sys.argv[1], "zip", ".", "PopulousAscension")' "${ZIP%.zip}")
fi
echo "BUILT $ZIP ($(du -h "$ZIP" | cut -f1))"

echo "== 7. LGPL sources (attach to the release beside the zip)"
# The bundled ffmpeg is LGPL 2.1 (FFmpeg) with LAME (LGPL) linked in; the LGPL
# asks for the exact source to be offered from the same place as the binary,
# so every release carries the two archives SOURCES.txt names, checksum-checked.
# zlib is in the build too, but its licence asks for no source.
# docs/release/README.md section 5 item 8.
SRC_TXT="$DEST/converter/ffmpeg/SOURCES.txt"
[ -f "$SRC_TXT" ] || { echo "BUILD FAILED: $SRC_TXT missing (ffmpeg artifact without SOURCES.txt)"; exit 1; }
CACHE="${POP_SOURCE_CACHE:-$HOME/Library/Caches/populous-lgpl-sources}"
LGPL="$OUT/lgpl-sources"
mkdir -p "$CACHE" "$LGPL"
cp "$SRC_TXT" "$LGPL/SOURCES.txt"
cp "$DEST/converter/ffmpeg/"COPYING* "$DEST/converter/ffmpeg/"*COPYING* "$LGPL/" 2>/dev/null || true
grep -E '^SOURCE .*/(ffmpeg|lame)-[^/]*$|^SOURCE .*/(ffmpeg|lame)-[^ ]* ' "$SRC_TXT" | while read -r _ url sum; do
	f="$CACHE/${url##*/}"
	want="${sum#sha256=}"
	[ -f "$f" ] && [ "$(shasum -a 256 "$f" | cut -d' ' -f1)" = "$want" ] \
		|| curl -fsSL --retry 3 -o "$f" "$url" \
		|| { echo "BUILD FAILED: could not fetch $url"; exit 1; }
	got="$(shasum -a 256 "$f" | cut -d' ' -f1)"
	[ "$got" = "$want" ] || { echo "BUILD FAILED: ${url##*/} sha256 $got, SOURCES.txt says $want"; exit 1; }
	cp "$f" "$LGPL/"
	echo "source: ${url##*/} ($(du -h "$f" | cut -f1)) sha256 ok"
done || exit 1
echo "LGPL SOURCES $LGPL (upload these with the release)"
