#!/usr/bin/env bash
# Regenerate ascension_data/shader_manifest.json (ui/GraphicsPrep.gd): run a
# level in the Ascension look with the first-launch screen forced, so every
# spell look warms, and list each shader that was drawn. Rerun after a look
# gains a new shader or a new set of defines. Ours, not converted data.
#
# It runs in a user folder of its own (an override.cfg for the length of the
# run), because the list has to be a NEW player's: with this machine's saved
# graphics settings the land compiles to a different shader.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
OUT="$PWD/ascension_data/shader_manifest.json"
SHOT="$(mktemp -d)/m.png"
NAME="Populous Shader List"
[ ! -e override.cfg ] || { echo "FAILED: override.cfg exists; move it away first"; exit 1; }
trap 'rm -f override.cfg; rm -rf "$HOME/Library/Application Support/$NAME" "$HOME/.local/share/$NAME"' EXIT
printf '[application]\nconfig/use_custom_user_dir=true\nconfig/custom_user_dir_name="%s"\n' "$NAME" > override.cfg
# One level alone misses what only play brings: a damaged building, its flying
# and fading pieces and a storm's clouds each have shaders of their own. The
# lists of every run are joined, in the order first seen.
TMP="$(dirname "$SHOT")"
one() {  # out.json  level  game args...
	local json="$1" level="$2"; shift 2
	POP_SHOT_RES=1280x720 tools/screenshot.sh "$SHOT" 40 --edition ascension --level "$level" \
		--msg-auto-ok --shader-manifest "$json" "$@" > "$TMP/run.log" 2>&1 \
		|| { tail -20 "$TMP/run.log"; exit 1; }
	grep -E "SHADER_MANIFEST|GRAPHICS_PREP|ERROR|OK:|FAILED" "$TMP/run.log"
}
one "$TMP/1.json" "${1:-2006}" --start-cam --prep-graphics --sim-ticks 160
one "$TMP/2.json" 2002 --focus-cell 58,66 --ticks 420 \
	--spell-direct firestorm,62,63,130 --spell-direct tornado,45,74,140 \
	--spell-direct quake,42,74,200 --spell-direct volcano,60,66,260
one "$TMP/3.json" 2002 --focus-cell 58,66 --rules ascension --ticks 420 \
	--cast-custom hurricane,60,66,60,direct --cast-custom blizzard,58,64,150,direct \
	--cast-custom meteor,57,67,200,direct --cast-custom thunderstorm,60,64,240,direct \
	--spell-direct swarm,60,66,120,1 --spell-direct swamp,56,66,130
python3 - "$OUT" "$TMP/1.json" "$TMP/2.json" "$TMP/3.json" <<'EOF'
import json, sys
seen = {}
for path in sys.argv[2:]:
    for e in json.load(open(path)):
        key = json.dumps({k: v for k, v in e.items() if k != "draw"}, sort_keys=True)
        if key not in seen:
            seen[key] = e
            continue
        for d in e.get("draw", []):
            if d not in seen[key].setdefault("draw", []):
                seen[key]["draw"].append(d)
rows = [json.dumps(e, separators=(",", ":"), sort_keys=True) for e in seen.values()]
open(sys.argv[1], "w").write("[\n\t" + ",\n\t".join(rows) + "\n]\n")
print("SHADER_MANIFEST joined: %d shaders" % len(rows))
EOF
