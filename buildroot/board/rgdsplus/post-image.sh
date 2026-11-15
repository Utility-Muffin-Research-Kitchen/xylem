#!/bin/sh
# Assemble out/sdcard.img from the kernel, device tree, boot script, root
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
support/scripts/genimage.sh -c "$BOARD_DIR/genimage.cfg"
