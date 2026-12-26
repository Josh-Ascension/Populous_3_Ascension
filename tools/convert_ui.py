#!/usr/bin/env python3
"""Convert Populous UI art into Godot-ready assets.

    tools/convert_ui.py <extracted-game-dir> [out-dir]

Extracts:
  - data/POINT0-0.DAT  -> ui.png + ui.json      (PSFB bank: mouse cursors,
    the gold SPELL ICONS, and the teal BUILDING icons)
  - data/BACKPIC.DAT   -> menu_bg.png           (640x480 raw 8-bit image,
    palette BACKPAL.DAT: the title screen)
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import SpriteBank, load_palette, write_png  # noqa: E402

ATLAS_W = 512
PAD = 1

# The frames FUN_0047a8b0 can hand the OS pointer (docs/engine/decodes/
# pointer_actions.md section 4.4): 14 the plain arrow (the default and modes
# 11/14/15/16), 13 arrow + "?" (mode 17), 15..21 the arrow with the Ctrl
# order-chain digit 2..8 (14 + player[+0x8c0], modes 10/12), 30..33 the mode-13
# armed-spell sparkle, 0x1e + (drawn-frame counter & 3). Exported UNTRIMMED:
# the hotspot is a point in the frame, and 13's art starts at (1, 1) in it.
OS_POINTER_FRAMES = tuple([13, 14] + list(range(15, 22)) + [28, 29] + list(range(30, 34)))
# 28 / 29: the middle-button camera drag's pan / rotate marks, drawn by the
# frame loop at the pointer's top-left (0x5227ee / 0x5227fa -> FUN_005162e0)
# while [0x89ce6c] is 1 / 2 (docs/engine/decodes/middle_drag.md). We install
# them as the hardware cursor with the same (0, 0) hotspot.
# FUN_004fca00(rec, hx, hy) is called with push 0 / push 0 at 0x4a4cf1/0x4a4cfe
# (the per-frame refresh) and forwards LITERAL 0, 0 to the cursor setter
# 0x52a7e0 -> [obj+0x38] (0x4fcb5f..0x4fcb63) - it never reads its own 2nd/3rd
# argument. So the hotspot is the frame's top-left pixel.
OS_POINTER_HOTSPOT = (0, 0)


def _trim_box(w, h, rgba):
    """The opaque bounding box (x0, y0, x1, y1), or None for an empty sprite."""
    x0, y0, x1, y1 = w, h, -1, -1
    for y in range(h):
        row = y * w * 4
        for x in range(w):
            if rgba[row + x * 4 + 3]:
                if x < x0: x0 = x
                if x > x1: x1 = x
                if y < y0: y0 = y
                if y > y1: y1 = y
    return None if x1 < 0 else (x0, y0, x1, y1)


def _trim(w, h, rgba):
    """Crop to the opaque bounding box. These sprites come from the POINTER
    bank, where art sits away from the cursor-hotspot corner - untrimmed, every
    icon renders off-centre (art bottom-right, padding top-left)."""
    x0, y0, x1, y1 = w, h, -1, -1
    for y in range(h):
        row = y * w * 4
        for x in range(w):
            if rgba[row + x * 4 + 3]:
                if x < x0: x0 = x
                if x > x1: x1 = x
                if y < y0: y0 = y
                if y > y1: y1 = y
    if x1 < 0:
        return 0, 0, b""
    nw, nh = x1 - x0 + 1, y1 - y0 + 1
    out = bytearray(nw * nh * 4)
    for y in range(nh):
        src = ((y0 + y) * w + x0) * 4
        out[y * nw * 4:(y + 1) * nw * 4] = rgba[src:src + nw * 4]
    return nw, nh, bytes(out)


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    game = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "gamedata")
    out = os.path.abspath(out)
    os.makedirs(out, exist_ok=True)

    data = os.path.join(game, "data")
    pal = load_palette(os.path.join(data, "pal0-0.dat"))

    # --- The pointer/icon bank ------------------------------------------------
    bank = SpriteBank(os.path.join(data, "POINT0-0.DAT"))
    sprites = []
    # The UNTRIMMED frame size and where the trimmed art sat inside it. The
    # engine blits the whole frame, so anything placed by its frame corner —
    # the action cursor's 44-px cells (FUN_00524cf0, pointer_actions.md §4.2),
    # whose art moves around inside the cell from frame to frame — needs both,
    # or every frame jitters.
    frame_size = {}
    trim_off = {}
    full_frames = {}     # idx -> (w, h, rgba) UNTRIMMED, for the OS pointer
    for i in range(len(bank)):
        w, h, rgba = bank.to_rgba(i, pal)
        if i in OS_POINTER_FRAMES and w and h:
            full_frames[i] = (w, h, rgba)
        if w and h:
            box = _trim_box(w, h, rgba)
            if box is not None:
                frame_size[i] = [w, h]
                trim_off[i] = [box[0], box[1]]
            w, h, rgba = _trim(w, h, rgba)
        if w and h:
            sprites.append((i, w, h, rgba))
    print("POINT0-0: %d sprites decoded (trimmed)" % len(sprites))

    order = sorted(sprites, key=lambda s: -s[2])
    rects = {}
    x = y = shelf = 0
    for idx, w, h, _ in order:
        if x + w + PAD > ATLAS_W:
            x = 0
            y += shelf + PAD
            shelf = 0
        rects[idx] = (x, y, w, h)
        x += w + PAD
        shelf = max(shelf, h)
    atlas_h = y + shelf + PAD

    atlas = bytearray(ATLAS_W * atlas_h * 4)
    for idx, w, h, rgba in order:
        px, py, _, _ = rects[idx]
        for yy in range(h):
            d = ((py + yy) * ATLAS_W + px) * 4
            s = yy * w * 4
            atlas[d:d + w * 4] = rgba[s:s + w * 4]

    write_png(os.path.join(out, "ui.png"), ATLAS_W, atlas_h, atlas)
    with open(os.path.join(out, "ui.json"), "w") as f:
        json.dump({
            "atlas": "ui.png",
            "atlas_size": [ATLAS_W, atlas_h],
            "source": "POINT0-0.DAT",
            "rects": {str(k): list(v) for k, v in sorted(rects.items())},
            # Per sprite: the full frame [w, h] and the trimmed art's [x, y]
            # inside it. Draw at frame_corner + offset to place it as the
            # engine does.
            "frame_size": {str(k): v for k, v in sorted(frame_size.items())},
            "trim_offset": {str(k): v for k, v in sorted(trim_off.items())},
        }, f)
    print("ui atlas: %dx%d, %d rects" % (ATLAS_W, atlas_h, len(rects)))

    # --- The OS pointer frames, whole --------------------------------------------
    cur_dir = os.path.join(out, "cursors")
    os.makedirs(cur_dir, exist_ok=True)
    cur_meta = {}
    for idx in sorted(full_frames):
        w, h, rgba = full_frames[idx]
        write_png(os.path.join(cur_dir, "ptr_%03d.png" % idx), w, h, rgba)
        cur_meta[str(idx)] = {"file": "ptr_%03d.png" % idx, "size": [w, h]}
    with open(os.path.join(out, "cursors.json"), "w") as f:
        json.dump({
            "source": "POINT0-0.DAT",
            "hotspot": list(OS_POINTER_HOTSPOT),
            "hotspot_source": "D3DPopTB.exe 0x4a4cf1: push 0 / push 0 into "
                              "FUN_004fca00, which forwards literal 0,0 "
                              "(0x4fcb5f..0x4fcb63)",
            "frames": cur_meta,
        }, f, indent=1, sort_keys=True)
    print("cursors: %d OS pointer frames in %s" % (len(cur_meta), cur_dir))

    # --- Individual icon PNGs, for editing -------------------------------------
    # Named by the logical id the panel uses, so an edited file is obvious.
    # ui/SidePanel.gd prefers gamedata/ui_icons/<name>.png over the atlas.
    #
    # EVERY id below is now READ from the engine, not chosen by eye
    # (docs/formats/spell-cursors.md "Every POINT0-0 index source", 2026-10-21):
    #   38-57   = the spell table 0x5a80d0 (stride 62) field +0x0c, read by the
    #             spell cursor at D3DPopTB 0x52507e (popTB 0x4947b9) — all 21
    #             spells land on the glyph the playtester named below.
    #   58-66   = the building type table 0x5a7228 (stride 76) field +0x10, read
    #             by the placement cursor at D3DPopTB 0x524de4 (popTB 0x49451f):
    #             58 hut, 59 guard tower, 60 warrior, 61 firewarrior, 62 temple,
    #             63 spy, 64 boat house, 65 balloon hut, 66 guard post.
    #   156-161 = the same spell table's records 23..30 (the Forge World
    #             spells; tooltip ids at +0x18 name them): 156 Hill, 157 Valley,
    #             158 Raise, 159 Lower, 160 Wildmen, 161 Trees. So 160/161 are
    #             SPELL CURSOR glyphs, not overview pictograms — the names kept
    #             below are wrong and nothing reads them (rename pending).
    #
    # Indices 42-57 IDENTIFIED BY A PLAYTESTER, 2026-07-27, from rendered sprites.
    # This replaced a guessed mapping in which SIX were wrong: 42 was called
    # shield (it is Convert), 46 blast (Swarm), 48 raise (Landbridge), 50 lower
    # (Erode), 54 swarm (Firestorm) and 55 firestorm (Angel of Death). The panel
    # was drawing the wrong glyph for each of those.
    #
    # Blast and Magical Shield are NOT in 42-57 — their glyphs are elsewhere in
    # the bank and are not yet located, so no index is claimed for them.
    named = {
        # 38 = Bloodlust (skull), 40 = Armageddon (scales) — the playtester. My guess
        # had these exactly inverted, reading the skull as Armageddon.
        # Re-confirmed 2026-07-28, with the reason the glyph is a balance:
        # Armageddon teleports every tribe's units to one arena raised from the
        # sea and they fight it out, so the spell effectively WEIGHS the armies
        # and the biggest one wins. Worth keeping when the spell is implemented.
        38: "spell_bloodlust", 40: "spell_armageddon",
        # 41 = Blast: the playtester spotted the flame-burst glyph. It matches the
        # bottom-row (Blast|Convert) tile seen in the level captures.
        41: "spell_blast",
        # 39 = Magical Shield: a fist. Originally inferred by POSITION only (a
        # grey fist sits in the Magical Shield slot, row 5 col 2, in the level 8
        # capture) and flagged here as unconfirmed. CONFIRMED by feedback, 2026-07-28
        # against my stated doubt — I said a fist did not read as a shield to me
        # and offered no alternative; the playtester identified it unprompted. The position
        # inference was right.
        39: "spell_shield",
        42: "spell_convert", 43: "spell_ghostarmy", 44: "spell_tornado",
        45: "spell_invis", 46: "spell_swarm", 47: "spell_hypno",
        48: "spell_landbridge", 49: "spell_lightning", 50: "spell_erode",
        51: "spell_flatten", 52: "spell_quake", 53: "spell_swamp",
        54: "spell_firestorm", 55: "spell_aod", 56: "spell_volcano",
        57: "spell_teleport",
        # Buildings: the teal placement-preview art. The panel's flat dark
        # versions are not located — see docs/formats/panel-ui.md.
        # RETRACTED 2026-10-14 for 94, 110, 111, 112 and 140: those are frames
        # of the ACTION CURSOR's animations (commands.json cursor_anims:
        # gather wood 94..99, build 106..111, balloon 112..115, follow shaman
        # 138..143 — pointer_actions.md §4), and naming them here left no
        # icon_094.png etc., so ActionCursor drew NOTHING on those frames (the
        # gather-wood glyph blinked off one frame in six). Nothing used the
        # build_* names. 64 is outside every cursor animation and stays.
        64: "build_boathouse",
        # RETRACTED 2026-10-21: 160/161 are the Wildmen / Trees SPELL CURSOR
        # glyphs (spell table 0x5a80d0 records 30 / 27, +0x0c; see the header
        # above). The overview draws no POINT0-0 sprite at all (its only bank
        # is hfx0-0, popTB 0x4285b0). Names kept until a rename pass.
        # The planet-overview figure and tree pictograms — OUR identification
        # (2026-08-01, contact sheet of the whole bank): the last two sprites
        # are a flat gold standing figure and a flat gold conifer, in exactly
        # the globe view's chunky-pictogram style, and nothing else in either
        # UI bank is. Both are drawn in the gold UI ramp (pal indices 151-159);
        # the overview tints them at runtime (troops per tribe, tree green),
        # which is an INTERPRETATION — the engine's own recolour mechanism for
        # these two is not decoded.
        # RENAMED 2026-10-21 (D2): the engine's own names, read from the spell
        # table 0x5a80d0 (records 23..30, +0x0c) and the building table
        # 0x5a7228 (+0x10) - see the header block above.
        156: "spell_hill", 157: "spell_valley", 158: "spell_raise",
        159: "spell_lower", 160: "spell_wildmen", 161: "spell_trees",
        58: "build_hut", 59: "build_guardtower", 60: "build_warrior",
        61: "build_firewarrior", 62: "build_temple", 63: "build_spy",
        65: "build_balloonhut", 66: "build_guardpost",
    }
    icon_dir = os.path.join(out, "ui_icons")
    os.makedirs(icon_dir, exist_ok=True)
    written = 0
    for idx, w, h, rgba in sprites:
        base = named.get(idx, "icon_%03d" % idx)
        write_png(os.path.join(icon_dir, "%s.png" % base), w, h, rgba)
        written += 1
    print("icons: %d individual PNGs in %s" % (written, icon_dir))
    print("  named ones (edit these): %s.png ..." % ", ".join(sorted(named.values())[:4]))

    # --- Panel chrome from hfx0-0 ----------------------------------------------
    # The in-game panel's own art, located 2026-07-27 (docs/formats/panel-ui.md).
    # It sat in this bank all along; earlier sweeps missed it because they
    # filtered for glyph-shaped sprites and chrome is solid rectangles.
    #
    # Minimap corner assignment confirmed by the playtester from the original panel.
    hfx_path = None
    for n in os.listdir(data):
        if n.lower() == "hfx0-0.dat":
            hfx_path = os.path.join(data, n)
    if hfx_path:
        # Names come from OpenPopulous's HFX_Defs.h (tools/hfx_sprite_names.json),
        # which enumerates hfx0-0 by index. It CORRECTED three guesses of mine:
        # 700 is the minimap background, not a panel tile; 706 and 712 are the
        # PANEL_1 and PANEL_2 centre tiles; and 86-89 are not the minimap
        # corners at all (those are 690-693).
        #
        # The panel is a NINE-SLICE system — corners, edges and a centre fill
        # per region — which is what docs/formats/panel-ui.md predicted before
        # the header was found.
        chrome_named = {}
        names = json.load(open(os.path.join(
            os.path.dirname(os.path.abspath(__file__)), "hfx_sprite_names.json")))
        want = ("minimap_", "panel_1_", "panel_2_", "panel_3_", "tab_back_",
                "tab_front_", "spell_button_", "tab_buildings", "tab_spells",
                "tab_units", "tab_down_", "button_unit_", "button_down_unit_",
                # The SPELL PAGE glyphs. Two parallel 18-entry series that the
                # engine picks between with `sprite = base + 18*state`
                # (popTB FUN_004018a0 @0x4019xx, the `iVar5 * 0x12` term), so
                # both are needed. These are NOT POINT0-0's gold line-art icons:
                # the panel's are dark engraved 28x25 plates, which is why our
                # Blast tile rendered a cream flame where the original draws a
                # purple one.
                "button_spell_", "button_shot_spell_",
                # The BUILDING panel glyphs — three colour states, 1028-1054.
                # These are the flat glyphs hunted for all session; POINT0-0's
                # 58-66 are the teal placement previews, not these.
                "button_building_", "button_2_building_", "button_3_building_",
                "discovery_",
                # small_panel is the inset frame used for portrait-sized boxes;
                # health is the unit health bar. Both are nine-slices.
                "small_panel_", "health_", "miniglobe_",
                # The planet-overview entity icons (globe view), named by the playtester
                # 2026-08-01: huts by occupancy, the training buildings, the
                # scenery monuments, per-tribe boats and balloons.
                "overview_",
                # The OCCUPANCY glyphs, hfx 75-80 (2026-08-08). One per
                # occupant of a hut, drawn by the world info popup
                # (popTB FUN_00411c90; docs/formats/hut-occupancy.md). The
                # popup lays out one slot per the building type's capacity
                # (typerec +0x20) and blits `occupy_<unit>` into the filled
                # ones; the empty ones are `occupy_brave` under render flag 8,
                # the 34% ghost blend (`or [0x9735dc], 8` at 0x0041390c,
                # immediately before `add eax, 0x258` = sprite 75 * 8).
                "occupy_",
                # The four enemy-tribe indicator strips stacked at (77,113) in
                # Panel.cpp -- one 20x11 nine-slice per tribe colour.
                "blue_enemy_icon_", "red_enemy_icon_", "yellow_enemy_icon_",
                "green_enemy_icon_",
                # ...and each strip's LIT frame (hfx 888.. / 915.. / 942.. /
                # 969..): FUN_0049d2a0 draws it in place of the normal one
                # while the tribe's grief timer runs, every 4 drawn frames
                # (docs/engine/people.md "Not decoded", 2026-10-21).
                "blue_highlighted_icon_", "red_highlighted_icon_",
                "yellow_highlighted_icon_", "green_highlighted_icon_")
        for k, v in names.items():
            if v.startswith(want):
                chrome_named[int(k)] = v
        # hfx 81: the slot glyph one past `occupy_shaman`, which HFX_Defs.h
        # does not name. The popup draws it (`add eax, 0x288` at 0x0041394d
        # and 0x0041442b = sprite 81 * 8) on the SAME slot grid as 75-80, in
        # the branch that runs when the occupant is not one of the six unit
        # kinds. OUR name; the identification is positional plus its use site,
        # so treat it as a slot filler rather than a confirmed picture.
        chrome_named[81] = "occupy_other"
        # hfx 46-51: the building info popup's DISMANTLE BUILDING toggle, the
        # element that occupies the slot we had filled with an invented
        # pictogram (docs/formats/building-info-popup.md 7.2). HFX_Defs.h does
        # not name any of the six, so the name filter skipped them and the
        # popup was asking for art that had never been exported.
        #
        # The names are the ENGINE'S own, not ours: on hover the popup writes a
        # lang00.dat help id into word[0x5be204], and 0x35c is "Dismantle
        # Building: {}toggle deconstruction." The 46/47/48 row is the running
        # state (it blinks on byte[0x87ff1f]) and 49/50/51 the idle one, picked
        # by byte[thing+0x9d] & 0x80; within each row +1 is the hover cut and
        # +2 the white flash overlay.
        chrome_named[46] = "popup_dismantle_busy"
        chrome_named[47] = "popup_dismantle_busy_alt"
        chrome_named[48] = "popup_dismantle_busy_lit"
        chrome_named[49] = "popup_dismantle"
        chrome_named[50] = "popup_dismantle_hover"
        chrome_named[51] = "popup_dismantle_lit"
        # hfx 52: the popup's TAIL — a 16x34 orange cone thinning to a white
        # wisp. The paint pass blits it centred under the box (popTB
        # 0x00414871..0x004148a3, `sprite_table + 0x1a0`) under render flag
        # 0x10 (the 66% ghost0 blend), and the measure pass folds its height
        # into the box's (`add si, [esp+0x7c]` at 0x00412649, si = sprite 52's
        # height), which is why a popup floats a tail's length above whatever
        # it points at. The footage shows it on both a hut and a stone head.
        chrome_named[52] = "popup_tail"
        # hfx 60/61: the vehicle info popup's DISEMBARK FROM VEHICLE button
        # (lang00 861, vehicles.md 3.7). popTB 0x413f00..0x413f35: when the
        # button is enabled the sprite is 0x3d (61) while the pointer is inside
        # its cell and 0x3c (60) otherwise; DISABLED it is 60 through render
        # flag 8, the 34% ghost. Our names.
        chrome_named[60] = "popup_disembark"
        chrome_named[61] = "popup_disembark_hover"
        # hfx 53: the small yellow down-arrow the popup draws over a SELECTED
        # occupant (`occupant[+0x7a] & 0x80`, decoded 2026-10-11 with the
        # popup's click handler 0x47b460). Our name.
        chrome_named[53] = "popup_selected"
        # hfx 40: the 16x15 wood log of the popup's WOOD row (§7.3.6) — a
        # plan's delivered wood, a boat/balloon hut's, and the wood standing on
        # a scenery cell (FUN_00504060 stores FUN_004a77d0(pos), the sum of
        # every wood-bearing scenery thing's +0x84 there, and the popup draws
        # that / 100 logs). Our name.
        chrome_named[40] = "popup_wood"
        # hfx 25-39: the ORDER glyphs a person's info popup draws, one per
        # command he holds (popTB FUN_0047bf20; the id is the command table's
        # word at 0x5a7db9 + 22t, exported as commands.json `icon`). 25 is
        # the two-arrow MOVE the playtester filmed on 1.02, 39 the idle Zzz the popup
        # falls back to when he holds none (0x00411f11, 0x00413312).
        # HFX_Defs.h calls some of them cursor_*; they are not the action
        # cursor (that is POINT0-0, commands.json cursor_anims). Named by id.
        for k in range(25, 40):
            chrome_named[k] = "order_%d" % k
        # hfx 105 / 106: the HELP "?" glyph (panel-layout.md idx 19). FUN_004013e0
        # @0x4013e0 centres sprite `+0x25 + (screen_w > 800)` - 105 normally,
        # 106 on a wide screen - inside the generic button frame
        # (0x401432). Our names.
        chrome_named[105] = "help_glyph"
        # hfx 59 (0x3b): the minimap's mark on every MELEE thing (type 10
        # model 8), blinking on the input-turn counter's bit 2 (D3D
        # 0x4204de..0x4205e3, popTB 0x42bdee..0x42bef3; panel-layout.md).
        chrome_named[59] = "minimap_melee"
        chrome_named[106] = "help_glyph_wide"
        # hfx 559 / 562 / 560: the BOTTOM row (sw / s / se) of the wallpaper
        # (popTB descriptor 0x575250 +0x0c) and of the tab-page frame
        # (0x575238 / D3D 0x5caa40) - a real bottom bevel, not the top row
        # flipped. HFX_Defs.h does not name them (panel-draw.md 4.3, 4.12).
        chrome_named[559] = "panel_foot_sw"
        chrome_named[562] = "panel_foot_s"
        chrome_named[560] = "panel_foot_se"
        # hfx 589: the red circle-and-slash. The spell cursor lays it over a
        # refused cast (pointer-and-markers.md) and the ACTION cursor over a
        # refused order, offset by the command record's +0x18/+0x19
        # (FUN_00524cf0 0x5251e3; pointer_actions.md §4.2).
        chrome_named[589] = "cursor_refused"
        # hfx 133 (0x85): RETRACTED identification. It was named (2026-08-01,
        # by style and position only) as the reincarnation-site talon stones'
        # overview icon. The engine says otherwise: popTB 0x4285b0's guard-
        # tower switch (jump table 0x428d14, `mov esi, 0x85` at 0x428a4d)
        # draws it for a tower whose occupant is person subtype 7, the SHAMAN.
        # The file keeps its old name because render/PlanetOverview.gd maps
        # id 0x85 to it; see the guard-tower block further down.
        chrome_named[133] = "overview_tower_shaman"
        # hfx 1005-1013 and 1014-1022: the PANEL BUTTON frame, two states.
        # HFX_Defs.h stops naming at 1004 (SMALL_PANEL_C), so these come from
        # the engine instead. popTB's generic button painter
        # FUN_00405fc0 @0x405fc0 takes THREE nine-slice descriptors and picks
        # one per state:
        #     up   0x00575370 = 1005 1009 1006 1011 1013 1012 1007 1010 1008
        #     down 0x00575388 = 1014 1018 1015 1020 1022 1021 1016 1019 1017
        #     alt  0x005753a0 = 996..1004  (SMALL_PANEL, when gadget +0x0c set)
        # Six paint callbacks push that same triple — 0x401435 (the help "?"),
        # 0x403db9, 0x40453f, 0x40485f (the five unit-type buttons),
        # 0x404b6b (the population gauge) and 0x404f49 — so it is THE panel
        # button frame, not one control's decoration. All eighteen pieces are
        # 4x4, like SMALL_PANEL's.
        # Piece order within a block is nw, ne, sw, se, n, s, w, e, c — the
        # SAME order as SMALL_PANEL (996..1004) and as MINIMAP (690..697, which
        # has no centre). Three independent blocks laid out identically is what
        # makes the assignment safe to read off one descriptor.
        for k, part in enumerate(["nw", "ne", "sw", "se", "n", "s", "w", "e",
                                  "c"]):
            chrome_named[1005 + k] = "panel_button_%s" % part
            chrome_named[1014 + k] = "panel_button_down_%s" % part
        # hfx 639-648, 653-655 and 1084-1088: the PEOPLE TAB's gadget art
        # (docs/formats/panel-layout.md, "People (followers) tab - THE GADGET
        # ARRAY"). Column 0 of each row carries a glyph plus its pressed twin
        # at id+1: 639/640 selected, 641/642 idle, 643/644 housed, 645/646
        # busy, 647/648 balloons, 653/654 boats; 655 the flat boat and 1088 the
        # flat balloon of the vehicle rows; 1084-1087 the flat gold status
        # icons (selected, idle, housed, busy) repeated in every column.
        for i in list(range(639, 649)) + [653, 654, 655]:
            chrome_named[i] = "people_%d" % i
        for i in range(1084, 1089):
            chrome_named[i] = "people_%d" % i
        # The TAB-PAGE tile frames, from the same descriptor table and read the
        # same way (2026-08-03). Each paint routine hands FUN_00405fc0 three
        # nine-slices — resting, pressed, `+0x0c` variant — and the blocks below
        # are those, in the descriptors' own raster order:
        #
        #   spell tile, owned    0x00575490 / 0x005754a8 / 0x005754c0
        #                        = 821-829 / 839-847 / 830-838
        #   spell tile, unowned  0x005754d8 / 0x005754f0 / 0x00575508
        #                        = 510-518 / 528-536 / 519-527
        #   building tile        0x00575448 / 0x00575460 / 0x00575478
        #                        = 794-802 / 812-820 / 803-811
        #
        # HFX_Defs.h names only 821-829 (SPELL_BUTTON), 510-518
        # (SPELL_BUTTON_TEMPORARY_2) and 519-527 (SPELL_BUTTON_TEMPORARY); the
        # other four blocks have no name there, and the engine's grouping is the
        # only evidence for what they are. Note the descriptor's slot order is
        # RASTER (nw n ne / w c e / sw s se) while the sprite IDS inside a block
        # run nw ne sw se n s w e c — both statements are true and reading one
        # for the other swaps every edge.
        for k, part in enumerate(["nw", "ne", "sw", "se", "n", "s", "w", "e",
                                  "c"]):
            chrome_named[839 + k] = "spell_button_down_%s" % part
            chrome_named[830 + k] = "spell_button_alt_%s" % part
            chrome_named[528 + k] = "spell_button_temporary_2_down_%s" % part
            chrome_named[794 + k] = "build_button_%s" % part
            chrome_named[812 + k] = "build_button_down_%s" % part
            chrome_named[803 + k] = "build_button_alt_%s" % part
            # The COMMANDEE (mini-globe) button's own frame, none of it named
            # in HFX_Defs: popTB FUN_00405c80 @0x405cef pushes 0x5753b8 /
            # 0x5753d0 / 0x5753e8 = hfx 767-775 (resting) / 785-793 (the
            # gadget's +0x2a "on" state) / 776-784 (hovered, held or +0x0c),
            # through the same three-way frame painter FUN_00406080 the tabs
            # use. The panel drew panel_3 (713-721) there instead.
            chrome_named[767 + k] = "globe_button_%s" % part
            chrome_named[785 + k] = "globe_button_on_%s" % part
            chrome_named[776 + k] = "globe_button_hot_%s" % part
            # The portrait's HOVER frame, hfx 722-730 (descriptor 0x5cac68 /
            # popTB 0x575308, panel-draw.md 4.6): the generic painter's third
            # set, drawn while the pointer is over the portrait (+0x0c).
            chrome_named[722 + k] = "panel_3_alt_%s" % part
        # hfx 1603-1614, the LAST twelve sprites in the bank: a 104x10 striped
        # fill bar in twelve states, mint stripes growing left to right over
        # dark ones. They were called "mana_%02d" here, and that was a guess.
        #
        # They are NOT the panel's charge-rate bar (the "mana bar"), settled
        # 2026-08-02 by decoding the thing itself. That element (idx 20, paint
        # `FUN @0x00402b70`) blits no sprite except its frame: it fills a rect
        # and then draws 1-px vertical lines in palette colours 175/130/225/231
        # read from a table at 0x00577a70. These twelve use palette indices
        # 147/175/187/192/195 — only 175 in common — and are 104 wide where the
        # element is 92 design units. Neither popTB.exe nor D3DPopTB.exe
        # contains 0x643..0x64e (1603..1614) as an immediate anywhere, so
        # nothing has been found that draws them at all.
        #
        # Renamed rather than dropped: the art is real and someone will
        # recognise it. Name it properly when a capture or an xref shows where
        # it belongs; do not call it mana again without one.
        for k in range(12):
            chrome_named[1603 + k] = "unnamed_bar_%02d" % k
        # THE SPELL TILE (D3DPopTB FUN_0049daf0, decoded 2026-10-05;
        # docs/formats/panel-layout.md "The spell tile, painted"). Its glyph is
        # one of three colour states the spell table names per spell
        # (`tile_glyph` in spells.json): hfx 354-413 — the purple and gold
        # series HFX_Defs.h calls BUTTON_SHOT_SPELL_*/BUTTON_SPELL_*, the white
        # series it never listed, and the Shield/Bloodlust trios at 408-413.
        # Exported by id because the table, not a name, is what selects them.
        for k in range(354, 414):
            chrome_named[k] = "spell_tile_%d" % k
        # The charge sockets above the glyph: 54 a held charge, 65 a held
        # single-shot charge, 55 an empty socket on the gold plate and 66 on
        # the khaki one (HFX_Defs.h names those four); 68 and 67 are the same
        # empties while the tile is hovered or pressed — the paint's
        # `0x44 - 13*!lit` and `0x43 - !lit` (ours, the names).
        chrome_named[54] = "spell_shot_blue"
        chrome_named[55] = "spell_shot_empty"
        chrome_named[65] = "spell_shot_red"
        chrome_named[66] = "spell_shot_empty_temp"
        chrome_named[67] = "spell_shot_empty_temp_lit"
        chrome_named[68] = "spell_shot_empty_lit"
        # The twinkle at the charge bar's leading edge (1300 + rng & 3,
        # 0x49e414), drawn while the player's pending-mana drip runs.
        for k in range(4):
            chrome_named[1300 + k] = "spell_bar_twinkle_%d" % k
        # hfx 1027: the purple-and-gold `?` the end-of-level RESULTS screen
        # draws in a knowledge box whose Vault has not been raided — popTB
        # FUN_004937f0 blits `[0x5a7d50] + 0x2018` (= 1027 * 8 + 0) for every
        # box past the raided ones (docs/formats/victory-and-endgame.md §F).
        # The box itself is sized by 1028 (36x43, already exported as
        # button_building_hut).
        chrome_named[1027] = "results_unknown"
        # The MESSAGE system's art (docs/engine/messages.md), none of it named
        # in HFX_Defs.h:
        #   171-179  the message ICONS — the type table at D3DPopTB 0x0059caf8
        #            names them by id (+0x11/+0x13): 171 narrative (book),
        #            175 objective (flag), 174 information (the green "i"),
        #            176 battle, 172 worship, 179/178 the preacher/firewarrior
        #            battle kinds. Kept by id because that is how the table
        #            and the icon draw (0x0049f9c0) address them.
        #   1450-1465 the message BOX tiles, 16x16: corners 1450-1453, edges
        #            1454-1461 in alternating pairs, interior 1462-1465 — the
        #            software tiler FUN_004936b0 (popTB) picks
        #            0x5b6 + (row & 1) + 2 * (col & 1) for the interior.
        #   591-598  the TOOLTIP BAR's thin bevel frame, nine-slice descriptor
        #            0x005caae8 = [nw 591, n 595, ne 592, w 597, c 0, e 598,
        #            sw 593, s 596, se 594] (FUN_004a24c0) — centre 0, so the
        #            frame is border-only over a flat fill.
        for k in range(171, 180):
            chrome_named[k] = "message_icon_%d" % k
        for k in range(1450, 1466):
            chrome_named[k] = "message_box_%d" % k
        for sid, part in ((591, "nw"), (592, "ne"), (593, "sw"), (594, "se"),
                          (595, "n"), (596, "s"), (597, "w"), (598, "e")):
            chrome_named[sid] = "tooltip_%s" % part
        # The GUARD TOWER's overview icons by occupant (globe-renderer.md §5,
        # `0x4285b0`): building 4 draws hfx 0x78 empty, else by the occupant's
        # person subtype 2->0xa3 (overview_guard_tower), 3->0x74, 4->0x76,
        # 5->0x77, 6->0x75, 7->0x85. The ids are the engine's; the names are
        # ours (the bank's name table stops short of them). hfx 133 (0x85) was
        # "overview_stone_talon" — an identification by style and position that
        # the engine's table refutes: it is the shaman-in-tower pictogram (RENAMED
        # overview_tower_shaman 2026-10-21; render/PlanetOverview.gd maps id 0x85 to it).
        for sid, part in ((120, "empty"), (116, "warrior"), (118, "preacher"),
                          (119, "spy"), (117, "firewarrior")):
            chrome_named[sid] = "overview_tower_%s" % part
        hfx = SpriteBank(hfx_path)
        chrome_dir = os.path.join(out, "ui_chrome")
        os.makedirs(chrome_dir, exist_ok=True)
        n_chrome = 0
        for idx, name in sorted(chrome_named.items()):
            if idx >= len(hfx):
                continue
            w, h, rgba = hfx.to_rgba(idx, pal)
            if not (w and h):
                continue
            write_png(os.path.join(chrome_dir, "%s.png" % name), w, h, rgba)
            n_chrome += 1
        print("chrome: %d PNGs in %s" % (n_chrome, chrome_dir))

    # --- The panel's BITMAP FONTS (DECODED 2026-08-03; FILE NAME 2026-10-14) ----
    #
    # Each font is a plain PSFB sprite bank, exactly like HSPR/POINT/hfx —
    # 'PSFB', a count, an 8-byte (w, h, offset) entry per glyph and row-RLE
    # pixels. The `.TAB` beside the old `FONT<n>` files is a redundant second
    # directory (16-byte records, offsets minus the PSFB header): nothing
    # needs it.
    #
    # Glyph index 0 is ASCII 32 (verified by rendering: index 16..25 are the
    # digits and 33..58 the capitals), so `index = ord(c) - 32`.
    #
    # WHICH file the panel uses is the engine's, from the pointer table at
    # `0x00865168` that `FUN_00450e70 @0x450f3e` fills by loading
    # `data/f0%ct%d-0.dat` for %d = 0..11 — the language digit patched in at
    # [7], so English loads `f00t0-0.dat` .. `f00t11-0.dat` (the literal is
    # plainly `data/f00t%d-0.dat` in both exes — popTB 0x57c6b0, D3D file
    # offset 0x19a6dd — with byte [7] overwritten after the sprintf; it is not
    # scrambled, it was only read as "font" by eye. FUN_0041e7c0/FUN_0041e790
    # are the file table's batch unload/load). D3DPopTB's file-load
    # table names the same files (`data\f00t<n>-0.dat` -> bank `0x87cbd0 + 4n`,
    # docs/formats/menu-system.md §5). CORRECTED 2026-10-14: this converter used
    # to read `data/font<n>-0.dat`, which ship in the same folder but which
    # neither exe loads — they are a different cut (108 of font 3's 224 glyphs
    # differ in size from f00t3's). The unit-count paint picks the index at
    # `0x004048e4-0x00404912`:
    #
    #     idx = (count < 100 and screen_h >= 480) ? 4 : 6
    #     idx += 1 when the player's byte at 0x0088609d has bit 7 set, which
    #            also switches the count itself from 0x00886187 to 0x00886199
    #
    # so 4/5 and 6/7 are a pair of COUNT SOURCES at each width, not a
    # normal/pressed pair. font6/7 are visibly the condensed cut — which is a
    # prediction the files never state and it holds: the engine reaches for
    # index 6 exactly when three digits have to fit in the same cell.
    font_dir = os.path.join(out, "ui_fonts")
    os.makedirs(font_dir, exist_ok=True)
    fonts = {}
    lang = 0                                  # the digit FUN_00450e70 patches in
    for idx in range(12):
        for cand in ("f0%dt%d-0.dat" % (lang, idx), "F0%dT%d-0.DAT" % (lang, idx)):
            fp = os.path.join(data, cand)
            if os.path.exists(fp):
                break
        else:
            raise SystemExit("panel font %d: data/f0%dt%d-0.dat is missing — the "
                             "engine loads it, so the conversion cannot be complete"
                             % (idx, lang, idx))
        fb = SpriteBank(fp)
        glyphs = []
        for i in range(len(fb)):
            w, h, rgba = fb.to_rgba(i, pal)
            glyphs.append((i, w, h, rgba))
        strip_w = sum(g[1] + PAD for g in glyphs) or 1
        strip_h = max([g[2] for g in glyphs] + [1])
        buf = bytearray(strip_w * strip_h * 4)
        rects, x = {}, 0
        for i, w, h, rgba in glyphs:
            if w and h:
                for yy in range(h):
                    d = (yy * strip_w + x) * 4
                    s = yy * w * 4
                    buf[d:d + w * 4] = rgba[s:s + w * 4]
            rects[str(i)] = [x, 0, w, h]
            x += w + PAD
        write_png(os.path.join(font_dir, "font%d.png" % idx), strip_w, strip_h,
                  bytes(buf))
        fonts[str(idx)] = {
            "image": "font%d.png" % idx, "size": [strip_w, strip_h],
            "source": os.path.basename(fp), "first_char": 32,
            "line_height": strip_h, "rects": rects,
        }
    with open(os.path.join(font_dir, "fonts.json"), "w") as f:
        json.dump({"source": "data/f00t<n>-0.dat, PSFB banks (f0%ct%d-0.dat, language 0)",
                   "table": "popTB.exe 0x00865168",
                   "fonts": fonts}, f)
    print("fonts: %d banks in %s" % (len(fonts), font_dir))

    # --- The title screen -------------------------------------------------------
    # A patched copy can lack it; the front end draws its own backgrounds.
    if not all(os.path.isfile(os.path.join(data, f)) for f in ("BACKPIC.DAT", "BACKPAL.DAT")):
        print("skip menu_bg.png: no BACKPIC.DAT / BACKPAL.DAT in this copy")
        return 0
    pic = open(os.path.join(data, "BACKPIC.DAT"), "rb").read()
    bpal = load_palette(os.path.join(data, "BACKPAL.DAT"))
    W, H = 640, 480
    if len(pic) >= W * H:
        buf = bytearray(W * H * 4)
        for i in range(W * H):
            r, g, b = bpal[pic[i]]
            buf[i * 4:i * 4 + 4] = bytes((r, g, b, 255))
        write_png(os.path.join(out, "menu_bg.png"), W, H, buf)
        print("menu_bg.png: 640x480 title screen")
    return 0


if __name__ == "__main__":
    sys.exit(main())
