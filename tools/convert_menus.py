#!/usr/bin/env python3
"""The engine's MENU TABLE and front-end fonts -> gamedata/menus.json + gamedata/fe_fonts/.

    tools/convert_menus.py <path-to-extracted-game> [gamedata-dir]

Decode: docs/formats/menu-system.md. Every address below is D3DPopTB.exe
(the GOG executable); popTB.exe twins are in the doc.

THE MENUS ARE A TABLE, NOT CODE (same lesson as the side panel's element
array). `0x005d9c98` is an array of 32-byte menu entries, terminated by
0x80000000 in its first dword:

    +0x00  -           (0x80000000 terminates the table)
    +0x04  int32       item count       (computed at init, FUN_00459f40)
    +0x08  ptr         item LIST: (int32 type, ptr record) pairs, terminated
                       by type 0x80000000
    +0x0c  code*       the menu's BACK callback (ESC and the "Back" button
                       both call it, FUN_004c3970)
    +0x10  int32       keyboard-selected item index   } runtime
    +0x14  int32       selected list-box row, -1      }
    +0x18  int32       count of type-6/7 items        }
    +0x1c  ptr         their indices                  }

Menu 16 is the IN-GAME PAUSE MENU (opened by FUN_00458060 on ESC).

Item types this converter decodes (the rest are listed by type only):

    1  menu header, 16 bytes: +0x04 ON-OPEN callback, +0x08 per-frame callback
    2  text label, 44 bytes  (drawn in the slot's variant 2 font + shadow bit)
    4  button that opens another menu, 44 bytes, +0x28 = menu index
    5  button with a callback, 44 bytes, +0x28 = code address

Button record (types 4/5), as FUN_0045b6e0's draw case 0x45b9bb hands it to
FUN_004fe730:

    +0x00  u32   flags: bit 0 hidden, bit 1 unselectable (FUN_00459f40)
    +0x04  12 B  RUNTIME: the measured text box and the hover flag
    +0x10  s32   x as a 16.16 fraction of the screen width
    +0x14  s32   y as a 16.16 fraction of the screen height (the TOP of the text)
    +0x18  s16,s16  anchor: 1 = add half the screen, 2 = add the screen - 1
    +0x1c  s16,s16  align:  1 = subtract half the text, 2 = the whole text
    +0x20  s32   font SLOT (index into the slot table below)
    +0x24  s32   lang00.dat string index
    +0x28  s32   submenu index (type 4) / callback (type 5)

Label record (type 2): +0x04 fx, +0x08 fy, +0x0c anchor, +0x10 align,
+0x14 slot, +0x18 style select, +0x1c string, +0x20 wrap width (px),
+0x24 line step (px), +0x28 callback.

FONT SLOTS, `0x005d5d78`, 24 bytes each until 0x80000000: five font ids, one
per drawing VARIANT (FUN_004fdb10): 0 normal, 1 HIGHLIGHT (hovered / keyboard
selected, FUN_004fe4b0), 2 "lo" (style bit 3 — labels and the active tab),
3 "ti" (style bit 2), 4 the shadow font. Slot 2 is {6, 7, 8, 9, 10}.

FONT DESCRIPTORS, `0x005d5b08`, 48 bytes each until a name starting '#':

    +0x00  char*  Western-European file    (language byte 0x89bc6a not 7/8)
    +0x04  char*  Eastern-European file    (== 7)
    +0x08  char*  Russian file             (== 8)
    +0x0c..+0x14  the double-byte (Japanese/Chinese) fonts, languages 9..11
    +0x18  u32    1 = a SHADOW font: never drawn by the main text pass
                  (FUN_004fdbc0 skips it); FUN_004fe070 redraws style-bit-0
                  text in it, and only the FRONT END calls FUN_004fe070
    +0x1c  s32    the shadow font paired with this one
    +0x20..       runtime (loaded bank, max glyph w/h)

The font FILES are ordinary PSFB banks (`data/fenew/*.spr`, 224 glyphs, glyph
= char - 32, clamped to the bank — FUN_004fe270). They are written as palette
INDEX images plus a sheet of palettes (`fe_fonts/palettes.png`: row 0 is the
front end's `fenew/fepal0.dat`, then one row per in-game `pal0-<theme>`); the
front end draws them in fepal0 (matched against the 1080p let's play's options
screen: normal dark olive, highlight cream, "lo" gold). ui/BitmapFont.gd
colours them on load.

IN A LEVEL the text pass does not use them: FUN_004fdbc0's menu branch swaps
each font for an IN-GAME one (parse_ingame_fonts below; slot 2 -> f00t9), which
this script also writes, to `gamedata/ig_fonts/` in the same indexed form.
docs/formats/menu-system.md §5, decoded 2026-10-14.

Nothing here is hand-edited (CLAUDE.md rule 3); rerun this script instead.
"""

import json
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import SpriteBank, load_palette, write_png  # noqa: E402

MENU_TABLE_VA = 0x005d9c98
MENU_STRIDE = 0x20
FONT_SLOT_VA = 0x005d5d78
FONT_SLOT_STRIDE = 0x18
FONT_DESC_VA = 0x005d5b08
FONT_DESC_STRIDE = 0x30
TERMINATOR = 0x80000000
PAUSE_MENU = 16
# What the pause menu must hold, checked against the bytes on every run: a
# decode that silently drifts to another table would otherwise still emit a
# well-formed file.
PAUSE_STRINGS = [303, 310, 311, 326, 434, 1191, 251, 328]
# Strings the menu CODE draws that no record names: 231 "Paused", which the
# pause command (FUN_00479f00 case 10, 0x47a23e) copies into the bottom-right
# message line drawn by FUN_00523200.
CODE_STRINGS = [231]
# ...and the value words the Options toggles draw (draw case 0x45d26c picks a
# pair by the record's kind: 235/236 Yes/No, 233/234 On/Off, 265/266
# High/Low) plus 331 "None", a type-8 item's empty value (0x45ca66).
CODE_STRINGS += [233, 234, 235, 236, 265, 266, 331]
PAD = 1
# The pause menu's ON-OPEN callback (header +0x04, 0x004581f0) decides which
# items show. Its level test is a switch on `[0x89c6dd] - 1` (the level
# number), cases 0..0x4e through the byte table 0x0045838c into the four-entry
# jump table 0x0045837c; a case reaching 0x00458266 (a load of 1 into eax) is a level
# that gets the FULL menu. Read here rather than copied out by hand.
LEVEL_SWITCH_BYTES_VA = 0x0045838c
LEVEL_SWITCH_JUMPS_VA = 0x0045837c
LEVEL_SWITCH_CASES = 0x4f
FULL_MENU_TARGET_VA = 0x00458266
# The Undiscovered Worlds exe's twin of that callback is 0x0046ec60
# (D3DPopTBUW.exe; docs/formats/uw-exe.md §5 item 11). Same switch on its level
# word [0x9ca555] (the base 0x89c6dd moved +0x12de78), byte table 0x0046edec,
# jump table 0x0046eddc — but there is no load of 1 into eax any more: the out-of-
# range `ja` and all four jump-table entries land on 0x0046ecd4, the network
# test that opens the full-menu path. So in the UW build every level number
# gets the full menu (still refused for a network game, 0x46ecd4, and for
# level 79, 0x46ece1). Read from the bytes, never written in by hand.
UW_LEVEL_SWITCH_VA = 0x0046ecb8
UW_LEVEL_SWITCH_CODE = bytes.fromhex(
    '0fbf0555a59c00'      # a sign-extended 16-bit load of [0x9ca555]
    '48'                  # a decrement
    '83f84e'              # a compare with 0x4e
    '77'                  # an unsigned above-jump, rel8 (operand read below)
)
UW_LEVEL_SWITCH_BYTES_VA = 0x0046edec
UW_LEVEL_SWITCH_JUMPS_VA = 0x0046eddc
UW_FULL_MENU_PATH_VA = 0x0046ecd4
UW_FULL_MENU_PATH_CODE = bytes.fromhex('f605d9a49c0008')   # a byte test of [0x9ca4d9] against 8
UW_LEVEL_79_VA = 0x0046ece1
UW_LEVEL_79_CODE = bytes.fromhex('66833d55a59c004f0f84')  # a 16-bit compare of [0x9ca555] with 0x4f; jump when equal


# --- a minimal PE reader (no pefile dependency, like convert_spell_table) ---

def sections(blob):
    pe_off = struct.unpack_from('<I', blob, 0x3c)[0]
    if blob[pe_off:pe_off + 4] != b'PE\0\0':
        raise ValueError('not a PE file')
    n_sec = struct.unpack_from('<H', blob, pe_off + 6)[0]
    opt_size = struct.unpack_from('<H', blob, pe_off + 20)[0]
    image_base = struct.unpack_from('<I', blob, pe_off + 24 + 28)[0]
    tab = pe_off + 24 + opt_size
    out = []
    for i in range(n_sec):
        e = tab + i * 40
        vsize, vaddr, rsize, raddr = struct.unpack_from('<4I', blob, e + 8)
        out.append((image_base + vaddr, max(vsize, rsize), raddr, rsize))
    return out


