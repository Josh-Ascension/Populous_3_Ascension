#!/usr/bin/env python3
"""The Undiscovered Worlds FRONT END (D3DPopTBUW.exe) -> gamedata/uw_frontend.json
+ gamedata/uw_fe_art/.

    tools/convert_uw_front_end.py <path-to-extracted-game> [gamedata-dir]

Decode: docs/formats/menu-system.md §13 and docs/formats/uw-exe.md §4.3. Every
address below is D3DPopTBUW.exe's; the base twin is named where it helps.

The expansion's front end is the base one (tools/convert_menus.py) relinked,
with its records and a handful of routines changed. This script reads the UW
image with convert_menus' own parsers, checks every code site it relies on by
its BYTES (_expect), and writes what ui/TitleScreen.gd needs to draw it:

  * the 22 menus (table 0x5989c0, base 0x5d9c98) and their field diff against
    the base records;
  * menu 0's on-open 0x4fddd0: un-hide every item, then HIDE (`or [rec], 3`)
    New Game, Tutorial, Rolling Demo, Credits and Coming Soon, and stack
    Single Level, Load Game, Multiplayer, Options, Quit from 0x4aaa;
  * the title opener 0x500d30 (background 0, menu 0), and process_fenew's
    UW-only re-entry branch 0x46e6ac: every entry to state 7 after the first
    (static [0x5a4d4c] = 1 is spent on the boot entry) opens menu 15, the
    Single Level list, unless the level just played was a network game
    ([0x5a4d44], set from [0x9ca4d9] & 8 by the level loader at 0x499ca2);
  * the background table 0x595ed8 (feMDbackg0/1) and logo table 0x595fa8
    (English row feMDlgspen/feMDlgsden), the logo's centre row 64 (0x40,
    base 60) and the logo routine 0x470860, which draws the TM (entry 1) at
    x0 + w0 and AGAIN at (x0 + 270, y0 + 103) — 285 French, 293 German, 275
    Spanish;
  * the draw order: 0x46fcaf runs the text pass (0x401580) and the logo
    (0x470860) BEFORE the pointer's glow, so in UW the glow shades the text
    and the logo (base 0x459100 draws them after it);
  * the version line's builder 0x4fe120 (registry default 1.2, "Feb 19 1999",
    "11:11:36");
  * the Single Level list: the scan 0x4fe430 (levels 30..253, 56..78 REMAPPED
    through a jump table so the twelve campaign maps come out in their
    numbered order), the header probe 0x499e50 (the .VER byte must be >= 10;
    the list keeps a level whose number is < 0x4f and whose every computer
    script number is < 0x50), the label formatter 0x4fe7e0's level -> (number,
    name id) cases, and the list as it comes out of the shipped LEVLUW;
  * the Load list's slot prefix (0x4fedb0: MDSGAM, 0x5a4094);
  * the list pane: FUN_00459580's 9-slice over feboxes.spr frames 0..10,
    GHOST-blitted on the front end (0x459e70 through feghost<n>.dat, because
    state 7's init clears [0x5fc9f4] bit 8, 0x46e68e / base 0x457c97).

Art (palette INDICES, R=G=B=index, as convert_menus writes fe_art): back<n>,
pal<n>, fade<n>, ghost<n> (256x256: row = sprite texel, column = frame index),
logo, logo_shadow, glow, pointer, slider, slider_igm, boxes.

Nothing here is hand-edited (CLAUDE.md rule 3); rerun this script instead.
"""
import json
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import convert_menus as cm  # noqa: E402
from popdata import SpriteBank, load_palette, write_png  # noqa: E402

