#!/usr/bin/env bash
# One-shot setup for a CLOUD session (Linux, no GPU). Idempotent: safe to run
# again. Run from the repo root:   bash tools/cloud_setup.sh
#
# Gives a session what the decode/oracle/sim work needs:
#   * oldgamefiles -> gamefiles (the private repo carries the extracted game in
#     gamefiles/extracted; every tool reads oldgamefiles/extracted)
#   * python: unicorn, capstone, pefile, pillow, numpy
#   * Godot 4.8 headless at ~/godot (exported as GODOT for tools/*.sh)
# It does NOT give rendering: tools/screenshot.sh needs a real GPU window, so
# visual checks and benchmarks run on the owner's Mac.
#
# Tip: put `bash tools/cloud_setup.sh` in the cloud environment's setup script
# so every session starts ready.
set -euo pipefail
# Run as a file (bash tools/cloud_setup.sh) or piped in (git show ... | bash,
# from the repo root): only the file case knows its own path.
if [ -f "${BASH_SOURCE[0]:-}" ]; then
	cd "$(dirname "${BASH_SOURCE[0]}")/.."
fi
cd "$(git rev-parse --show-toplevel 2>/dev/null || pwd)"

[ -e oldgamefiles ] || ln -s gamefiles oldgamefiles

python3 -m pip install -q --disable-pip-version-check unicorn capstone pefile pillow numpy 2>&1 | tail -1 || \
	python3 -m pip install -q --break-system-packages unicorn capstone pefile pillow numpy

GODOT_VER=4.8
GDIR="$HOME/godot"
GBIN="$GDIR/Godot_v${GODOT_VER}-stable_linux.x86_64"
if [ ! -x "$GBIN" ]; then
	mkdir -p "$GDIR"
	url="https://github.com/godotengine/godot/releases/download/${GODOT_VER}-stable/Godot_v${GODOT_VER}-stable_linux.x86_64.zip"
	curl -fsSL "$url" -o "$GDIR/godot.zip"
	(cd "$GDIR" && unzip -q -o godot.zip && rm -f godot.zip)
	chmod +x "$GBIN"
fi
ln -sf "$GBIN" "$GDIR/godot"
echo "export GODOT=$GDIR/godot" > "$HOME/.godot_env"
echo "cloud_setup: done. Use: source ~/.godot_env  (GODOT=$GDIR/godot)"
"$GBIN" --version