class Image32:
    """VA-addressed reads over a PE image. `mem` maps VA -> bytes.

    Constructed from a real exe, or (for the self-contained tests) from a dict
    of {base_va: bytes} so the parser can be exercised on synthetic tables.
    """

    def __init__(self, chunks):
        self.chunks = sorted(chunks.items())

    @classmethod
    def from_pe(cls, blob):
        chunks = {}
        for base, size, raddr, rsize in sections(blob):
            data = blob[raddr:raddr + rsize]
            chunks[base] = data + bytes(max(0, size - len(data)))
        return cls(chunks)

    def read(self, va, n):
        for base, data in self.chunks:
            if base <= va and va + n <= base + len(data):
                return data[va - base:va - base + n]
        raise ValueError('VA %08x+%d is not mapped' % (va, n))

    def u32(self, va):
        return struct.unpack('<I', self.read(va, 4))[0]

    def s32(self, va):
        return struct.unpack('<i', self.read(va, 4))[0]

    def cstr(self, va, limit=64):
        b = self.read(va, limit)
        return b.split(b'\0')[0].decode('latin-1')


def lang_strings(path):
    """lang00.dat: UTF-16LE, NUL-separated. The engine indexes the raw split
    (empty strings included) — the string-pointer array at 0x972ba8 is built
    one entry per terminator."""
    if not path or not os.path.exists(path):
        return []
    return open(path, 'rb').read().decode('utf-16-le', errors='replace').split('\0')


def _pair16(v):
    return [struct.unpack('<h', struct.pack('<H', v & 0xffff))[0],
            struct.unpack('<h', struct.pack('<H', (v >> 16) & 0xffff))[0]]


def parse_item(img, typ, rec, strings):
    it = {'type': typ, 'va': '0x%08x' % rec}
    if typ == 1:
        it['on_open'] = '0x%08x' % img.u32(rec + 0x04)
        it['per_frame'] = '0x%08x' % img.u32(rec + 0x08)
    elif typ in (4, 5):
        sid = img.s32(rec + 0x24)
        it.update({
            'flags': img.u32(rec + 0x00),
            'fx': img.s32(rec + 0x10),
            'fy': img.s32(rec + 0x14),
            'anchor': _pair16(img.u32(rec + 0x18)),
            'align': _pair16(img.u32(rec + 0x1c)),
            'font_slot': img.s32(rec + 0x20),
            'string_id': sid,
            'text': strings[sid] if 0 <= sid < len(strings) else '',
        })
        if typ == 4:
            it['submenu'] = img.s32(rec + 0x28)
        else:
            it['callback'] = '0x%08x' % img.u32(rec + 0x28)
    elif typ == 2:
        sid = img.s32(rec + 0x1c)
        it.update({
            'flags': img.u32(rec + 0x00),
            'fx': img.s32(rec + 0x04),
            'fy': img.s32(rec + 0x08),
            'anchor': _pair16(img.u32(rec + 0x0c)),
            'align': _pair16(img.u32(rec + 0x10)),
            'font_slot': img.s32(rec + 0x14),
            'style_select': img.s32(rec + 0x18),
            'string_id': sid,
            'text': strings[sid] if 0 <= sid < len(strings) else '',
            'wrap_width': img.s32(rec + 0x20),
            'line_step': img.s32(rec + 0x24),
            # Called after the label's last line with the y the NEXT line
            # would have had (0x45b948: `step + y`); the boot screen's
            # paragraphs stack themselves with it (0x4c5c30).
            'callback': '0x%08x' % img.u32(rec + 0x28),
        })
    elif typ == 6:
        # The list box (0x5c bytes), read off its draw case 0x45ba3b and the
        # click case 0x45b044 (menu-system.md "The list box"). +0x1c/+0x20
        # (row count, entries), +0x24 (selected row), +0x3c (first shown row)
        # and +0x40/+0x4c (scroll arrow boxes) are runtime.
        it.update({
            'flags': img.u32(rec + 0x00),
            'fx': img.s32(rec + 0x04),
            'fy': img.s32(rec + 0x08),
            'anchor': _pair16(img.u32(rec + 0x0c)),
            'align': _pair16(img.u32(rec + 0x10)),
            'font_slot': img.s32(rec + 0x14),
            'inset': img.s32(rec + 0x18),
            'on_open': '0x%08x' % img.u32(rec + 0x28),
            'pick': '0x%08x' % img.u32(rec + 0x2c),
            'cols': img.s32(rec + 0x30),
            'rows': img.s32(rec + 0x34),
            'visible': img.s32(rec + 0x38),
        })
    elif typ in (8, 10, 11, 12):
        # The value items (menu-system.md §12). They share the button's
        # +0x00..+0x24 (flags, box, hover, fx, fy, anchor, align, slot, label)
        # and draw "%s : <%s>" (or "<%d>" for 12) with the button styles.
        sid = img.s32(rec + 0x24)
        it.update({
            'flags': img.u32(rec + 0x00),
            'fx': img.s32(rec + 0x10),
            'fy': img.s32(rec + 0x14),
            'anchor': _pair16(img.u32(rec + 0x18)),
            'align': _pair16(img.u32(rec + 0x1c)),
            'font_slot': img.s32(rec + 0x20),
            'string_id': sid,
            'text': strings[sid] if 0 <= sid < len(strings) else '',
        })
        if typ == 8:
            # +0x28 wchar* value text (runtime), +0x2c refresh, +0x30 activate.
            it['refresh'] = '0x%08x' % img.u32(rec + 0x2c)
            it['activate'] = '0x%08x' % img.u32(rec + 0x30)
        elif typ == 10:
            # +0x2c the value list (int32 until 0x80000000; flag 0x20 = numbers
            # printed "%d", else lang ids), +0x30 index, +0x34 get, +0x38 set.
            lst, vals = img.u32(rec + 0x2c), []
            for k in range(32):
                v = img.u32(lst + 4 * k) if lst else TERMINATOR
                if v == TERMINATOR:
                    break
                vals.append(struct.unpack('<i', struct.pack('<I', v))[0])
            it['values'] = vals
            if not it['flags'] & 0x20:
                it['value_text'] = [strings[v] if 0 <= v < len(strings) else ''
                                    for v in vals]
            it['index'] = img.s32(rec + 0x30)
            it['get'] = '0x%08x' % img.u32(rec + 0x34)
            it['set'] = '0x%08x' % img.u32(rec + 0x38)
        elif typ == 11:
            # +0x28 value 0/1, +0x2c kind (1 Yes/No, 2 On/Off, 3 High/Low —
            # the draw case 0x45d26c picks the pair), +0x30 get, +0x34 set.
            it['value'] = img.s32(rec + 0x28)
            it['kind'] = img.s32(rec + 0x2c)
            it['get'] = '0x%08x' % img.u32(rec + 0x30)
            it['set'] = '0x%08x' % img.u32(rec + 0x34)
        else:
            # PACKED (init strides it at 53 bytes): +0x28 u8 width, +0x29 ptr,
            # +0x2d max, +0x31 min.
            it['width'] = img.read(rec + 0x28, 1)[0]
            it['max'] = img.s32(rec + 0x2d)
            it['min'] = img.s32(rec + 0x31)
    elif typ == 13:
        # The slider (draw 0x45d498 -> FUN_00459810): no label of its own.
        # +0x1c fx, +0x20 fy, +0x24 anchor, +0x28 align, +0x2c get, +0x30
        # set, +0x34 value 0..0x10000 (+0x04..+0x18 are its runtime boxes).
        it.update({
            'flags': img.u32(rec + 0x00),
            'fx': img.s32(rec + 0x1c),
            'fy': img.s32(rec + 0x20),
            'anchor': _pair16(img.u32(rec + 0x24)),
            'align': _pair16(img.u32(rec + 0x28)),
            'get': '0x%08x' % img.u32(rec + 0x2c),
            'set': '0x%08x' % img.u32(rec + 0x30),
            'value': img.s32(rec + 0x34),
        })
    elif typ == 3:
        # A one-line text the item's own callback fills in (draw case
        # 0x45b958): +0x04 fx, +0x08 fy, +0x0c anchor, +0x10 align, +0x14 font
        # SLOT, +0x18 the runtime text buffer, +0x1c the callback that builds
        # it. Queued with style 9 (0x45b993) — the slot's "lo" cut, shadowed.
        # Menu 0's is the "Version 1.01 @ <date> <time>" line.
        it.update({
            'flags': img.u32(rec + 0x00),
            'fx': img.s32(rec + 0x04),
            'fy': img.s32(rec + 0x08),
            'anchor': _pair16(img.u32(rec + 0x0c)),
            'align': _pair16(img.u32(rec + 0x10)),
            'font_slot': img.s32(rec + 0x14),
            'callback': '0x%08x' % img.u32(rec + 0x1c),
        })
    return it