UW_EXE = 'D3DPopTBUW.exe'
BASE_EXE = 'D3DPopTB.exe'
UW_MENU_TABLE = 0x005989c0
MENU0_ON_OPEN = 0x004fddd0
MENU0_ON_OPEN_END = 0x004fde73        # its `ret`
TITLE_OPEN = 0x00500d30               # base 0x4c5cd0
BG_LOADER = 0x004704b0                # base 0x459940
OPEN_MENU = 0x00471000                # base 0x45a3c0
REENTRY = 0x0046e6ac                  # the UW-only "open menu 15" branch
REENTRY_FLAG = 0x005a4d4c             # static 1: spent on the boot entry
NETWORK_FLAG = 0x005a4d44             # last level was a network game
FE_BACKGROUND_TABLE = 0x00595ed8      # base 0x5d71f0
FE_LOGO_TABLE = 0x00595fa8            # base 0x5d72c0
LOGO_ROUTINE = 0x00470860
DRAW_ROUTINE_CALLS = 0x0046fcaf       # inside 0x46fbd0 (base 0x459100)
VERSION_BUILDER = 0x004fe120
STRING_PTRS = 0x00aa0ad0              # lang00 string-pointer array (runtime)
SCAN = 0x004fe430
PROBE = 0x00499e50
FILL = 0x004fe5a0
FORMATTER = 0x004fe7e0
LOAD_SLOTS = 0x004fedb0
SLOT_PREFIX = 0x005a4094
GHOST_BLIT = 0x00459e70               # base, the front end's pane blit

# The base exe's own Single Level twin scans 1..253 with no remap
# (0x4c3990); kept here only to say so in the json.
BASE_SCAN = 0x004c3990


def _expect(img, va, want, what):
    got = img.read(va, len(want))
    if got != want:
        raise ValueError('%s at 0x%08x: %s, expected %s'
                         % (what, va, got.hex(), want.hex()))


def _rel(img, va):
    return va + 5 + struct.unpack('<i', img.read(va + 1, 4))[0]


def _wstr(img, va, limit=128):
    return img.read(va, limit).decode('utf-16-le', 'replace').split('\0')[0]


def parse_menu0_open(img):
    """0x4fddd0: a load of [0x5989c8] (menu 0's item list), the un-hide loop
    (clearing the low two bits of the item flags over every item), then per item either
    a load of item pointer [eax + 8k+4] then ORing 3 into its flags (HIDE and make unselectable)
    or a load of item pointer [eax + 8k+4] then storing fy at +0x14 (its row)."""
    _expect(img, MENU0_ON_OPEN, b'\xa1' + struct.pack('<I', UW_MENU_TABLE + 8),
            "menu 0's list pointer load")
    _expect(img, MENU0_ON_OPEN + 0x16, b'\x83\x21\xfc', 'the un-hide-everything loop')
    code = img.read(MENU0_ON_OPEN, MENU0_ON_OPEN_END - MENU0_ON_OPEN + 1)
    if code[-1] != 0xc3:
        raise ValueError('menu 0 on-open does not end where expected')
    hide, rows = [], []
    i = 0x21
    while i < len(code) - 1:
        # a1 <list ptr> ; 8b 48|50 XX ; (83 09|0a 03) | (c7 41|42 14 imm32)
        if code[i] == 0xa1 and code[i + 5] == 0x8b and code[i + 6] in (0x48, 0x50):
            reg = 1 if code[i + 6] == 0x48 else 2          # ecx / edx
            off = code[i + 7]
            if (off - 4) % 8:
                raise ValueError('menu 0 item at +0x%x is not a record pointer' % off)
            k = (off - 4) // 8
            j = i + 8
            if code[j:j + 3] == bytes((0x83, 0x08 | reg, 0x03)):
                hide.append(k)
                i = j + 3
                continue
            if code[j] == 0xc7 and code[j + 1] == 0x40 | reg and code[j + 2] == 0x14:
                rows.append([k, struct.unpack_from('<i', code, j + 3)[0]])
                i = j + 7
                continue
            raise ValueError('menu 0 on-open: unknown store at 0x%08x' % (MENU0_ON_OPEN + j))
        i += 1
    return {'unhide_all': True, 'hide': hide, 'rows': rows}


