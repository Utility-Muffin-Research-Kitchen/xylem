#!/bin/sh
# Read the boot trail (u-boot/0031) straight out of the unit's RAM, for when
# no boot of ours got as far as reporting it: after a boot that stopped,
# with a bootloader without the trail (or the trail's own report missing).
#
#   scripts/read-trail.sh host
#
# Reads the page at 0x30040000 word by word with devmem over SSH, then
# prints each of the three records: its number, reset status, flags, the
# boot mark it found, its marks in order, and the end of its console. RAM
# keeps the page through a reset, not through a power-off. SSH as root with
# the key in XYLEM_SSH_KEY if set.
#
# The SD tuning's marks (u-boot/0034): each sweep's window and how many
# phases failed ("tune11+34f1"), and a controller reset in it, "T<phase>:"
# with RINTSTS and STATUS (the sweep's first; "resets<n>" if more), which
# this spells out.
set -eu
host=${1:?usage: $0 host}

set -- -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no \
	-o LogLevel=ERROR -o BatchMode=yes -o ConnectTimeout=5 root@"$host"
[ -z "${XYLEM_SSH_KEY:-}" ] || set -- -i "$XYLEM_SSH_KEY" -o IdentitiesOnly=yes "$@"

ssh "$@" 'a=$((0x30040000)); e=$((0x30041000)); while [ $a -lt $e ]; do devmem $a 32; a=$((a + 4)); done' |
python3 -c '
import re, struct, sys
words = [int(l, 16) for l in sys.stdin.read().split()]
page = b"".join(struct.pack("<I", w) for w in words)
mark0 = struct.unpack_from("<I", page, 0)[0]
base = 0x40
magic, seq = struct.unpack_from("<II", page, base)
print("boot mark %08x; trail magic %08x (%s), current boot %d" % (mark0, magic,
      "ok" if magic == 0x31544258 else "NOT the trail", seq))
NM, NC = 36, 528
RSZ = 32 + NM * 20 + NC
for i in range(3):
    off = base + 64 + i * RSZ
    s, rst, bm, fl, nm, nc = struct.unpack_from("<6I", page, off)
    print("\n== record %d: boot %d, reset %x, mark found %08x, flags %x (%s), %d marks, %d chars" % (
        i, s, rst, bm, fl,
        ",".join(n for b, n in ((1, "bl31"), (2, "jumped"), (4, "gaveup"), (8, "nospl"),
                                (16, "S:retried"), (32, "S:stepped-down"),
                                (64, "U:retried"), (128, "U:stepped-down")) if fl & b) or "-",
        nm, nc))
    sp0, sp1 = struct.unpack_from("<2I", page, off + 24)
    if sp0 or sp1:
        print("  first failed read in the SPL (u-boot/0034): %s, status %04x, %d blocks in, from block %x" % (
            chr(sp0 >> 24) if 32 < (sp0 >> 24) < 127 else "?", (sp0 >> 8) & 0xffff, sp0 & 0xff, sp1))
    n = min(nm, NM)
    for k in range(nm - n, nm):
        mo = off + 32 + (k % NM) * 20
        us = struct.unpack_from("<I", page, mo)[0]
        name = page[mo + 4:mo + 20].split(b"\0")[0].decode("ascii", "replace")
        note = ""
        t = re.match(r"T(\d+):([0-9a-f]+)$", name[1:])
        if t:
            v = int(t.group(2), 16)
            note = "  reset at phase %s: RINTSTS %04x, STATUS %04x%s%s" % (
                t.group(1), v >> 16, v & 0xffff,
                ", data state machine busy" if v & 0x400 else "",
                ", DAT0 busy" if v & 0x200 else "")
        print("  %-18s %10.3f ms%s" % (name[:1] + ":" + name[1:], us / 1000, note))
    con = page[off + 32 + NM * 20: off + RSZ]
    if nc > NC:
        at = nc % NC
        con = con[at:] + con[:at]
    else:
        con = con[:nc]
    print("  console:")
    for line in con.decode("ascii", "replace").splitlines():
        print("   |", line)
'
