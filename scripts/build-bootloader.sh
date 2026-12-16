#!/bin/sh
# The RG DS Plus bootloader: U-Boot's SPL flow for the RK3568, the same flow
# stock uses (DDR init, SPL, BL31, U-Boot). Rockchip's prebuilt DDR init, SPL
# and BL31 come from rkbin, pinned and checked by sha256; U-Boot is built from
# source. Native aarch64 in the build container, so no cross-compiler.
#
# The SPL is mainline's, built here (2026-11-17). It used to hang on this board
# because its card setup cut the card's power; u-boot/0020 holds the power pin.
# Against Rockchip's rk356x_spl_v1.14, which stock ships and the card carried
# until then: 91 KB for the boot ROM to read instead of 257 (the ROM reads the
# card at about 3.6 MB/s), u-boot.itb read at 50 MHz instead of 25, and no
# hash check. About 150 ms less from power-on to U-Boot (docs/bring-up.md).
# Rockchip's SPL is still fetched: sent over USB in maskrom with the DDR init,
# it boots a card whose own first stage doesn't (local recovery).
#
# Output in board/rgdsplus/bootloader: idbloader.img (DDR + SPL, sector 64) and
# u-boot.itb (U-Boot + BL31 in a FIT, 8 MiB). genimage.cfg writes both to the
# card.
#
#   build-bootloader.sh [BOARD]
#
# The patches are the board's series (board/BOARD/u-boot/series), each from
# the family's pool (common/u-boot) unless the board's own folder has one of
# that name, over the board's config (board/BOARD/u-boot/BOARD.config). The
# rest here is still the RG DS Plus's alone: the RK3568 EVB defconfig, and
# which of rkbin's DDR init and BL31 it takes. A second board brings its own.
set -eu

BOARD=${1:-rgdsplus}
BOARD_DIR=/src/buildroot/board/$BOARD
POOL=/src/buildroot/common/u-boot
[ -f "$BOARD_DIR/u-boot/series" ] || { echo "build-bootloader: no $BOARD_DIR/u-boot/series" >&2; exit 1; }

UBOOT_VERSION=v2025.10
UBOOT_SHA256=5414ee86562abc5ed524c6dc5e092511ad281441020a88e7027de6e83fd16116
# rkbin at a pinned commit (2026-06-26)
RKBIN=3e288fe814e059dd06833495f845cab04ac20a5c

# /src is read-only; the result lands in the work volume and the Makefile
# copies it out to board/BOARD/bootloader on the host.
WORK=/work/bootloader-$BOARD
OUT=$WORK/out
SRC=$WORK/u-boot-$UBOOT_VERSION

mkdir -p /work/dl "$WORK/rkbin"

# Rockchip's prebuilt pieces. The RG DS Plus is "DEEP LP3", so LPDDR3: the
# 1056 MHz DDR init. BL31 v1.46, the same version stock ships. On the MLP1,
# stock's SPL runs from the eMMC, and units without an eMMC carry stock's own
# first stage on the card: rk3566_ddr_1056MHz_v1.21 and rk356x_spl_v1.14.
rkbin() {
	f="$WORK/rkbin/$(basename "$2")"
	[ -f "$f" ] || wget -q -O "$f" "https://raw.githubusercontent.com/rockchip-linux/rkbin/$1/$2"
	echo "$3  $f" | sha256sum -c - >/dev/null
}
rkbin "$RKBIN" bin/rk35/rk3568_ddr_1056MHz_v1.26.bin 1af305b6930af4d7afe3af8ddc88d1b353427dae451bfdb4a2e1dbc52488f725
rkbin "$RKBIN" bin/rk35/rk3568_bl31_v1.46.elf c81ac7e8e1fd727cf7f0db62a9aaea760bde2b270e34d98eb264a264b86df749
rkbin "$RKBIN" bin/rk35/rk356x_spl_v1.14.bin add54b882996c06b3c22f4bdc1bc3f1be90edb5a306d6d72a1c348b452997236
if [ "$BOARD" = mlp1 ]; then
	DDR_RKBIN=f2f49cc9c4285164a158f63738866fd8cf135628
	rkbin "$DDR_RKBIN" bin/rk35/rk3566_ddr_1056MHz_v1.21.bin 8c9bf50c0d9220fecd13de06e0b69119c4e10efff83b061e3f09995995ffc8b6
fi

tarball=/work/dl/u-boot-$UBOOT_VERSION.tar.gz
[ -f "$tarball" ] || wget -q -O "$tarball" "https://github.com/u-boot/u-boot/archive/refs/tags/$UBOOT_VERSION.tar.gz"
echo "$UBOOT_SHA256  $tarball" | sha256sum -c -
rm -rf "$SRC"; mkdir -p "$SRC"
tar -C "$SRC" --strip-components=1 -xzf "$tarball"
cd "$SRC"

# The board's U-Boot patches, in its series' order: each says what it changes
# and why. A name the series has and neither folder does stops the build.
for p in $(grep -v -e '^#' -e '^$' "$BOARD_DIR/u-boot/series"); do
	if [ -f "$BOARD_DIR/u-boot/$p" ]; then
		patch -p1 < "$BOARD_DIR/u-boot/$p"
	elif [ -f "$POOL/$p" ]; then
		patch -p1 < "$POOL/$p"
	else
		echo "build-bootloader: $BOARD's series names $p, which is in neither $BOARD_DIR/u-boot nor $POOL" >&2
		exit 1
	fi
done

# The generic RK3568 EVB config: it brings up the SD and runs our boot command,
# which loads boot.scr from the FAT partition. The boards' panels and controls
# aren't U-Boot's concern; it only has to load the kernel. Each board's changes
# on top, each with its reason, are in BOARD.config.
make evb-rk3568_defconfig
scripts/kconfig/merge_config.sh -m .config "$BOARD_DIR/u-boot/$BOARD.config"
make olddefconfig

has_line() {
	case $1 in
	"# "*) o=${1#\# }; o=${o%% *}; ! grep -q "^$o=" .config ;;
	*) grep -qxF -- "$1" .config ;;
	esac
}
missing=$(grep -E '^(CONFIG_[A-Za-z0-9_]+=|# CONFIG_[A-Za-z0-9_]+ is not set$)' "$BOARD_DIR/u-boot/$BOARD.config" |
	while IFS= read -r line; do has_line "$line" || echo "$line"; done)
if [ -n "$missing" ]; then
	echo "build-bootloader: dropped from $BOARD's U-Boot config:" >&2
	echo "$missing" >&2
	exit 1
fi

export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}"

make -j"$(nproc)" \
	BL31="$WORK/rkbin/rk3568_bl31_v1.46.elf" \
	ROCKCHIP_TPL="$WORK/rkbin/rk3568_ddr_1056MHz_v1.26.bin"

mkdir -p "$OUT"
if [ "$BOARD" = mlp1 ]; then
	cp u-boot.itb "$OUT/"
	./tools/mkimage -n rk3568 -T rksd \
		-d "$WORK/rkbin/rk3566_ddr_1056MHz_v1.21.bin:$WORK/rkbin/rk356x_spl_v1.14.bin" \
		"$OUT/idbloader.img"
	head -c 4 "$OUT/idbloader.img" | grep -q RKNS || {
		echo "build-bootloader: no RKNS header in $OUT/idbloader.img" >&2
		exit 1
	}
else
	# The card's first stage is the build's idbloader.img: the DDR init and
	# mainline SPL
	cp idbloader.img u-boot.itb "$OUT/"
fi
ls -l "$OUT"