def parse_title_open(img):
    """0x500d30: a store of 1 to [0x5a4d1c], then 0x4704b0(BG) is called, then
    0x471000(MENU) is called (base 0x4c5cd0, byte for byte bar addresses)."""
    _expect(img, TITLE_OPEN, b'\xc7\x05\x1c\x4d\x5a\x00\x01\x00\x00\x00\x6a',
            'the title opener')
    if _rel(img, TITLE_OPEN + 12) != BG_LOADER:
        raise ValueError('the title opener does not load a background')
    _expect(img, TITLE_OPEN + 17, b'\x83\xc4\x04\x6a', 'the menu push')
    if _rel(img, TITLE_OPEN + 22) != OPEN_MENU:
        raise ValueError('the title opener does not open a menu')
    return img.read(TITLE_OPEN + 11, 1)[0], img.read(TITLE_OPEN + 21, 1)[0]


def parse_reentry(img):
    """0x46e6ac, right after the front-end set-up 0x46f210:

        if byte[0x5a4d44] != 0: skip            ; a network game: stay
        if dword[0x5a4d4c] != 0: spend           ; the boot entry
        0x471000(0xf) ; ... goto skip            ; open menu 15
      spend: dword[0x5a4d4c] = 0
    """
    _expect(img, REENTRY, b'\x80\x3d' + struct.pack('<I', NETWORK_FLAG) + b'\x00\x75',
            'the network-game test')
    _expect(img, REENTRY + 9, b'\x83\x3d' + struct.pack('<I', REENTRY_FLAG) + b'\x00\x75',
            'the first-entry test')
    _expect(img, REENTRY + 0x12, b'\x6a', 'the menu push')
    if _rel(img, REENTRY + 0x14) != OPEN_MENU:
        raise ValueError('the re-entry branch does not open a menu')
    _expect(img, REENTRY + 0x1e, b'\xc7\x05' + struct.pack('<I', REENTRY_FLAG) + b'\x00\x00\x00\x00',
            'the first-entry flag clear')
    _expect(img, 0x00499ca2, b'\xc6\x05' + struct.pack('<I', NETWORK_FLAG) + b'\x01',
            'the loader setting the network flag')
    return {'menu': img.read(REENTRY + 0x13, 1)[0],
            'first_entry_flag_static': img.s32(REENTRY_FLAG),
            'network_flag_static': img.read(NETWORK_FLAG, 1)[0],
            'call': '0x%08x' % REENTRY,
            'what': 'every entry to state 7 after the first opens this menu '
                    'over the title, unless the level just played was a network game'}


def parse_logo(img):
    """0x4706e0 (base 0x459b70) places entry 0: x = W/2 - w/2, y = 0x40 - h/2;
    0x470860 draws it, the TM (entry 1) at x0 + w0 (language 11: 16 rows
    lower) and the TM again at (x0 + dx, y0 + 0x67), dx by language."""
    _expect(img, 0x0047079e - 5, b'\xb9\x40\x00\x00\x00', 'the logo row load')
    _expect(img, 0x0047080f, b'\xb9\x40\x00\x00\x00', 'the logo shadow row load')
    centre_y = img.s32(0x0047080f + 1)
    _expect(img, 0x004708d1, b'\x83\xfe\x01\x74\x11\x83\xfe\x02\x74\x13\x83\xfe\x04\x74\x15\xba',
            'the second mark language switch')
    dx = {'default': img.s32(0x004708e0 + 1), '1': img.s32(0x004708e7 + 1),
          '2': img.s32(0x004708ee + 1), '4': img.s32(0x004708f5 + 1)}
    _expect(img, 0x004708fa, b'\xb9', 'the second mark row')
    dy = img.s32(0x004708fb)
    _expect(img, 0x00470888, b'\x83\x3d\xe2\x9a\x9c\x00\x0b', 'the TM language test')
    _expect(img, 0x004708be, b'\x83\xc0\x10', 'the language-11 TM drop')
    return {'centre_y': centre_y, 'tm_second': {'dx': dx, 'dy': dy, 'entry': 1},
            'tm_lang11_dy': img.read(0x004708c0, 1)[0]}


