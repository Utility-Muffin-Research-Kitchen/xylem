#!/usr/bin/env python3
"""The card's partition table with the usual first usable LBA (2026-12-12).

  gpt-first-usable.py CARD.img [LBA, 34 unless given]

genimage sets a GPT's first usable LBA past whatever lies outside the table
before the first partition (`in-partition-table = false`), and has no option
for it (image-hd.c, genimage 19). On the RG DS Plus that is the second stage,
u-boot.itb at 8 MiB, so 17664 with today's u-boot.itb (it moves with its
size); on the MLP1 the first stage at sector 64, so 688. The entries stay at
LBA 2.

A card written on Windows with Rufus comes out with its primary header
rewritten: the other header at the card's last sector, the last usable LBA
to match, and the entries' LBA put at first usable less 32. That lands
inside the boot loader, where no entries are: Linux fails the entries'
checksum and finds no partitions, without a line (block/partitions/efi.c).
An MLP1 shows a black screen with its backlight on; an RG DS Plus loops its
LED amber and red. For 34 it is 2, where the entries are. Stock's own cards
have 34. Found on a tester's MLP1 and proven there with a card made this
way (Green Genes' docs/results.md, "The tester's fourth round" and after);
on an RG DS Plus, a card rewritten that way didn't boot and the same card
with 34 did (2026-12-12).

Both headers get the LBA and a new checksum; nothing else is written. With
34 the table calls sectors 34 to the first partition free, the boot
loader's among them: nothing of ours allocates there. Run by a board's
post-image.sh after genimage; a card that has the LBA already is left as it
is.
"""
import binascii, struct, sys

S = 512


def main(path, first=34):
    with open(path, "r+b") as f:
        def header(lba):
            f.seek(lba * S)
            h = bytearray(f.read(S))
            size, crc = struct.unpack_from("<II", h, 12)
            assert h[:8] == b"EFI PART" and size == 92, "no partition table header at LBA %d" % lba
            keep = bytes(h[16:20])
            h[16:20] = bytes(4)
            assert binascii.crc32(bytes(h[:size])) == crc, "the header at LBA %d has a wrong checksum" % lba
            assert struct.unpack_from("<Q", h, 24)[0] == lba, "the header at LBA %d says it is elsewhere" % lba
            h[16:20] = keep
            return h

        def entries(h):
            at, n, size, crc = struct.unpack_from("<QIII", h, 72)
            f.seek(at * S)
            e = f.read(n * size)
            assert n * size == 32 * S and binascii.crc32(e) == crc, "the entries at LBA %d don't match their header" % at
            return at, e

        primary = header(1)
        other, was = struct.unpack_from("<QQ", primary, 32)
        backup = header(other)
        assert struct.unpack_from("<QQ", backup, 32) == (1, was), "the two headers disagree"
        at, e = entries(primary)
        assert at == 2 and entries(backup)[1] == e, "the entries aren't at LBA 2, or the two copies differ"
        starts = [struct.unpack_from("<Q", e, i * 128 + 32)[0] for i in range(128) if e[i * 128:i * 128 + 16] != bytes(16)]
        assert starts and min(starts) >= first >= at + 32, "LBA %d isn't between the entries and the first partition" % first
        if was == first:
            print("%s: first usable LBA %d already" % (path, first))
            return
        for lba, h in ((1, primary), (other, backup)):
            struct.pack_into("<Q", h, 40, first)
            h[16:20] = bytes(4)
            struct.pack_into("<I", h, 16, binascii.crc32(bytes(h[:92])))
            f.seek(lba * S)
            f.write(h)
        for lba in (1, other):
            h = header(lba)
            assert struct.unpack_from("<Q", h, 40)[0] == first and entries(h)[1] == e
        # The rewrite a card gets on Windows, done to this header: the entries must still be found
        h = header(1)
        struct.pack_into("<Q", h, 72, first - 32)
        assert entries(h)[1] == e
        print("%s: first usable LBA %d -> %d in the headers at LBA 1 and %d" % (path, was, first, other))


main(sys.argv[1], *[int(a) for a in sys.argv[2:3]])
