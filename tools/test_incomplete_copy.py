#!/usr/bin/env python3
"""A copy of the game that lacks some files still converts (convert_all.py,
convert_uw_front_end.usable_art): the expansion's title art falls back to the
base game's, a broken expansion is left out whole, and a failure names what the
copy lacks. Self-contained: no game files needed.

    python3 tools/test_incomplete_copy.py
"""
import os, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import convert_all as A
import convert_uw_front_end as U

fails = []


def check(cond, msg):
    if not cond:
        fails.append(msg)
        print("FAIL:", msg)


UW_BG = [["feMDbackg0.dat", "fepal0.dat"], ["feMDbackg1.dat", "fepal1.dat"], ["febackg2.dat", "fepal2.dat"]]
BASE_BG = [["febackg0.dat", "fepal0.dat"], ["febackg1.dat", "fepal1.dat"], ["febackg2.dat", "fepal2.dat"]]
UW_LOGO, BASE_LOGO = ["feMDlgspen.spr", "feMDlgsden.spr"], ["felgspen.spr", "felgsden.spr"]

with tempfile.TemporaryDirectory() as d:
    def put(*names):
        for n in names:
            open(os.path.join(d, n), "wb").close()
    put("Febackg0.dat", "febackg1.dat", "fepal0.dat", "fepal1.dat", "felgspen.spr", "FELGsdEN.spr")
    got = U.usable_art(d, UW_BG, UW_LOGO, BASE_BG, BASE_LOGO)
    check(got[:2] == (BASE_BG, BASE_LOGO), "no feMD art: the base backgrounds and logo (%s)" % (got,))
    check(got[2] == ["feMDbackg0.dat", "feMDbackg1.dat"] + UW_LOGO, "...and every replaced file named")
    put("FeMDlgspen.spr")
    check(U.usable_art(d, UW_BG, UW_LOGO, BASE_BG, BASE_LOGO)[1] == BASE_LOGO,
          "a logo without its shadow is not mixed with the base shadow")
    put("feMDbackg0.dat", "feMDbackg1.dat", "FeMDlgsden.spr")
    check(U.usable_art(d, UW_BG, UW_LOGO, BASE_BG, BASE_LOGO) == (UW_BG, UW_LOGO, []),
          "a whole copy: the UW art, nothing replaced")

with tempfile.TemporaryDirectory() as d:
    os.makedirs(os.path.join(d, "levluw"))
    for n in ("levluw/levl2060.dat", "uw_frontend.json", "levl2001.dat"):
        open(os.path.join(d, n), "wb").close()
    A.drop_uw(d)
    check(sorted(os.listdir(d)) == ["levl2001.dat"], "drop_uw: the expansion goes, the main game stays")
    A.drop_uw(d)                                  # nothing left to remove: no error

real = A.modified_copy
A.modified_copy = lambda g: {"missing_count": 9, "missing": ["data/f%d.dat" % i for i in range(9)]}
note = A.missing_note("x")
check("lacks 9 of" in note and "data/f5.dat and 3 more" in note, "missing_note: count, first names, rest (%s)" % note)
A.modified_copy = lambda g: None
check(A.missing_note("x") == "", "missing_note: an untouched copy adds nothing")
A.modified_copy = real

print("%d failed" % len(fails))
sys.exit(1 if fails else 0)