def parse_draw_order(img):
    """0x46fcaf: calls 0x401580 (text pass, base 0x4fdbc0), 0x470860
    (logo), 0x401d60 (base 0x4fe260), 0x402ac0 (double-byte
    languages only) — then the glow at 0x46fcc3 (base 0x4591dd)."""
    want = [0x00401580, LOGO_ROUTINE, 0x00401d60, 0x00402ac0]
    for k, t in enumerate(want):
        va = DRAW_ROUTINE_CALLS + 5 * k
        if img.read(va, 1) != b'\xe8' or _rel(img, va) != t:
            raise ValueError('draw routine call %d at 0x%08x' % (k, va))
    _expect(img, DRAW_ROUTINE_CALLS + 20, b'\xf6\x05\xb4\xa8\x9a\x00\x20',
            'the glow\'s mouse-mode test')
    return {'text_and_logo_before_glow': True}


def parse_version(img, strings):
    """0x4fe120: swprintf(buf, FMT, strtab[N], major, minor, DATE, TIME); the
    registry reader 0x438d90 starts from (1, 2) (stores of 1 and 2 through two pointers)
    and its key names the expansion (0x5a3d58), which GOG's regs.cmd does
    not write — so the default prints."""
    _expect(img, 0x004fe14d, b'\xc7\x44\x24\x0c\x01\x00\x00\x00\xc7\x44\x24\x08\x02\x00\x00\x00',
            'the version defaults')
    _expect(img, 0x00438dc7, b'\xc7\x06\x01\x00\x00\x00\xc7\x07\x02\x00\x00\x00',
            'the registry reader defaults')
    _expect(img, 0x004fe172, b'\xa1', 'the version label load')
    slot = img.u32(0x004fe173)
    if (slot - STRING_PTRS) % 4:
        raise ValueError('version label pointer 0x%08x' % slot)
    sid = (slot - STRING_PTRS) // 4
    _expect(img, 0x004fe177, b'\x68', 'the time push')
    _expect(img, 0x004fe17c, b'\x68', 'the date push')
    _expect(img, 0x004fe187, b'\x68', 'the format push')
    return {'string_id': sid,
            'label': strings[sid] if 0 <= sid < len(strings) else '',
            'format': _wstr(img, img.u32(0x004fe188)),
            'date': _wstr(img, img.u32(0x004fe17d)),
            'time': _wstr(img, img.u32(0x004fe178)),
            'version_default': [1, 2],
            'registry_key': img.cstr(img.u32(0x005a3d58), 96),
            'style': 9}


def parse_scan(img):
    """0x4fe430: for esi = 0x1e .. 0xfd: level = esi, except esi - 0x38 in
    0..0x16 goes through the case bytes 0x4fe548 and jump table 0x4fe514,
    whose cases load a different level (a 32-bit immediate loaded into edi)."""
    _expect(img, SCAN + 7, b'\xbe\x1e\x00\x00\x00', 'the scan start')
    _expect(img, SCAN + 0xc, b'\x8d\x46\xc8\x83\xf8\x16\x77\x0f', 'the remap bound')
    _expect(img, SCAN + 0xcf, b'\x81\xfe\xfd\x00\x00\x00', 'the scan end')
    first, last = img.read(SCAN + 8, 1)[0], img.u32(SCAN + 0xd1)
    lo = (-struct.unpack('<b', img.read(SCAN + 0xe, 1))[0]) & 0xff
    span = img.read(SCAN + 0x11, 1)[0]
    cases = img.read(0x004fe548, span + 1)
    order = []
    remap = {}
    for esi in range(first, last + 1):
        lvl = esi
        if 0 <= esi - lo <= span:
            tgt = img.u32(0x004fe514 + 4 * cases[esi - lo])
            if img.read(tgt, 1) == b'\xbf':
                lvl = img.u32(tgt + 1)
                remap[str(esi)] = lvl
            elif img.read(tgt, 2) != b'\x8b\xfe':
                raise ValueError('scan case at 0x%08x' % tgt)
        order.append(lvl)
    return {'first': first, 'last': last, 'remap': remap, 'order': order,
            'base_scan': '0x%08x scans 1..253 with no remap' % BASE_SCAN}


