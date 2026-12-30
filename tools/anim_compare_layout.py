#!/usr/bin/env python3
"""Lay out tools/anim_compare_sheet.gd's tiles: sprite row over model row.

  tools/anim_compare_layout.py <tile_dir> <jpg_dir> [quality]
"""
import json
import os
import sys

from PIL import Image, ImageDraw, ImageFont

TW, TH, HEAD, CAP = 150, 145, 20, 13


def font(n):
    for p in ("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", "/Library/Fonts/Arial.ttf"):
        if os.path.exists(p):
            return ImageFont.truetype(p, n)
    return ImageFont.load_default()


def main():
    src, dst = sys.argv[1], sys.argv[2]
    q = int(sys.argv[3]) if len(sys.argv) > 3 else 72
    os.makedirs(dst, exist_ok=True)
    f, fs = font(12), font(9)
    for c in json.load(open(os.path.join(src, "manifest.json"))):
        ts = c["tiles"]
        w = TW * len(ts)
        out = Image.new("RGB", (w, HEAD + 2 * (TH + CAP)), (28, 30, 34))
        d = ImageDraw.Draw(out)
        head = "%s   original %d %s (sprite above), 3D below; t = game turn (1/12 s)" % (
            c["id"], c["anim"], c["anim_name"].replace("S_ANIM_", "")) if "anim" in c else \
            "%s   original model %s above, replacement below; t = morph keyframe" % (c["id"], c["anim_name"])
        d.text((4, 3), head, fill=(255, 255, 255), font=f)
        for i, t in enumerate(ts):
            for row, side in enumerate("sm"):
                im = Image.open("%s/%s_%03d_%s.png" % (src, c["id"], t["t"], side)).convert("RGB")
                y = HEAD + row * (TH + CAP)
                out.paste(im.resize((TW - 1, TH), Image.LANCZOS), (i * TW, y))
                cap = "t%d  frame %d/%d" % (t["t"], t["frame"], c["frames"]) if side == "s" else t["clip"]
                d.text((i * TW + 3, y + TH), cap, fill=(190, 200, 210), font=fs)
        out.save(os.path.join(dst, c["id"] + ".jpg"), quality=q, optimize=True)
        print(c["id"], out.size, os.path.getsize(os.path.join(dst, c["id"] + ".jpg")) // 1024, "KB")


main()
