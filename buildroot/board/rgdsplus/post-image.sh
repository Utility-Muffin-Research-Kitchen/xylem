#!/bin/sh
# Assemble images/sdcard.img from the kernel, device tree, boot script, root
# filesystem and the bootloader. The bootloader (make bootloader) must have run
# first; if it hasn't, say so rather than making an unbootable card.
set -eu
BOARD_DIR=$(dirname "$0")
BOOTLOADER="$BOARD_DIR/bootloader"

if [ ! -f "$BOOTLOADER/idbloader.img" ] || [ ! -f "$BOOTLOADER/u-boot.itb" ]; then
	echo "no bootloader in $BOOTLOADER: run 'make bootloader' first" >&2
	exit 1
fi
cp "$BOOTLOADER/idbloader.img" "$BOOTLOADER/u-boot.itb" "$BINARIES_DIR/"

# The program boot.cmd starts as init has to be in the root: a missing one
# panics the kernel at every boot
init=$(sed -n '/^setenv bootargs/s/.*[" ]init=\([^ "]*\).*/\1/p' "$BOARD_DIR/boot.cmd" | sort -u)
[ -n "$init" ] && [ -x "$TARGET_DIR$init" ] || {
	echo "post-image: boot.cmd starts init=${init:-?}, which the root hasn't" >&2
	exit 1
}

# The kernel goes on the card LZ4-compressed, still named /Image: booti
# recognizes LZ4 by its first bytes and unpacks it itself. 7.1 MB read in about
# 104 ms and unpacked in about 60 ms (common/u-boot/0008), against about 204 ms to
# read the plain 14 MB. The frame format with independent blocks, which is what
# U-Boot's LZ4 takes (the kernel's own Image.lz4 is LZ4's legacy format).
"$HOST_DIR/bin/lz4" -9 -BI -f -q "$BINARIES_DIR/Image" "$BINARIES_DIR/Image.lz4"
cp "$BINARIES_DIR/boot.scr" "$BINARIES_DIR/boot.good.scr"
support/scripts/genimage.sh -c "$BOARD_DIR/genimage.cfg"

# The table's first usable LBA: 34, as stock's cards have, not past u-boot.itb
# where genimage puts it. With that a card written with Rufus on Windows
# doesn't boot: its primary header comes out with the entries' LBA at first
# usable less 32, inside the boot loader (common/gpt-first-usable.py). The
# build container's own Python.
/usr/bin/python3 -I "$BOARD_DIR/../../common/gpt-first-usable.py" "$BINARIES_DIR/sdcard.img"