def parse_probe_rules(img):
    """The header probe 0x499e50 and the fill 0x4fe5a0's filter."""
    _expect(img, 0x00499f8c, b'\x3c\x0a\x73\x0c', 'the .VER version test')
    _expect(img, 0x0049a007, b'\xbb\x50\x00\x00\x00', 'the script number limit')
    _expect(img, 0x004fe691, b'\x66\x3d\x4f\x00\x7d\x3c', 'the single-level number limit')
    _expect(img, 0x004fe6a0, b'\x66\x3d\x50\x00\x7c\x2d', 'the multiplayer number limit')
    _expect(img, 0x004ff46e, b'\x68\x19\xfc\xff\xff', 'the single-level filter -999')
    return {'min_version': img.read(0x00499f8d, 1)[0],
            'script_limit': img.u32(0x0049a008),
            'single_level_below': img.read(0x004fe693, 1)[0],
            'multiplayer_from': img.read(0x004fe6a2, 1)[0],
            'filter': -999,
            'what': 'a level is listed when its LEVLUW header and .VER load, the '
                    '.VER byte is >= min_version, every computer script number '
                    'hdr[0x59+k] (k < hdr[0x58]) is < script_limit, and its number '
                    'is < single_level_below'}


def parse_formatter(img):
    """0x4fe7e0: a decrement, then an unsigned compare against 0x8a (above takes the default), case byte
    [ecx + 0x4fed20], jump table 0x4fec0c. A case loads edi = the printed
    number (`bf imm32`, absent for the three tutorial-ish names) and esi = the
    string id (`be imm32`; >= 5000 is lang00UW)."""
    _expect(img, FORMATTER + 0x23, b'\x49\x81\xf9\x8a\x00\x00\x00', 'the case bound')
    _expect(img, FORMATTER + 0x32, b'\x8a\x81\x20\xed\x4f\x00\xff\x24\x85\x0c\xec\x4f\x00',
            'the case dispatch')
    out = {}
    for lvl in range(1, 0x8c):
        tgt = img.u32(0x004fec0c + 4 * img.read(0x004fed20 + lvl - 1, 1)[0])
        num = None
        sid = None
        p = tgt
        for _ in range(2):
            op = img.read(p, 1)
            if op == b'\xbf':
                num = img.u32(p + 1)
                p += 5
            elif op == b'\xbe':
                sid = img.u32(p + 1)
                p += 5
        if sid is not None:
            out[str(lvl)] = [num, sid]
    w = _wstr(img, 0x005d9be0)
    return {'cases': out, 'format': w, 'format_double_byte': _wstr(img, 0x005d9bf4)}


def parse_load(img):
    """The Load list's builder 0x4fedb0 (menu 3's on-open 0x4fefa0 calls it)
    formats each slot from the MDSGAM prefix (base SAVGAM)."""
    if _rel(img, 0x004fefc0) != LOAD_SLOTS:
        raise ValueError("menu 3's on-open does not build the slot list")
    _expect(img, 0x004fee4d, b'\x68' + struct.pack('<I', SLOT_PREFIX), 'the slot prefix push')
    return {'slot_prefix': img.cstr(SLOT_PREFIX)}


def parse_pane(base_img):
    """FUN_00459580 (base; the UW twin is the same routine): frame per tile."""
    _expect(base_img, 0x004595d0, b'\xbd\x01\x00\x00\x00', 'the top-left frame')
    _expect(base_img, 0x00459600, b'\xbd\x04\x00\x00\x00', 'the top-right frame')
    _expect(base_img, 0x00459612, b'\xbd\x09\x00\x00\x00', 'the bottom-right frame')
    _expect(base_img, 0x0045963e, b'\xbd\x05\x00\x00\x00', 'the right edge frame')
    _expect(base_img, 0x0045964b, b'\xbd\x03\x00\x00\x00', 'the top edge frame')
    _expect(base_img, 0x0045966a, b'\xbd\x08\x00\x00\x00', 'the bottom edge frame')
    _expect(base_img, 0x00459678, b'\xf6\x05\xf5\xc9\x5f\x00\x01', 'the hardware-path test')
    _expect(base_img, 0x00457c97, b'\x81\x25\xf4\xc9\x5f\x00\xff\xfe\xff\xff',
            "state 7's clear of the hardware bit")
    return {'frames': {'fill': 0, 'top_left': 1, 'top_odd': 2, 'top_even': 3,
                       'top_right': 4, 'right': 5, 'bottom_left': 6,
                       'bottom_odd': 7, 'bottom_even': 8, 'bottom_right': 9,
                       'left': 10},
            'blit': 'ghost', 'ghost_index': 'ghost[texel * 256 + frame]'}