def parse_menus(img, strings, table_va=MENU_TABLE_VA, max_menus=64,
                max_items=64):
    menus = []
    for m in range(max_menus):
        e = table_va + m * MENU_STRIDE
        if img.u32(e) == TERMINATOR:
            return menus
        lst = img.u32(e + 0x08)
        back = img.u32(e + 0x0c)
        items = []
        if lst:
            for k in range(max_items):
                typ = img.u32(lst + k * 8)
                if typ == TERMINATOR:
                    break
                rec = img.u32(lst + k * 8 + 4)
                items.append(parse_item(img, typ, rec, strings))
            else:
                raise ValueError('menu %d: item list at %08x never terminates'
                                 % (m, lst))
        menus.append({'index': m, 'entry_va': '0x%08x' % e,
                      'list_va': '0x%08x' % lst, 'back': '0x%08x' % back,
                      'items': items})
    raise ValueError('menu table at %08x never terminates' % table_va)


def parse_font_slots(img, va=FONT_SLOT_VA, limit=16):
    out = []
    for i in range(limit):
        e = va + i * FONT_SLOT_STRIDE
        if img.u32(e) == TERMINATOR:
            return out
        out.append([img.s32(e + 4 * k) for k in range(5)])
    raise ValueError('font slot table at %08x never terminates' % va)


ROLE = ['ft', 'hi', 'lo', 'ti', 'sd']


def parse_font_descs(img, va=FONT_DESC_VA, limit=32):
    out = []
    for i in range(limit):
        e = va + i * FONT_DESC_STRIDE
        name_ptr = img.u32(e)
        name = img.cstr(name_ptr)
        if name.startswith('#'):
            return out
        out.append({
            'id': i,
            'file': name.replace('\\', '/').split('/')[-1],
            'file_ee': img.cstr(img.u32(e + 4)).replace('\\', '/').split('/')[-1],
            'file_ru': img.cstr(img.u32(e + 8)).replace('\\', '/').split('/')[-1],
            'shadow': img.u32(e + 0x18) == 1,
            'pair': img.s32(e + 0x1c),
        })
    raise ValueError('font descriptor table at %08x never terminates' % va)


def parse_full_menu_levels(img):
    """Level numbers whose pause menu shows Load/Save/Restart/Quit Level.

    The callback also refuses the full menu for level 0x4f (79) and for a
    network game AFTER this switch (0x458280, 0x45826b) — those are applied by
    the consumer, not folded in here, so this list stays the bytes' own."""
    if img.read(FULL_MENU_TARGET_VA, 5) != b'\xb8\x01\x00\x00\x00':
        raise ValueError('0x%08x is not the expected load of 1 into eax — wrong executable?'
                         % FULL_MENU_TARGET_VA)
    cases = img.read(LEVEL_SWITCH_BYTES_VA, LEVEL_SWITCH_CASES)
    out = []
    for i, c in enumerate(cases):
        if img.u32(LEVEL_SWITCH_JUMPS_VA + 4 * c) == FULL_MENU_TARGET_VA:
            out.append(i + 1)
    return out


def parse_full_menu_levels_uw(img):
    """(levels 1..79 whose UW pause menu reaches the full-menu path,
    whether a level number outside 1..79 reaches it too).

    D3DPopTBUW.exe 0x0046ec60 (see UW_LEVEL_SWITCH_VA above). Every
    instruction the reading rests on is checked first."""
    n = len(UW_LEVEL_SWITCH_CODE)
    if img.read(UW_LEVEL_SWITCH_VA, n) != UW_LEVEL_SWITCH_CODE:
        raise ValueError('0x%08x is not the UW level switch — wrong executable?'
                         % UW_LEVEL_SWITCH_VA)
    rel = img.read(UW_LEVEL_SWITCH_VA + n, 1)[0]
    ja_target = UW_LEVEL_SWITCH_VA + n + 1 + (rel - 256 if rel > 127 else rel)
    tail = img.read(UW_LEVEL_SWITCH_VA + n + 1, 15)
    want = (b'\x33\xc9\x8a\x88' + UW_LEVEL_SWITCH_BYTES_VA.to_bytes(4, 'little')
            + b'\xff\x24\x8d' + UW_LEVEL_SWITCH_JUMPS_VA.to_bytes(4, 'little'))
    if tail != want:
        raise ValueError('UW level switch tables are not at 0x%08x / 0x%08x'
                         % (UW_LEVEL_SWITCH_BYTES_VA, UW_LEVEL_SWITCH_JUMPS_VA))
    if img.read(UW_FULL_MENU_PATH_VA, len(UW_FULL_MENU_PATH_CODE)) != UW_FULL_MENU_PATH_CODE:
        raise ValueError('0x%08x is not the network test' % UW_FULL_MENU_PATH_VA)
    if img.read(UW_LEVEL_79_VA, len(UW_LEVEL_79_CODE)) != UW_LEVEL_79_CODE:
        raise ValueError('0x%08x is not the level-79 refusal' % UW_LEVEL_79_VA)
    cases = img.read(UW_LEVEL_SWITCH_BYTES_VA, LEVEL_SWITCH_CASES)
    out = [i + 1 for i, c in enumerate(cases)
           if img.u32(UW_LEVEL_SWITCH_JUMPS_VA + 4 * c) == UW_FULL_MENU_PATH_VA]
    return out, ja_target == UW_FULL_MENU_PATH_VA


# --- the IN-GAME menu text: which bank it is really drawn from (§5) ----------
#
# docs/formats/menu-system.md §5, DECODED 2026-10-14. The text pass
# FUN_004fdbc0 tests the menu-open bit (a byte test of [0x89c66c] against 0x80 at
# 0x4fdc9e) and, in a level, does NOT draw a queued string in the front-end
# font the record names. It switches on the font id:
#
#     0x4fdcab  ecx = ebx - 1; if ecx > 8 (unsigned): DEFAULT
#               eax = byte[ecx + 0x4fe020]; jump through [eax*4 + 0x4fe014]
#
# and every case picks one of the twelve IN-GAME fonts, `data/f00t<n>-0.dat`
# (the panel's font table): D3D hardware path: 0x4297c0(0x985908 + 8n) is called
# (that font's texture-cache object); software path: eax =
# [0x87cbd0 + 4n], then 0x516d30(eax, VTABLE) is called unless it was null. VTABLE is
# 0x591688 for a sprite font (glyphs keep their own colours) or 0x591698 for
# the single-colour path, which takes the queued colour byte instead.
# popTB.exe's twin FUN_0040ab40 makes the same choice ([0x865168 + 4n]).
#
# So the in-game pause/options text is f00t9 for the 33-pixel slot and f00t3
# for the 20-pixel one: its own art (cream body, gold base, a hard black
# shadow at +1,+1), not the front-end cut through some palette. Read here, with
# a check on every instruction the reading depends on.

TEXT_GUARD_VA = 0x004fdc9e           # a byte test of [0x89c66c] against 0x80; zero means the front end
TEXT_SWITCH_VA = 0x004fdcab
INGAME_FONT_BANKS_VA = 0x0087cbd0    # [0x87cbd0 + 4n] = in-game font n's bank
INGAME_FONT_CACHE_VA = 0x00985908    # D3D texture-cache objects, 8 bytes each
INGAME_FONT_COUNT = 12
INGAME_VTABLES = {0x00591688: 'sprite', 0x00591698: 'coloured'}
# The file-load table (stride 0x120): name at +0, then (raw data, bank) at
# +0x10e / +0x112 — so a bank pointer's reference sits 0x112 past its name.
LOAD_NAME_BACK = 0x112


def _case_font(img, t):
    """(in-game font, vtable kind) a FUN_004fdbc0 case at `t` selects. Both
    renderer paths are read and must agree."""
    win = img.read(t, 0x40)
    hw = sw = kind = None
    for k in range(len(win) - 5):
        op, imm = win[k], struct.unpack_from('<I', win, k + 1)[0]
        off = imm - INGAME_FONT_CACHE_VA
        if hw is None and op == 0x68 and 0 <= off < 8 * INGAME_FONT_COUNT and off % 8 == 0:
            hw = off // 8
        off = imm - INGAME_FONT_BANKS_VA
        if sw is None and op == 0xa1 and 0 <= off < 4 * INGAME_FONT_COUNT and off % 4 == 0 \
                and k + 8 <= len(win) and win[k + 5] == 0x50 and win[k + 6] == 0x74:
            sw = off // 4
            je = t + k + 8 + struct.unpack_from('<b', win, k + 7)[0]
            if img.read(je, 1) != b'\x68' or img.u32(je + 1) not in INGAME_VTABLES:
                raise ValueError('0x%08x: the software path does not push a font '
                                 'vtable — wrong executable?' % je)
            kind = INGAME_VTABLES[img.u32(je + 1)]
    if hw is None or sw is None:
        raise ValueError('case 0x%08x picks no in-game font (hw %s, sw %s)' % (t, hw, sw))
    if hw != sw:
        raise ValueError('case 0x%08x: hardware font %d, software %d' % (t, hw, sw))
    return hw, kind


