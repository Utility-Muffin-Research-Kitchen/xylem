#!/bin/sh
# Assemble images/sdcard.img for the Miniloong Pocket 1 from the kernel,
# device tree, boot script, root filesystem and the bootloader. The bootloader
# (make BOARD=mlp1 bootloader) must have run first; if it hasn't, say so
# rather than making an unbootable card.
set -eu
BOARD_DIR=$(dirname "$0")
BOOTLOADER="$BOARD_DIR/bootloader"

if [ ! -f "$BOOTLOADER/idbloader.img" ] || [ ! -f "$BOOTLOADER/u-boot.itb" ]; then
	echo "no bootloader in $BOOTLOADER: run 'make BOARD=mlp1 bootloader' first" >&2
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
# recognizes LZ4 by its first bytes and unpacks it itself (common/u-boot/0008).
"$HOST_DIR/bin/lz4" -9 -BI -f -q "$BINARIES_DIR/Image" "$BINARIES_DIR/Image.lz4"
cp "$BINARIES_DIR/boot.scr" "$BINARIES_DIR/boot.good.scr"
support/scripts/genimage.sh -c "$BOARD_DIR/genimage.cfg"

# Set first_usable_lba to 34 (past the GPT entries at LBA 2..33, rather than
# genimage's 688 past idbloader.img at sector 64) so cards written with Rufus
# on Windows still boot.
/usr/bin/python3 -I "$BOARD_DIR/../../common/gpt-first-usable.py" "$BINARIES_DIR/sdcard.img"