def pane_frame(c, r, cols, rows):
    """FUN_00459580's frame for tile (c, r) of a cols x rows pane."""
    if c == 0:
        if r == 0:
            return 1
        return 6 if rows - r - 1 < 1 else 10
    if cols - c == 1:
        if r == 0:
            return 4
        return 9 if rows - r == 1 else 5
    if r == 0:
        return 3 if c & 1 == 0 else 2
    if rows - r == 1:
        return 8 if c & 1 == 0 else 7
    return 0


def single_level_list(root, scan, rules, fmt, uw_strings):
    """The list the shipped LEVLUW produces, by the decoded rules."""
    d = os.path.join(root, 'levluw')
    names = {n.lower(): n for n in os.listdir(d)}
    rows = []
    for lvl in scan['order']:
        hdr = names.get('levl2%03d.hdr' % lvl)
        ver = names.get('levl2%03d.ver' % lvl)
        if hdr is None or ver is None:
            continue
        vb = open(os.path.join(d, ver), 'rb').read()
        if len(vb) != 0x44 or vb[0] < rules['min_version']:
            continue
        h = open(os.path.join(d, hdr), 'rb').read()
        np = h[0x58]
        if any(h[0x59 + k] >= rules['script_limit'] for k in range(np)):
            continue
        if lvl >= rules['single_level_below']:
            continue
        case = fmt['cases'].get(str(lvl))
        if case is None or case[0] is None or case[1] < 5000:
            raise ValueError('listed level %d has no UW name case' % lvl)
        num, sid = case
        name = uw_strings[sid - 5000] if sid - 5000 < len(uw_strings) else ''
        rows.append({'level': lvl, 'file': 'levl2%03d' % lvl, 'number': num,
                     'name_id': sid, 'text': fmt['format'].replace('%02d', '%02d' % num)
                     .replace('%s', name)})
    return rows


def callback_twins(menus):
    """UW callback -> base twin, through tools/uw_match.py's routine pairing."""
    import uw_match as um
    a, b = um.Code(um.BASE), um.Code(um.UW)
    pairs = um.match(a, b)
    inv = {v: k for k, v in pairs.items()}
    out = {}
    for m in menus:
        for it in m['items']:
            for key in ('callback', 'pick', 'on_open', 'get', 'set', 'refresh', 'activate'):
                v = it.get(key)
                if v and v != '0x00000000':
                    t = inv.get(int(v, 16))
                    out[v] = '0x%08x' % t if t is not None else None
        out[m['back']] = ('0x%08x' % inv[int(m['back'], 16)]
                          if int(m['back'], 16) in inv else None)
    return out


def record_diff(base, uw):
    addr = {'va', 'on_open', 'per_frame', 'callback', 'pick', 'get', 'set',
            'refresh', 'activate'}
    out = []
    for m in range(min(len(base), len(uw))):
        bi, ui = base[m]['items'], uw[m]['items']
        for k in range(max(len(bi), len(ui))):
            if k >= len(bi):
                out.append({'menu': m, 'item': k, 'field': '*added*',
                            'uw': ui[k].get('text', ui[k]['type'])})
                continue
            if k >= len(ui):
                out.append({'menu': m, 'item': k, 'field': '*removed*'})
                continue
            for f in sorted(set(bi[k]) | set(ui[k])):
                if f in addr:
                    continue
                if bi[k].get(f) != ui[k].get(f):
                    out.append({'menu': m, 'item': k, 'type': bi[k]['type'],
                                'text': bi[k].get('text', ''), 'field': f,
                                'base': bi[k].get(f), 'uw': ui[k].get(f)})
    return out


