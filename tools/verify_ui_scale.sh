#!/usr/bin/env bash
# The UI must occupy the same fraction of the window at ANY resolution.
#
# This exists because a real bug hid for weeks behind our verification habits:
# the side panel laid itself out before Main set the UI layer's scale, so the
# layer scaled it a second time — 1.5x too wide at 1080p and taller than the
# window, with the bottom of the panel cut off. At exactly 720p the layer scale
# is 1.0 and the double scaling is the identity, and 720p is the only resolution
# tools/screenshot.sh ever renders. Every screenshot looked right.
#
# So this check deliberately renders AWAY from 720p.
set -euo pipefail
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# The measurement below is "the last GOLD pixel in the middle row", which
# assumes nothing right of the panel is gold. The ground is sand-coloured at
# the default framing and breaks that assumption outright — it reported the
# panel as 68% of the width at 720p and 65% at 1440p, a 2.5-point "drift" that
# is the terrain moving between resolutions (the VCONFIG camera mode is picked
# by window height), not the panel. So the framing is PINNED to open sea, where
# the only gold on screen is the panel: cell (127,64) is water on the level
# this renders. Verified 2026-08-02: the panel's right edge then measures
# 15.55 / 15.57 / 15.59% of the width at 720p / 1080p / 1440p (the shortfall on
# 15.625% is the panel's dark right-hand border column, which is not gold), and
# the same three renders put its edge at 200 / 300 / 400 px.
#
# UPDATED 2026-08-02, and the update matters: the panel's width is DECODED as
# 100 of the engine's 640 reference columns scaled by the WINDOW WIDTH (popTB
# FUN_00459570 @0x459570 multiplies every x fraction by screen_w). It used to be
# viewport_height/476 here, which is a third too narrow at 16:9 — and THIS SCRIPT
# COULD NOT SEE THAT, because every resolution it renders is 16:9, where both
# rules give a constant fraction of the width. A proportionality check cannot
# catch a wrong constant of proportionality; it only catches drift.
FOCUS="${POP_UI_SCALE_FOCUS:-127,64}"
fail=0
for res in 1280x720 1920x1080 2560x1440; do
	GODOT="$GODOT" "$(dirname "${BASH_SOURCE[0]}")/godot_window.sh" \
		"$TMP/$res.log" --path "$PROJ" --resolution "$res" --position 0,0 \
		-- --shot "$TMP/$res.png" --frames 45 --focus-cell "$FOCUS"
	if [ ! -f "$TMP/$res.png" ]; then
		echo "FAILED: no render at $res" >&2; exit 1
	fi
	# A run that died, or shot before the panel existed, still writes a PNG —
	# and then measures as "panel 0.00% of width", which reads as a UI-scale
	# regression instead of the broken render it is. (Seen once at 720p,
	# 2026-08-02.) Same guard screenshot.sh uses, for the same reason.
	if grep -qE "SCRIPT ERROR|Parse Error|Failed to load script|SCREENSHOT_FAILED" \
			"$TMP/$res.log" || ! grep -q "SCREENSHOT_SAVED" "$TMP/$res.log"; then
		echo "FAILED: the $res render is not trustworthy — see below" >&2
		grep -vE '^\s*$' "$TMP/$res.log" >&2 || true
		exit 1
	fi
done

python3 - "$TMP" <<'PY'
import subprocess, sys, os
tmp = sys.argv[1]
def measure(res):
    W, H = (int(v) for v in res.split("x"))
    d = subprocess.run(["ffmpeg","-hide_banner","-loglevel","error","-i",
        os.path.join(tmp, res + ".png"), "-f","rawvideo","-pix_fmt","rgb24","-"],
        capture_output=True).stdout
    def chrome(y):
        last = 0
        for x in range(W):
            o = (y*W + x)*3
            r, g, b = d[o], d[o+1], d[o+2]
            if r > 120 and g > 70 and b < 110 and r > b + 50:
                last = x
        return last
    return 100.0*chrome(H//2)/W, chrome(H-3) > 0

base = None
bad = 0
for res in ("1280x720", "1920x1080", "2560x1440"):
    frac, bottom = measure(res)
    if base is None:
        base = frac
    drift = abs(frac - base)
    ok = drift < 0.5 and bottom
    print("  %-11s panel %5.2f%% of width  bottom-row chrome %-3s  %s"
          % (res, frac, "yes" if bottom else "NO", "ok" if ok else "MISMATCH"))
    if not ok:
        bad += 1
if bad:
    print("\nThe UI does not hold its proportion across resolutions.", file=sys.stderr)
    raise SystemExit(1)
print("UI scale holds across resolutions")
PY