def ingame_font_file(img, n):
    """`data\\f00t<n>-0.dat`: the file-load table entry whose bank pointer is
    in-game font n's slot."""
    needle = struct.pack('<I', INGAME_FONT_BANKS_VA + 4 * n)
    for base, data in img.chunks:
        i = data.find(needle)
        while i != -1:
            if i >= LOAD_NAME_BACK:
                name = data[i - LOAD_NAME_BACK:i - LOAD_NAME_BACK + 64].split(b'\0')[0]
                if name.lower().startswith(b'data') and name.lower().endswith(b'.dat'):
                    return name.decode('latin-1').replace('\\', '/').split('/')[-1]
            i = data.find(needle, i + 1)
    raise ValueError('no file-load entry fills in-game font %d (0x%08x)'
                     % (n, INGAME_FONT_BANKS_VA + 4 * n))


def parse_ingame_fonts(img, n_fonts=12):
    """{fe font id: {'font': in-game n, 'kind': sprite|coloured}} for the
    in-game text pass, plus the in-game font files those name."""
    _expect(img, TEXT_GUARD_VA, b'\xf6\x05\x6c\xc6\x89\x00\x80\x0f\x84',
            'the menu-open test (a byte test of [0x89c66c] against 0x80, then a jump)')
    _expect(img, TEXT_SWITCH_VA, b'\x8d\x4b\xff\x83\xf9', 'the load of ebx-1 and the compare')
    last = img.read(TEXT_SWITCH_VA + 5, 1)[0]
    _expect(img, TEXT_SWITCH_VA + 6, b'\x77', 'ja DEFAULT')
    default = TEXT_SWITCH_VA + 8 + struct.unpack('<b', img.read(TEXT_SWITCH_VA + 7, 1))[0]
    _expect(img, TEXT_SWITCH_VA + 8, b'\x33\xc0\x8a\x81', 'the byte-table load')
    bytes_va = img.u32(TEXT_SWITCH_VA + 12)
    _expect(img, TEXT_SWITCH_VA + 16, b'\xff\x24\x85', 'the indexed jump through the table')
    jumps_va = img.u32(TEXT_SWITCH_VA + 19)
    cases = img.read(bytes_va, last + 1)
    by_font = {}
    for fid in range(n_fonts):
        if 1 <= fid <= last + 1:
            t = img.u32(jumps_va + 4 * cases[fid - 1])
        else:
            t = default
        n, kind = _case_font(img, t)
        by_font[fid] = {'font': n, 'kind': kind, 'case': '0x%08x' % t}
    files = {n: ingame_font_file(img, n)
             for n in sorted({v['font'] for v in by_font.values()})}
    return by_font, files


# --- the front end (title screen) -------------------------------------------
#
# docs/formats/menu-system.md §11. The title screen is menu 0 of the same
# table, drawn by process_fenew (state 7, per-frame 0x457a60, draw 0x459100) on
# a 640x480x8 frame. Everything the consumer needs that is not a menu record
# is read here out of the code and tables that use it, each with a check that
# the bytes are the instruction the decode says they are — a wrong executable
# or a drifted address fails loudly instead of emitting a plausible file.

FE_SCREEN_TABLE_VA = 0x005da028    # boot screens shown in menu 20 (stride 24)
FE_SCREEN_STRIDE = 24
FE_LABEL_STRIDE = 0x2c
FE_BACKGROUND_TABLE_VA = 0x005d71f0  # 16 B: back, pal, fade, ghost; until '#'
FE_LOGO_TABLE_VA = 0x005d72c0        # 8 B: logo, logo shadow; until '#'
TITLE_OPEN_VA = 0x004c5cd0           # the boot screen's "next": back 0, menu 0
BG_LOADER_VA = 0x00459940
OPEN_MENU_VA = 0x0045a3c0
MENU0_ON_OPEN_VA = 0x004c3290
MENU0_ON_OPEN_END = 0x004c3339       # its `ret`
STRING_PTRS_VA = 0x00972ba8          # lang00 string-pointer array (runtime)


def _rel_target(img, va):
    """Target of the `call/jmp rel32` at va."""
    return (va + 5 + img.s32(va + 1)) & 0xffffffff


def _expect(img, va, want, what):
    got = img.read(va, len(want))
    if got != want:
        raise ValueError('0x%08x is not %s (%s, expected %s) — wrong executable?'
                         % (va, what, got.hex(' '), want.hex(' ')))


def _wstr(img, va, limit=128):
    b = img.read(va, limit)
    out = []
    for k in range(0, len(b) - 1, 2):
        c = b[k] | (b[k + 1] << 8)
        if c == 0:
            break
        out.append(chr(c))
    return ''.join(out)


def parse_boot_screens(img, strings, va=FE_SCREEN_TABLE_VA, limit=16):
    """The table menu 20 steps through at boot (on-open 0x4c5b60, per-frame
    0x4c5c00): +0x04 background index, +0x08 label count (computed at init,
    0x4588b9 — counted here the same way), +0x0c the label records, +0x10
    how long it shows in ms (-1 = until a key), +0x14 what runs next (also the
    target of ANY key, 0x45a523)."""
    out = []
    for k in range(limit):
        e = va + k * FE_SCREEN_STRIDE
        if img.u32(e) == TERMINATOR:
            return out
        labels = []
        lp = img.u32(e + 0x0c)
        for i in range(64):
            r = lp + i * FE_LABEL_STRIDE
            if img.u32(r) == TERMINATOR:
                break
            labels.append(parse_item(img, 2, r, strings))
        else:
            raise ValueError('boot screen %d: labels never terminate' % k)
        out.append({'background': img.s32(e + 0x04), 'ms': img.s32(e + 0x10),
                    'next': '0x%08x' % img.u32(e + 0x14), 'labels': labels})
    raise ValueError('boot screen table at %08x never terminates' % va)


def parse_title_open(img, va=TITLE_OPEN_VA):
    """0x4c5cd0: a store of 1 to [0x59d104], then 0x459940(BG) is called, then
    0x45a3c0(MENU) is called — the background and menu the title opens on."""
    _expect(img, va, b'\xc7\x05\x04\xd1\x59\x00\x01\x00\x00\x00\x6a', 'the title opener')
    if img.read(va + 12, 1) != b'\xe8' or _rel_target(img, va + 12) != BG_LOADER_VA:
        raise ValueError('0x%08x does not call the background loader' % (va + 12))
    _expect(img, va + 17, b'\x83\xc4\x04\x6a', 'the menu push')
    if img.read(va + 22, 1) != b'\xe8' or _rel_target(img, va + 22) != OPEN_MENU_VA:
        raise ValueError('0x%08x does not open a menu' % (va + 22))
    return img.read(va + 11, 1)[0], img.read(va + 21, 1)[0]