def usable_art(fe_dir, uw_backgrounds, uw_logo, base_backgrounds, base_logo):
    """(backgrounds, logo row, replaced names): the UW title art, with the base
    game's in place of whatever this copy lacks. Some players' copies hold the
    expansion's program and levels but not its feMD* pictures (the community
    1.6 data folder ships none); only the title's look depends on them, so they
    must not stop the conversion. A GOG or Steam copy has them all."""
    have = lambda x: cm.find_case_insensitive(fe_dir, x) is not None
    replaced = []
    bgs = []
    for n, row in enumerate(uw_backgrounds):
        base = base_backgrounds[n] if n < len(base_backgrounds) else row
        if not have(row[0]) and row[0] != base[0] and all(have(x) for x in base):
            replaced.append(row[0])
            row = base
        bgs.append(row)
    # The logo and its shadow are one drawing: replaced together or not at all.
    logo = uw_logo
    if not all(have(x) for x in uw_logo):
        replaced += [x for x in uw_logo if not have(x)]
        logo = base_logo
    return bgs, logo, replaced


def write_art(root, out_dir, backgrounds, logo_row):
    fe_dir = os.path.join(root, 'data', 'fenew')
    art_dir = os.path.join(out_dir, 'uw_fe_art')
    os.makedirs(art_dir, exist_ok=True)
    art = {'backgrounds': [], 'banks': {}}
    for n, names in enumerate(backgrounds):
        paths = [cm.find_case_insensitive(fe_dir, x) for x in names]
        if None in paths:
            continue                      # the table names twelve; two ship
        pic = open(paths[0], 'rb').read()
        if len(pic) != 640 * 480:
            raise ValueError('%s is not 640x480' % paths[0])
        buf = bytearray(640 * 480 * 4)
        for i in range(640 * 480):
            buf[i * 4] = buf[i * 4 + 1] = buf[i * 4 + 2] = pic[i]
            buf[i * 4 + 3] = 255
        write_png(os.path.join(art_dir, 'back%d.png' % n), 640, 480, bytes(buf))
        pal = load_palette(paths[1])
        write_png(os.path.join(art_dir, 'pal%d.png' % n), 256, 1,
                  b''.join(bytes((r, g, b, 255)) for r, g, b in pal))
        for key, path, w, h in (('fade', paths[2], 256, 64), ('ghost', paths[3], 256, 256)):
            raw = open(path, 'rb').read()
            if len(raw) != w * h:
                raise ValueError('%s is not %dx%d' % (path, w, h))
            fb = bytearray(w * h * 4)
            for i in range(w * h):
                fb[i * 4] = fb[i * 4 + 1] = fb[i * 4 + 2] = raw[i]
                fb[i * 4 + 3] = 255
            write_png(os.path.join(art_dir, '%s%d.png' % (key, n)), w, h, bytes(fb))
        art['backgrounds'].append({'index': n, 'image': 'back%d.png' % n,
                                   'palette': 'pal%d.png' % n, 'fade': 'fade%d.png' % n,
                                   'ghost': 'ghost%d.png' % n, 'source': names[0]})
    banks = {'logo': logo_row[0], 'logo_shadow': logo_row[1], 'glow': 'fecursor.spr',
             'pointer': 'fepointe.spr', 'slider': 'feslider.spr',
             'slider_igm': 'igmslidr.spr', 'boxes': 'feboxes.spr'}
    for key, name in banks.items():
        src = cm.find_case_insensitive(fe_dir, name)
        if src is None:
            raise ValueError('front-end bank %s not shipped' % name)
        w, h, rgba, rects = cm.pack_font(SpriteBank(src))
        write_png(os.path.join(art_dir, key + '.png'), w, h, rgba)
        art['banks'][key] = {'image': key + '.png', 'size': [w, h], 'source': name,
                             'rects': rects}
    return art


