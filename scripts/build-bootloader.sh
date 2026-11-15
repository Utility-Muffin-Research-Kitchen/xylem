#!/bin/sh
# The RG DS Plus bootloader: U-Boot's SPL flow for the RK3568, the same flow
# stock uses (DDR init, SPL, BL31, U-Boot). Rockchip's prebuilt DDR init, SPL
# and BL31 come from rkbin, pinned and checked by sha256; U-Boot is built from
# source. Native aarch64 in the build container, so no cross-compiler.
#
# The SPL on the card is Rockchip's rk356x_spl_v1.14, byte for byte the one
# stock ships. Mainline SPL (built here too, with LED markers) hangs on this
# board before it loads u-boot.itb, found 2026-11-15 by loading each SPL over
# USB in maskrom; Rockchip's loads our u-boot.itb and boots our kernel. Back to
# mainline SPL once we know why.
#
# Output in board/rgdsplus/bootloader: idbloader.img (DDR + SPL, sector 64) and
# u-boot.itb (U-Boot + BL31 in a FIT, 8 MiB). genimage.cfg writes both to the
# card.
set -eu

UBOOT_VERSION=v2025.10
UBOOT_SHA256=5414ee86562abc5ed524c6dc5e092511ad281441020a88e7027de6e83fd16116
# rkbin at a pinned commit (2026-06-26)
RKBIN=3e288fe814e059dd06833495f845cab04ac20a5c

# /src is read-only; the result lands in the work volume and the Makefile
# copies it out to board/rgdsplus/bootloader on the host.
WORK=/work/bootloader
OUT=$WORK/out
SRC=$WORK/u-boot-$UBOOT_VERSION

mkdir -p /work/dl "$WORK/rkbin"

# Rockchip's prebuilt pieces. The board is "DEEP LP3", so LPDDR3: the 1056 MHz
# DDR init. BL31 v1.46, the same version stock ships.
rkbin() {
	f="$WORK/rkbin/$(basename "$1")"
	[ -f "$f" ] || wget -q -O "$f" "https://raw.githubusercontent.com/rockchip-linux/rkbin/$RKBIN/$1"
	echo "$2  $f" | sha256sum -c - >/dev/null
}
rkbin bin/rk35/rk3568_ddr_1056MHz_v1.26.bin 1af305b6930af4d7afe3af8ddc88d1b353427dae451bfdb4a2e1dbc52488f725
rkbin bin/rk35/rk3568_bl31_v1.46.elf c81ac7e8e1fd727cf7f0db62a9aaea760bde2b270e34d98eb264a264b86df749
rkbin bin/rk35/rk356x_spl_v1.14.bin add54b882996c06b3c22f4bdc1bc3f1be90edb5a306d6d72a1c348b452997236

tarball=/work/dl/u-boot-$UBOOT_VERSION.tar.gz
[ -f "$tarball" ] || wget -q -O "$tarball" "https://github.com/u-boot/u-boot/archive/refs/tags/$UBOOT_VERSION.tar.gz"
echo "$UBOOT_SHA256  $tarball" | sha256sum -c -
rm -rf "$SRC"; mkdir -p "$SRC"
tar -C "$SRC" --strip-components=1 -xzf "$tarball"
cd "$SRC"

# The board's U-Boot patches (bring-up LED markers in SPL, for now)
for p in /src/buildroot/board/rgdsplus/u-boot/*.patch; do
	[ -f "$p" ] || continue
	patch -p1 < "$p"
done

# The generic RK3568 EVB config: it brings up the SD and runs distro boot,
# which finds our boot.scr on the FAT partition. The RG DS Plus panels and
# controls aren't U-Boot's concern; it only has to load the kernel.
make evb-rk3568_defconfig

# Bring-up marker while there's no serial console: once U-Boot proper runs,
# the top LED goes green (GPIO0_C4) and red (GPIO3_B6) off; the bottom LED
# (GPIO0_C5) stays on from SPL. See the patch for the register notes.
#
# BOOTDELAY -2: autoboot at once and never check for a key. Speed first (the
# EVB default waits 2 s), and with nothing on the debug UART its RX line can
# pick up noise that reads as a keypress and leaves U-Boot sitting at a prompt.
./scripts/config --set-val BOOTDELAY -2

# Boot our script straight off the card instead of bootstd's scan of every
# device (it never reached boot.scr when booting from the card). The SD slot is
# mmc1 by rk356x-u-boot.dtsi's aliases (the EVB dts says mmc0), so try 1, then
# 0. Markers: the top LED goes off as soon as this runs, amber (green and red)
# once the card answers (mmc dev), and boot.scr turns it red.
./scripts/config --disable BOOTSTD_BOOTCOMMAND --enable USE_BOOTCOMMAND \
	--set-str BOOTCOMMAND 'mw.l 0xfdd60004 0x00100000; for d in 1 0; do if mmc dev ${d}; then mw.l 0xfdd60004 0x00100010; mw.l 0xfe760000 0x40004000; if load mmc ${d}:1 ${scriptaddr} /boot.scr; then setenv devtype mmc; setenv devnum ${d}; setenv distro_bootpart 1; source ${scriptaddr}; fi; fi; done'

# Preboot: the LED marker (top green, bottom on; see the patch for the
# registers), then a power cycle of the card. Its power switch is GPIO0_A5,
# active low (ROCKNIX's vcc3v3_sd, stock's vcc_sd0), which the EVB device tree
# knows nothing about. Booting from the card, U-Boot couldn't read it, though
# it could when SPL came over USB and the ROM hadn't touched the slot. So take
# the pin as a GPIO the way Linux does, and give the card a clean 200 ms off.
./scripts/config --enable USE_PREBOOT \
	--set-str PREBOOT "mw.l 0xfdc20014 0x00ff0000; mw.l 0xfdd6000c 0x00300030; mw.l 0xfdd60004 0x00300030; mw.l 0xfdc6004c 0x0f000000; mw.l 0xfe760008 0x40004000; mw.l 0xfe760000 0x40000000; mw.l 0xfdc20004 0x00f00000; mw.l 0xfdd60008 0x00200020; mw.l 0xfdd60000 0x00200020; sleep 0.2; mw.l 0xfdd60000 0x00200000; sleep 0.05"
make olddefconfig

make -j"$(nproc)" \
	BL31="$WORK/rkbin/rk3568_bl31_v1.46.elf" \
	ROCKCHIP_TPL="$WORK/rkbin/rk3568_ddr_1056MHz_v1.26.bin"

# The card's first stage: our DDR init plus Rockchip's SPL, in place of the
# mainline-SPL idbloader.img the build just made (see the top of this file)
./tools/mkimage -n rk3568 -T rksd \
	-d "$WORK/rkbin/rk3568_ddr_1056MHz_v1.26.bin:$WORK/rkbin/rk356x_spl_v1.14.bin" \
	idbloader-rkspl.img

mkdir -p "$OUT"
cp idbloader-rkspl.img "$OUT/idbloader.img"
cp u-boot.itb "$OUT/"
ls -l "$OUT"
