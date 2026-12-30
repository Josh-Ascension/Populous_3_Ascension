#!/bin/sh
# Sourced by add_unit_clips.sh, retarget_units.sh and bake_unit.sh: the signature moves
# (docs/ascension/units.md "Signature moves"). Spec syntax is bake_unit_vat.py's.
signature_takes() { # unit -> the composed takes it needs
	case "$1" in
		warrior) echo sword_thrust ;;
		firewarrior) echo fire_blast ;;
		preacher) echo book_out sermon_read sermon_one sermon_two ;;
	esac
}
signature_clips() { # unit glb -> --clip arguments
	case "$1" in
		warrior) echo "--clip sword_thrust=$2#sm_sword_thrust+ground%21!once" ;;
		firewarrior) echo "--clip fire_blast=$2#sm_fire_blast@1-61+ground%20" ;;
		preacher) echo "--clip book_out=$2#sm_book_out+ground%10!once" \
			"--clip sermon_read=$2#sm_sermon_read@1-61+ground%20" \
			"--clip sermon_one=$2#sm_sermon_one@1-61+ground%20" \
			"--clip sermon_two=$2#sm_sermon_two@1-61+ground%24" ;;
	esac
}