def bank_names_in_init(img):
    """The banks the UW front-end set-up 0x46f210 loads (`push <name>`)."""
    out = []
    for va in (0x0046f3c1, 0x0046f3f0, 0x0046f41f, 0x0046f49d, 0x0046f4cd):
        _expect(img, va, b'\x68', 'a bank push')
        out.append(img.cstr(img.u32(va + 1)).replace('\\', '/').split('/')[-1].lower())
    return out


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    root = argv[1]
    out = argv[2] if len(argv) > 2 else os.path.join(os.path.dirname(HERE), 'gamedata')
    uw = cm.Image32.from_pe(open(os.path.join(root, UW_EXE), 'rb').read())
    base = cm.Image32.from_pe(open(os.path.join(root, BASE_EXE), 'rb').read())
    strings = cm.lang_strings(os.path.join(root, 'language', 'lang00.dat'))
    uw_strings = cm.lang_strings(os.path.join(root, 'language', 'lang00UW.dat'))
    menus = cm.parse_menus(uw, strings, UW_MENU_TABLE)
    base_menus = cm.parse_menus(base, strings)
    banks = bank_names_in_init(uw)
    if banks != ['fecursor.spr', 'fepointe.spr', 'feboxes.spr', 'feslider.spr', 'igmslidr.spr']:
        raise ValueError('UW front-end banks %s' % banks)
    bgs = cm._name_table(uw, FE_BACKGROUND_TABLE, 16, 4)
    logos = cm._name_table(uw, FE_LOGO_TABLE, 8, 2)
    bg, menu = parse_title_open(uw)
    scan = parse_scan(uw)
    rules = parse_probe_rules(uw)
    fmt = parse_formatter(uw)
    t3 = [it for it in menus[0]['items'] if it['type'] == 3]
    if len(t3) != 1 or t3[0]['callback'] != '0x%08x' % VERSION_BUILDER:
        raise ValueError('UW menu 0 version line')
    fe = {
        'source': 'D3DPopTBUW.exe front end, read by tools/convert_uw_front_end.py; '
                  'decode in docs/formats/menu-system.md §13',
        'menu_table': '0x%08x' % UW_MENU_TABLE,
        'menus': menus,
        'base_diff': record_diff(base_menus, menus),
        'callback_twins': callback_twins(menus),
        'menu0_open': parse_menu0_open(uw),
        'title': {'background': bg, 'menu': menu},
        'reentry': parse_reentry(uw),
        'backgrounds': bgs,
        'logos': logos,
        'logo': parse_logo(uw),
        'draw': parse_draw_order(uw),
        'version_label': dict(t3[0], **parse_version(uw, strings)),
        'single_level': {
            'menu': 15, 'scan': scan, 'rules': rules, 'formatter': fmt,
            'title_none_string': (0x00aa0ffc - STRING_PTRS) // 4,
            'list': single_level_list(root, scan, rules, fmt, uw_strings),
        },
        'load': parse_load(uw),
        'pane': parse_pane(base),
        'banks': banks,
    }
    _expect(uw, 0x004ff55a, b'\xa1\xfc\x0f\xaa\x00', "the list title's 'None' load")
    art_bgs, art_logo, replaced = usable_art(
        os.path.join(root, 'data', 'fenew'), bgs, logos[0],
        cm._name_table(base, cm.FE_BACKGROUND_TABLE_VA, 16, 4),
        cm._name_table(base, cm.FE_LOGO_TABLE_VA, 8, 2)[0])
    if replaced:
        print('uw front end: this copy lacks %s; the base title art is used instead'
              % ', '.join(replaced))
    if art_logo != logos[0]:
        # The second TM follows the UW logo's own "Undiscovered Worlds" line.
        fe['logo'].pop('tm_second', None)
    fe['art'] = write_art(root, out, art_bgs, art_logo)
    rows = fe['single_level']['list']
    if [r['number'] for r in rows] != list(range(1, 13)):
        raise ValueError('single level list numbers %s' % [r['number'] for r in rows])
    path = os.path.join(out, 'uw_frontend.json')
    with open(path, 'w') as f:
        json.dump(fe, f, indent=1, sort_keys=True)
        f.write('\n')
    print('uw front end: %d menus, %d record diffs, %d single levels -> %s'
          % (len(menus), len(fe['base_diff']), len(rows), path))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
