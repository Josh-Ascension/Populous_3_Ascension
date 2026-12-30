#!/usr/bin/env bash
# Fetch godot-cpp at the pinned commit into native/godot-cpp (git-ignored).
# godot-4.5-stable: its extension API loads in Godot 4.5 and every later 4.x,
# 4.8 included (compatibility_minimum 4.5 in populous_native.gdext.cfg).
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/godot-cpp"
TAG=godot-4.5-stable
COMMIT=e83fd0904c13356ed1d4c3d09f8bb9132bdc6b77
if [ ! -d "$DIR/.git" ]; then
	git clone --depth 1 --branch "$TAG" https://github.com/godotengine/godot-cpp.git "$DIR"
fi
HAVE="$(git -C "$DIR" rev-parse HEAD)"
if [ "$HAVE" != "$COMMIT" ]; then
	echo "godot-cpp at $HAVE, expected $COMMIT ($TAG)" >&2
	exit 1
fi
echo "godot-cpp $TAG ready at $DIR"