def parse_menu0_rows(img, va=MENU0_ON_OPEN_VA, end=MENU0_ON_OPEN_END):
    """Menu 0's on-open callback: un-hide EVERY item (clearing the low two bits of each
    item's flags over the whole list, 0x4c32a7), then a load of item pointer [eax + 8k+4] followed by
    a store of fy at +0x14 per button — i.e. it overrides the records'
    own rows. Returns [(list index, fy)] in code order."""
    _expect(img, va, b'\x8b\x0d' + struct.pack('<I', MENU_TABLE_VA + 8),
            "menu 0's list pointer load")
    _expect(img, va + 0x17, b'\x83\x20\xfc', 'the un-hide-everything loop')
    code = img.read(va, end - va + 1)
    rows = []
    i = 0
    while i + 10 <= len(code):
        # 8b 48|50 XX   c7 41|42 14 imm32
        if code[i] == 0x8b and code[i + 1] in (0x48, 0x50) and code[i + 3] == 0xc7 \
                and code[i + 4] == (0x41 if code[i + 1] == 0x48 else 0x42) \
                and code[i + 5] == 0x14:
            off = code[i + 2]
            if (off - 4) % 8:
                raise ValueError('menu 0 row at +0x%x is not a record pointer' % off)
            rows.append(((off - 4) // 8, struct.unpack_from('<i', code, i + 6)[0]))
            i += 10
        else:
            i += 1
    if code[-1] != 0xc3:
        raise ValueError('menu 0 on-open does not end where expected')
    return rows


def parse_version_label(img, strings, cb):
    """The type-3 item's builder (0x4c3690): swprintf(buf, FMT, strtab[N],
    major, minor, DATE, TIME), the version read from the registry by
    0x4a41e0 with DEFAULT 1.1 when the value is missing (0x4a4217/0x4a421d) —
    "%d.%02d" prints that as 1.01, and so does GOG's regs.cmd ("1.01")."""
    if cb != 0x004c3690:
        raise ValueError('version label callback is 0x%08x' % cb)
    base = 0x004c36df
    if img.read(base, 1) != b'\xa1' or img.read(base + 5, 1) != b'\x68' \
            or img.read(base + 10, 1) != b'\x68' or img.read(base + 21, 1) != b'\x68':
        raise ValueError('0x%08x is not the version swprintf' % base)
    slot = img.u32(base + 1)
    if (slot - STRING_PTRS_VA) % 4:
        raise ValueError('version label string pointer 0x%08x' % slot)
    sid = (slot - STRING_PTRS_VA) // 4
    _expect(img, 0x004a4217, b'\xc7\x06\x01\x00\x00\x00\xc7\x07\x01\x00\x00\x00',
            'the registry version defaults')
    _expect(img, 0x0045b993, b'\x6a\x09', 'the type-3 text style')
    return {'string_id': sid,
            'label': strings[sid] if 0 <= sid < len(strings) else '',
            'format': _wstr(img, img.u32(base + 22)),
            'date': _wstr(img, img.u32(base + 11)),
            'time': _wstr(img, img.u32(base + 6)),
            'version_default': [1, 1],
            'style': 9}


def _name_table(img, va, stride, fields, limit=32):
    """Rows of filename pointers until a first name beginning '#' (the
    counting loops at 0x45881c and 0x45884f stop on that byte)."""
    out = []
    for k in range(limit):
        ptrs = [img.u32(va + k * stride + 4 * j) for j in range(fields)]
        names = [img.cstr(p) if p else '' for p in ptrs]
        if names[0].startswith('#'):
            return out
        out.append([n.replace('\\', '/').split('/')[-1] for n in names])
    raise ValueError('name table at %08x never terminates' % va)


def parse_front_end(img, strings, menus):
    """Everything menu-0's screen needs beyond its records (menu-system.md §11)."""
    out = {}
    out['boot_screens'] = parse_boot_screens(img, strings)
    bg, menu = parse_title_open(img)
    out['title'] = {'background': bg, 'menu': menu}
    out['menu0_rows'] = [[k, fy] for k, fy in parse_menu0_rows(img)]
    out['backgrounds'] = _name_table(img, FE_BACKGROUND_TABLE_VA, 16, 4)
    # Index 0 of the language switch (English; anything outside 1..11 falls
    # through to a zeroing of esi, 0x459b8a) is the table's first row.
    out['logos'] = _name_table(img, FE_LOGO_TABLE_VA, 8, 2)
    # Logo placement (0x459b70): x = W/2 - w/2 (a signed shift right by 1, 0x459bfc), y =
    # 60 - h/2 (the constant 0x3c, 0x459c22 and the shadow's 0x459c98). The
    # second sprite (the TM) is drawn at x + w0 unless the language is 11
    # (0x459322). The shadow is offset by the pointer (§11, 0x4591ac).
    _expect(img, 0x00459bfc, b'\x66\xc1\xf8\x01', 'the logo centring shift')
    _expect(img, 0x00459c22, b'\xb9', 'the logo row load')
    _expect(img, 0x00459c98, b'\xb9', 'the logo shadow row load')
    _expect(img, 0x00459322, b'\x83\x3d\x6a\xbc\x89\x00\x0b', 'the TM language test')
    out['logo_centre_y'] = img.s32(0x00459c23)
    if img.s32(0x00459c99) != out['logo_centre_y']:
        raise ValueError('logo and logo shadow rows differ')
    # The pointer-lit shadows: offset = -((pointer - centre) >> SHIFT), both
    # axes, for the logo shadow (0x4591ac/0x4591c2) and every glyph of the
    # shadow-text pass (0x459d32/0x459d3d).
    _expect(img, 0x004591ac, b'\xc1\xf9', 'the logo shadow x shift')
    _expect(img, 0x004591c2, b'\xc1\xfa', 'the logo shadow y shift')
    _expect(img, 0x00459d32, b'\xc1\xfa', 'the glyph shadow x shift')
    _expect(img, 0x00459d3d, b'\xc1\xff', 'the glyph shadow y shift')
    shifts = {img.read(a, 1)[0] for a in (0x004591ae, 0x004591c4, 0x00459d34, 0x00459d3f)}
    if len(shifts) != 1:
        raise ValueError('the four shadow shifts disagree: %s' % shifts)
    out['shadow_shift'] = shifts.pop()
    # The shade blit (0x459d60): level = texel with mode 1 (0x459e50 returns
    # its argument), dest = fade[level][dest]. Every front-end shade is mode 1.
    _expect(img, 0x00459e50, b'\x8b\x44\x24\x04\xc3', 'the mode-1 level function')
    # The glow under the pointer: fecursor.spr, next frame every 100 ms
    # (an add of 0x64, 0x4591f8), drawn only in mouse mode.
    _expect(img, 0x004591f8, b'\x83\xc1', 'the glow frame clock')
    out['glow_frame_ms'] = img.read(0x004591fa, 1)[0]
    _expect(img, 0x004588f9, b'\x68', 'the glow bank push')
    _expect(img, 0x00458928, b'\x68', 'the pointer bank push')
    out['glow_bank'] = img.cstr(img.u32(0x004588fa)).replace('\\', '/').split('/')[-1]
    out['pointer_bank'] = img.cstr(img.u32(0x00458929)).replace('\\', '/').split('/')[-1]
    # The front end enters in MOUSE mode (a store of 0x20 to [0x749dfc], 0x4587a0);
    # a key clears it, a pointer move sets it again (0x458d6d..0x458dc1).
    _expect(img, 0x004587a0, b'\xc7\x05\xfc\x9d\x74\x00', 'the input-mode reset')
    out['enter_mouse_mode'] = img.u32(0x004587a6) == 0x20
    # Three minutes on menu 0 or 1 with no input starts the rolling demo
    # (an add of 0x2bf20, 0x457b03).
    _expect(img, 0x00457b03, b'\x81\xc1', 'the idle timeout')
    out['idle_demo_ms'] = img.u32(0x00457b05)
    # The boot screen's paragraphs stack: each label's callback moves every
    # later label to (its next-line y + 10) (0x4c5c30: an add of 0xa, then
    # a shift left by 16 and a signed divide by 480).
    _expect(img, 0x004c5c30, b'\x8b\x44\x24\x04\xb9\xe0\x01\x00\x00\x83\xc0',
            'the paragraph stacker')
    out['paragraph_gap'] = img.read(0x004c5c3b, 1)[0]
    # The music: the front end plays the in-game score, drone bed forced to
    # 1 because the STATE byte is 7 (0x48b575; popTB's twin at 0x418825 is
    # the same test of 0x877598, which is that byte, not a world number).
    _expect(img, 0x0048b575, b'\x80\x3d\x00\xf0\x88\x00\x07', 'the front-end drone test')
    _expect(img, 0x0048b583, b'\xc6\x05\xc0\x5d\x89\x00', 'the front-end drone store')
    out['front_end_drone'] = img.read(0x0048b589, 1)[0]
    # Menu 13, Options (§12): its layout, the compiled defaults its values
    # start from, the slider art, and the one static value (Filtering, a
    # dword in .data at 0x5d54c8 that no start-up code writes).
    out['options'] = parse_options_layout(img, MENU_TABLE_VA + OPTIONS_MENU * 0x20 + 8)
    out['defaults'] = parse_defaults(img)
    out['options']['filtering_index'] = img.s32(0x005d54c8)
    _expect(img, 0x004589d5, b'\x68', 'the slider bank push')
    out['slider_bank'] = img.cstr(img.u32(0x004589d6)).replace('\\', '/').split('/')[-1]
    # The list pane's 9-slice (feboxes.spr into [0x749dac], with the argument 0x59d2cc pushed
    # at 0x458957; FUN_00459580 draws menu 3's Load list with it).
    _expect(img, 0x00458957, b'\x68', 'the boxes bank push')
    out['boxes_bank'] = img.cstr(img.u32(0x00458958)).replace('\\', '/').split('/')[-1]
    # The IN-GAME slider (igmslidr.spr, loaded into 0x749ddc beside feslider's
    # 0x749dc4): FUN_00459810 blits it instead of feslider whenever the menu
    # is open in a level (bit 31 of 0x89c669) — the bar with blit flag 0x10,
    # the knob plain. Placement and knob travel still use feslider's entry
    # sizes ([0x749dd0]), so the two banks must agree on them (checked below).
    _expect(img, 0x00458a05, b'\x68', 'the in-game slider bank push')
    _expect(img, 0x00458a17, b'\x68\xdc\x9d\x74\x00', 'the in-game slider bank struct')
    out['slider_igm_bank'] = img.cstr(img.u32(0x00458a06)).replace('\\', '/').split('/')[-1]
    # Blit flag 0x10 (FUN_004f95a0): blend 0x51 at vertex alpha
    # 255 - [0x5d570c]; the in-game text pass leaves [0x5d570c] = 0x55 at its
    # end (0x4fdffd), and the slider is blitted during the NEXT frame's layout,
    # before that frame's text pass sets it again — so the bar is drawn at
    # 255 - 0x55 = 170 every frame, fade or no fade.
    _expect(img, 0x0045982d, b'\x83\x0d\x74\xa0\x5d\x00\x10', 'the slider bar flag 0x10')
    _expect(img, 0x004fdffd, b'\xc7\x05\x0c\x57\x5d\x00', 'the text pass end alpha')
    out['slider_igm_bar_alpha'] = 255 - img.u32(0x004fe003)
    # Menu 0's version line (its type-3 item).
    m0 = menus[menu]['items'] if menu < len(menus) else []
    t3 = [it for it in m0 if it['type'] == 3]
    if len(t3) != 1:
        raise ValueError('menu %d has %d type-3 items' % (menu, len(t3)))
    out['version_label'] = dict(t3[0], **parse_version_label(
        img, strings, int(t3[0]['callback'], 16)))
    return out


OPTIONS_MENU = 13
OPTIONS_PER_FRAME_VA = 0x004c4840
OPTIONS_LAYOUT_VA = 0x004c4a61       # a load of 0x8c into ecx: the row loop
OPTIONS_OVERRIDE_VA = 0x004c4b53     # the tab row / Back overrides
OPTIONS_END_VA = 0x004c4be3          # `ret`
DEFAULTS_TABLE_VA = 0x005a9a60       # compiled defaults, applied by 0x49a940


def _item_loads(code, base, start, stop):
    """List-entry indices loaded by a load of [eax + 8k+4] (8b 48/50 disp8,
    8b 88/90/98 disp32) between start and stop."""
    out = []
    i = start - base
    while i < stop - base:
        b0, b1 = code[i], code[i + 1]
        disp = None
        if b0 == 0x8b and b1 in (0x48, 0x50, 0x58):
            disp, n = code[i + 2], 3
        elif b0 == 0x8b and b1 in (0x88, 0x90, 0x98):
            disp, n = struct.unpack_from('<i', code, i + 2)[0], 6
        if disp is not None and disp % 8 == 4:
            out.append(((disp - 4) // 8, base + i))
            i += n
        else:
            i += 1
    return out


def parse_options_layout(img, list_va):
    """Menu 13's per-frame callback (0x4c4840), which owns the whole layout.

    It HIDES every item, shows the header and Back, then a switch on the
    header's +0x0c (the tab: 1 -> 0x4c4904, 2 -> 0x4c4967, 3 -> 0x4c4a12,
    else 0x4c48a6) un-hides that tab's items by loading each item pointer [eax+8k+4] and clearing the
    low two bits of its flags. Tab 2's Gamma pair sits behind a test of the DirectDraw
    gamma interface (a load of [0xafc2f4], 0x4c49ce). Then every visible item
    of an advancing type is given row y (from 140, step 30, fy = (y << 16) /
    480) in LIST order, and the tab row and Back are moved last."""
    base = OPTIONS_PER_FRAME_VA
    code = img.read(base, OPTIONS_END_VA - base + 1)
    _expect(img, base + 1, b'\x8b\x0d' + struct.pack('<I', list_va), "menu 13's list load")
    _expect(img, 0x004c4887, b'\x8b\x41\x0c', 'the tab read (header +0x0c)')
    # The tab switch: compare with 1 / jump if equal (rel8); compare with 2 / jump if equal (rel32); compare with 3 /
    # (a load of the list) / jump if equal (rel32); fall through = tab 0.
    _expect(img, 0x004c488a, b'\x83\xf8\x01\x74', 'tab 1 test')
    _expect(img, 0x004c488f, b'\x83\xf8\x02\x0f\x84', 'tab 2 test')
    _expect(img, 0x004c4898, b'\x83\xf8\x03\xa1', 'tab 3 test')
    _expect(img, 0x004c48a0, b'\x0f\x84', 'tab 3 jump')
    starts = [0x004c48a6,
              0x004c488f + img.read(0x004c488e, 1)[0],
              0x004c4898 + img.s32(0x004c4894),
              0x004c48a6 + img.s32(0x004c48a2)]
    stops = []
    for s in starts:
        # Each case ends at its jmp to the shared tail, or (the last one) at
        # the row loop.
        j = s
        while j < OPTIONS_LAYOUT_VA and code[j - base] != 0xe9 \
                and code[j - base:j - base + 2] != b'\xeb\x4f':
            j += 1
        stops.append(min(j, OPTIONS_LAYOUT_VA))
    gate = 0x004c49ce
    _expect(img, gate, b'\x8b\x0d\xf4\xc2\xaf\x00', 'the gamma gate')
    _expect(img, 0x004c49e4, b'\x75', 'the gamma gate jump')
    gate_end = 0x004c49e6 + img.read(0x004c49e5, 1)[0]      # the not-equal jump to 0x4c4a02
    tabs, gated = [], []
    for s, e in zip(starts, stops):
        loads = _item_loads(code, base, s, e)
        tabs.append([k for k, _ in loads])
        gated += [k for k, va in loads if gate < va < gate_end]
    always = [k for k, _ in _item_loads(code, base, 0x004c4866, 0x004c4884)]
    _expect(img, OPTIONS_LAYOUT_VA, b'\xb9', 'the row start')
    row_start = img.s32(OPTIONS_LAYOUT_VA + 1)
    _expect(img, 0x004c4b3d, b'\x83\xc1', 'the row step')
    row_step = img.read(0x004c4b3f, 1)[0]
    # Which item types take a row: the byte table 0x4c4c04 (type - 2) into
    # the jump table 0x4c4be4; the case at 0x4c4b40 skips without advancing.
    cases = img.read(0x004c4c04, 12)
    advancing = [t for t in range(2, 14)
                 if img.u32(0x004c4be4 + 4 * cases[t - 2]) != 0x004c4b40]
    # The overrides: a load of an immediate into ecx sets the value; a load of [eax+disp32]
    # then a store of ecx into [reg+field], or a store of an immediate at ecx+0x14 for Back.
    overrides = []
    val = None
    i = OPTIONS_OVERRIDE_VA - base
    while i < len(code) - 1:
        if code[i] == 0xb9:
            val = struct.unpack_from('<i', code, i + 1)[0]
            i += 5
            continue
        if code[i] == 0x8b and code[i + 1] in (0x88, 0x90, 0x98):
            disp = struct.unpack_from('<i', code, i + 2)[0]
            k = (disp - 4) // 8
            j = i + 6
            while code[j] in (0x5b, 0x5d, 0x5e, 0x5f):   # the epilogue's pops
                j += 1                                    # interleave (0x4c4bcc)
            nxt = code[j:j + 4]
            if nxt[0] == 0x89 and nxt[1] in (0x4a, 0x4b):
                overrides.append([k, val])
                i = j + 3
                continue
            if nxt[0] == 0xc7 and nxt[1] == 0x41 and nxt[2] == 0x14:
                overrides.append([k, struct.unpack_from('<i', code, i + 9)[0]])
                i += 13
                continue
        i += 1
    return {'menu': OPTIONS_MENU, 'tabs': tabs, 'always': always,
            'gamma_gated': gated, 'row_start': row_start, 'row_step': row_step,
            'row_divisor': 480, 'advancing_types': advancing,
            'overrides': overrides}


def parse_defaults(img, va=DEFAULTS_TABLE_VA, limit=256):
    """The compiled defaults (applier 0x49a940): 20-byte rows of {+0 address,
    +4 mask, +8 value, +0x12 kind (1 byte, 2 word, 3 dword, 4 bit under the
    mask), +0x13 flags (bit 3: applied at start-up)}, ended by kind 0xff."""
    out = []
    for k in range(limit):
        e = va + 20 * k
        kind = img.read(e + 0x12, 1)[0]
        if kind == 0xff:
            return out
        out.append({'address': '0x%08x' % img.u32(e), 'mask': img.u32(e + 4),
                    'value': img.u32(e + 8), 'kind': kind,
                    'applied': bool(img.read(e + 0x13, 1)[0] & 8)})
    raise ValueError('defaults table at %08x never terminates' % va)


def front_end_check(fe, menus):
    """Self-check: what the title screen must hold, against the bytes."""
    errs = []
    title = fe['title']
    if title != {'background': 0, 'menu': 0}:
        errs.append('the title opens on %s, expected background 0 / menu 0' % title)
    rows = fe['menu0_rows']
    if [k for k, _ in rows] != list(range(1, 10)):
        errs.append('menu 0 rows cover list entries %s' % [k for k, _ in rows])
    fys = [fy for _, fy in rows]
    if fys and fys != [fys[0] + 0x1000 * k for k in range(len(fys))]:
        errs.append('menu 0 rows are not one 0x1000 pitch: %s' % fys)
    m0 = [it for it in menus[0]['items'] if it['type'] in (4, 5)] if menus else []
    if [it['string_id'] for it in m0] != [309, 299, 310, 307, 326, 334, 445, 447, 308]:
        errs.append('menu 0 strings %s' % [it['string_id'] for it in m0])
    if not fe['boot_screens'] or fe['boot_screens'][0]['background'] != 1:
        errs.append('the boot screen is not background 1')
    if fe['boot_screens'] and fe['boot_screens'][0]['next'] != '0x%08x' % TITLE_OPEN_VA:
        errs.append("the boot screen's next is %s" % fe['boot_screens'][0]['next'])
    opt = fe.get('options', {})
    m13 = menus[OPTIONS_MENU]['items'] if len(menus) > OPTIONS_MENU else []
    sid = {k: it.get('string_id') for k, it in enumerate(m13)}
    want = [[417, 425, 428, 429, 430], [245, 246, 1237], [454, 397, 256, 333, 398],
            [403, 412]]
    for t, ids in enumerate(want):
        got = [sid.get(k) for k in opt.get('tabs', [[]] * 4)[t]
               if m13 and k < len(m13) and m13[k]['type'] in (8, 10, 11, 12)]
        if got != ids:
            errs.append('options tab %d holds strings %s, expected %s' % (t, got, ids))
    if opt.get('always') != [0, 33] or [33, 0xf2aa] not in opt.get('overrides', []):
        errs.append('options: header/Back handling %s' % opt.get('always'))
    if (opt.get('row_start'), opt.get('row_step')) != (140, 30):
        errs.append('options rows start %s step %s' % (opt.get('row_start'),
                                                       opt.get('row_step')))
    if fe['shadow_shift'] != 5 or fe['glow_frame_ms'] != 100 or fe['logo_centre_y'] != 60:
        errs.append('shadow shift %d / glow ms %d / logo y %d' % (
            fe['shadow_shift'], fe['glow_frame_ms'], fe['logo_centre_y']))
    return errs


def write_front_end_art(root, out_dir, fe):
    """The title screen's art as palette INDICES (R=G=B=index) — the engine
    composes the screen in 8-bit and its shadows are lookups in the FADE
    table, so the consumer needs the indices, not colours:

        back<n>.png   640x480 febackg<n>.dat, opaque (index 0 is a colour here)
        pal<n>.png    256x1   fepal<n>.dat
        fade<n>.png   256x64  fefade<n>.dat: row L = colour at brightness L
                              (row 32 is the identity, measured below)
        <bank>.png    PSFB strips (logo, logo shadow, glow, pointer), alpha 0
                      where the PSFB stream skips; a shade bank's "index" is a
                      fade LEVEL, not a colour.
    Returns the art section of frontend.json."""
    fe_dir = os.path.join(root, 'data', 'fenew')
    art_dir = os.path.join(out_dir, 'fe_art')
    os.makedirs(art_dir, exist_ok=True)
    art = {'backgrounds': [], 'banks': {}}
    for n, names in enumerate(fe['backgrounds']):
        paths = [find_case_insensitive(fe_dir, x) for x in names[:3]]
        if None in paths:
            continue                      # the table names four; two ship
        pic = open(paths[0], 'rb').read()
        if len(pic) < 640 * 480:
            raise ValueError('%s is not 640x480' % paths[0])
        buf = bytearray(640 * 480 * 4)
        for i in range(640 * 480):
            v = pic[i]
            buf[i * 4] = buf[i * 4 + 1] = buf[i * 4 + 2] = v
            buf[i * 4 + 3] = 255
        write_png(os.path.join(art_dir, 'back%d.png' % n), 640, 480, bytes(buf))
        pal = load_palette(paths[1])
        write_png(os.path.join(art_dir, 'pal%d.png' % n), 256, 1,
                  b''.join(bytes((r, g, b, 255)) for r, g, b in pal))
        fade = open(paths[2], 'rb').read()
        if len(fade) != 64 * 256:
            raise ValueError('%s is not 64x256' % paths[2])
        identity = [lv for lv in range(64)
                    if all(fade[lv * 256 + c] == c for c in set(pic))]
        fbuf = bytearray(256 * 64 * 4)
        for i in range(256 * 64):
            v = fade[i]
            fbuf[i * 4] = fbuf[i * 4 + 1] = fbuf[i * 4 + 2] = v
            fbuf[i * 4 + 3] = 255
        write_png(os.path.join(art_dir, 'fade%d.png' % n), 256, 64, bytes(fbuf))
        row = {'index': n, 'image': 'back%d.png' % n,
               'palette': 'pal%d.png' % n, 'fade': 'fade%d.png' % n,
               'source': names[0], 'identity_levels': identity}
        # The row's fourth file, feghost<n>.dat: the list pane's GHOST blit
        # 0x459e70 (dest = ghost[(texel << 8) + dest]), 256x256 with row =
        # the feboxes texel and column = the frame's index under it.
        gpath = find_case_insensitive(fe_dir, names[3]) if len(names) > 3 else None
        if gpath is not None:
            raw = open(gpath, 'rb').read()
            if len(raw) != 256 * 256:
                raise ValueError('%s is not 256x256' % gpath)
            gb = bytearray(256 * 256 * 4)
            for i in range(256 * 256):
                gb[i * 4] = gb[i * 4 + 1] = gb[i * 4 + 2] = raw[i]
                gb[i * 4 + 3] = 255
            write_png(os.path.join(art_dir, 'ghost%d.png' % n), 256, 256, bytes(gb))
            row['ghost'] = 'ghost%d.png' % n
        art['backgrounds'].append(row)
    banks = {'logo': fe['logos'][0][0], 'logo_shadow': fe['logos'][0][1],
             'glow': fe['glow_bank'], 'pointer': fe['pointer_bank'],
             'slider': fe['slider_bank'], 'slider_igm': fe['slider_igm_bank'],
             'boxes': fe['boxes_bank']}
    for key, name in banks.items():
        src = find_case_insensitive(fe_dir, name)
        if src is None:
            raise ValueError('front-end bank %s not shipped' % name)
        w, h, rgba, rects = pack_font(SpriteBank(src))
        write_png(os.path.join(art_dir, key + '.png'), w, h, rgba)
        art['banks'][key] = {'image': key + '.png', 'size': [w, h], 'source': name,
                             'rects': rects}
    # FUN_00459810 places and moves the in-game knob with feslider's sizes and
    # blits igmslidr's art: the two must agree entry for entry.
    a, b = art['banks']['slider']['rects'], art['banks']['slider_igm']['rects']
    if [r[2:] for r in a.values()] != [r[2:] for r in b.values()]:
        raise ValueError('igmslidr entry sizes %s differ from feslider %s' % (b, a))
    return art


def self_check(menus, slots, fonts):
    errs = []
    if len(menus) <= PAUSE_MENU:
        return ['only %d menus; the pause menu is index %d' % (len(menus), PAUSE_MENU)]
    pm = menus[PAUSE_MENU]['items']
    if not pm or pm[0]['type'] != 1:
        errs.append('pause menu does not start with a header item')
    got = [it.get('string_id') for it in pm if it['type'] in (4, 5)]
    if got != PAUSE_STRINGS:
        errs.append('pause menu strings %s, expected %s' % (got, PAUSE_STRINGS))
    for it in pm:
        if it['type'] in (4, 5) and it['font_slot'] != 2:
            errs.append('pause item %r not in font slot 2' % it.get('text'))
    if len(slots) < 3 or slots[2] != [6, 7, 8, 9, 10]:
        errs.append('font slot 2 is %s, expected [6..10]' % (slots[2:3],))
    names = {f['id']: f['file'].lower() for f in fonts}
    for fid, want in ((6, 'feft33we.spr'), (7, 'fehi33we.spr'), (10, 'fesd33we.spr')):
        if names.get(fid) != want:
            errs.append('font %d is %r, expected %r' % (fid, names.get(fid), want))
    return errs


def find_case_insensitive(directory, name):
    if not os.path.isdir(directory):
        return None
    want = name.lower()
    for f in os.listdir(directory):
        if f.lower() == want:
            return os.path.join(directory, f)
    return None


# The palette sheet's rows: the front end's own palette first, then every
# in-game pal0-<theme>, so a consumer can colour the fonts either way (the doc's
# OPEN question: which palette the in-game menu text really takes).
THEMES = '0123456789abcdefghijklmnopqrstuvwxyz'


def index_rgba(px, count):
    """Palette INDICES as RGBA: R=G=B=index, alpha 255 except index 0, the
    PSFB transparent index. The colour is applied when the font is loaded."""
    out = bytearray(count * 4)
    for k in range(count):
        v = px[k]
        if v:
            o = k * 4
            out[o] = out[o + 1] = out[o + 2] = v
            out[o + 3] = 255
    return bytes(out)


def pack_font(bank, palette=None):
    """One horizontal strip per font, glyph i at rects[i] — the same schema
    as gamedata/ui_fonts/fonts.json so one loader reads both. A glyph's rect
    keeps the bank entry's own (w, h) even where its pixels are all clear:
    the engine's advance is the entry width (0x516b80 reads +4/+6).

    palette None writes INDEX pixels (see index_rgba) instead of colours."""
    glyphs = []
    for i in range(len(bank)):
        w, h, _off = bank.entries[i]
        rgba = b''
        if w and h:
            if palette is None:
                pw, ph, px = bank.decode(i)
                rgba = index_rgba(px, pw * ph) if px is not None else b''
            else:
                rgba = bank.to_rgba(i, palette)[2]
        glyphs.append((i, w, h, rgba))
    strip_w = sum(g[1] + PAD for g in glyphs) or 1
    strip_h = max([g[2] for g in glyphs] + [1])
    buf = bytearray(strip_w * strip_h * 4)
    rects, x = {}, 0
    for i, w, h, rgba in glyphs:
        if rgba:
            for yy in range(h):
                d = (yy * strip_w + x) * 4
                buf[d:d + w * 4] = rgba[yy * w * 4:(yy + 1) * w * 4]
        rects[str(i)] = [x, 0, w, h]
        x += w + PAD
    return strip_w, strip_h, bytes(buf), rects


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    root = argv[1]
    out_dir = argv[2] if len(argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), '..', 'gamedata')
    exe = os.path.join(root, 'D3DPopTB.exe')
    if not os.path.exists(exe):
        print('no D3DPopTB.exe under %s — skipping menus' % root)
        return 0
    img = Image32.from_pe(open(exe, 'rb').read())
    strings = lang_strings(os.path.join(root, 'language', 'lang00.dat'))
    menus = parse_menus(img, strings)
    slots = parse_font_slots(img)
    fonts = parse_font_descs(img)
    full_levels = parse_full_menu_levels(img)
    uw_exe = os.path.join(root, 'D3DPopTBUW.exe')
    full_levels_uw, full_outside_uw = [], False
    if os.path.exists(uw_exe):
        try:
            full_levels_uw, full_outside_uw = parse_full_menu_levels_uw(
                Image32.from_pe(open(uw_exe, 'rb').read()))
        except Exception as e:
            # The base menus do not need it; the Undiscovered Worlds front end
            # step reads the same program and is the one that reports it.
            print('  D3DPopTBUW.exe is not the one this reads (%s) — UW pause table left empty' % e)
    else:
        print('  no D3DPopTBUW.exe under %s — UW pause table left empty' % root)
    ig_by_font, ig_files = parse_ingame_fonts(img, len(fonts))
    fe = parse_front_end(img, strings, menus)
    errs = self_check(menus, slots, fonts) + front_end_check(fe, menus)
    for fid in slots[2][:4] if len(slots) > 2 else []:
        if ig_by_font.get(fid, {}).get('kind') != 'sprite':
            errs.append('slot 2 font %d is not drawn from an in-game SPRITE font '
                        'in a level (%s)' % (fid, ig_by_font.get(fid)))
    if full_levels[:25] != list(range(1, 26)):
        errs.append('full-menu levels %s do not start with the campaign 1..25'
                    % full_levels)
    for e in errs:
        print('  SELF-CHECK FAILED: %s' % e)
    if errs:
        return 1

    fe_dir = os.path.join(root, 'data', 'fenew')
    pal_path = find_case_insensitive(fe_dir, 'fepal0.dat')
    if pal_path is None:
        print('  no data/fenew/fepal0.dat — cannot convert the menu fonts')
        return 1
    font_out = os.path.join(out_dir, 'fe_fonts')
    os.makedirs(font_out, exist_ok=True)
    rows = {'fe': 0}
    sheet = [load_palette(pal_path)]
    for t in THEMES:
        pp = os.path.join(root, 'data', 'pal0-%s.dat' % t)
        if os.path.exists(pp):
            rows[t] = len(sheet)
            sheet.append(load_palette(pp))
    buf = bytearray()
    for pal in sheet:
        for r, g, b in pal:
            buf += bytes((r, g, b, 255))
    write_png(os.path.join(font_out, 'palettes.png'), 256, len(sheet), bytes(buf))
    fonts_json = {}
    for f in fonts:
        src = find_case_insensitive(fe_dir, f['file'])
        if src is None:
            print('  font %d: %s not shipped — skipped' % (f['id'], f['file']))
            continue
        bank = SpriteBank(src)
        w, h, rgba, rects = pack_font(bank)
        image = 'fe%02d.png' % f['id']
        write_png(os.path.join(font_out, image), w, h, rgba)
        role = ''
        for s in slots:
            if f['id'] in s:
                role = ROLE[s.index(f['id'])]
        fonts_json[str(f['id'])] = {
            'image': image, 'size': [w, h], 'source': os.path.basename(src),
            'first_char': 32, 'line_height': h, 'rects': rects,
            'shadow': f['shadow'], 'pair': f['pair'], 'role': role,
        }
    with open(os.path.join(font_out, 'fonts.json'), 'w') as fh:
        json.dump({'source': 'data/fenew/*.spr PSFB banks as palette INDICES '
                             '(R=G=B=index, alpha 0 at index 0)',
                   'table': 'D3DPopTB.exe 0x%08x (descriptors), 0x%08x (slots)'
                            % (FONT_DESC_VA, FONT_SLOT_VA),
                   'indexed': True,
                   'palette_image': 'palettes.png',
                   'palette_rows': rows,
                   'default_palette': 'fe',
                   'fonts': fonts_json}, fh)

    # The in-game fonts the text pass substitutes (parse_ingame_fonts): the
    # SPRITE ones keep their own colours, so they are written exactly like the
    # front-end fonts (indices + the same palette sheet). In a level the
    # engine's palette is the level's pal0-<theme> — popTB has it in the 8-bit
    # DAC, D3D builds the texture LUT from the *PALETTE buffer
    # (0x87eff8) the theme loader 0x429c70 fills from data/pal0-<theme>.dat —
    # and every index these fonts use is the same colour in 34 of the 36
    # palettes, so the default row is pal0-0.
    ig_out = os.path.join(out_dir, 'ig_fonts')
    os.makedirs(ig_out, exist_ok=True)
    write_png(os.path.join(ig_out, 'palettes.png'), 256, len(sheet), bytes(buf))
    ig_json = {}
    for n, name in sorted(ig_files.items()):
        if not any(v['font'] == n and v['kind'] == 'sprite' for v in ig_by_font.values()):
            continue                  # the single-colour path: no art of its own
        src = find_case_insensitive(os.path.join(root, 'data'), name)
        if src is None:
            print('  in-game font %d: data/%s not shipped — skipped' % (n, name))
            continue
        bank = SpriteBank(src)
        w, h, rgba, rects = pack_font(bank)
        image = 'ig%02d.png' % n
        write_png(os.path.join(ig_out, image), w, h, rgba)
        ig_json[str(n)] = {
            'image': image, 'size': [w, h], 'source': os.path.basename(src),
            'first_char': 32, 'line_height': h, 'rects': rects,
        }
    with open(os.path.join(ig_out, 'fonts.json'), 'w') as fh:
        json.dump({'source': 'data/f00t<n>-0.dat PSFB banks (the in-game font table '
                             '0x%08x) as palette INDICES (R=G=B=index, alpha 0 at '
                             'index 0)' % INGAME_FONT_BANKS_VA,
                   'table': 'D3DPopTB.exe FUN_004fdbc0 menu branch 0x%08x'
                            % TEXT_SWITCH_VA,
                   'indexed': True,
                   'palette_image': 'palettes.png',
                   'palette_rows': rows,
                   'default_palette': '0',
                   'fonts': ig_json}, fh)

    with open(os.path.join(out_dir, 'menus.json'), 'w') as fh:
        json.dump({
            'source': 'D3DPopTB.exe menu table @ 0x%08x (stride 0x%x); '
                      'strings from language/lang00.dat' % (MENU_TABLE_VA, MENU_STRIDE),
            'pause_menu': PAUSE_MENU,
            'pause_full_levels': full_levels,
            # D3DPopTBUW.exe 0x0046ec60: the same switch, every case and the
            # out-of-range branch on the full-menu path (sim/ExeRules.gd).
            'pause_full_levels_uw': full_levels_uw,
            'pause_full_outside_uw': full_outside_uw,
            'strings': {str(i): strings[i] for i in CODE_STRINGS
                        if i < len(strings)},
            'font_slots': slots,
            'fonts': fonts,
            'ingame_fonts': {
                'source': 'FUN_004fdbc0 menu branch (menu open, 0x%08x): front-end '
                          'font id -> in-game font n (data/f00t<n>-0.dat, bank '
                          '[0x%08x + 4n]); kind sprite = vtable 0x591688, the '
                          'glyphs\' own colours; coloured = 0x591698, the queued '
                          'colour byte' % (TEXT_SWITCH_VA, INGAME_FONT_BANKS_VA),
                'by_fe_font': {str(k): v for k, v in ig_by_font.items()},
                'files': {str(k): v for k, v in ig_files.items()},
            },
            'menus': menus,
        }, fh, indent=1)
    fe['art'] = write_front_end_art(root, out_dir, fe)
    with open(os.path.join(out_dir, 'frontend.json'), 'w') as fh:
        json.dump(dict({'source': 'D3DPopTB.exe front end (process_fenew); decode '
                                  'in docs/formats/menu-system.md §11'}, **fe),
                  fh, indent=1)
    print('menus: %d menus, %d font slots, %d fonts (%d converted) -> %s'
          % (len(menus), len(slots), len(fonts), len(fonts_json), out_dir))
    print('  front end: title = background %d / menu %d, rows %s, %d boot screen(s), '
          '%d background(s), version "%s"' % (
              fe['title']['background'], fe['title']['menu'],
              ['0x%04x' % fy for _, fy in fe['menu0_rows']], len(fe['boot_screens']),
              len(fe['art']['backgrounds']), fe['version_label']['format']))
    for it in menus[PAUSE_MENU]['items']:
        if it['type'] in (4, 5):
            print('  pause %-14r y=0x%04x string %4d %s' % (
                it['text'], it['fy'], it['string_id'],
                ('-> menu %d' % it['submenu']) if it['type'] == 4
                else ('calls %s' % it['callback'])))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
