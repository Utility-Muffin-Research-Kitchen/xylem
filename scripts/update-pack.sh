#!/bin/sh
# The update file (XYLEM-OS-1 "The update file", format 1) from a release
# build's parts: what /usr/sbin/xylem-update takes from the LEAF drive to
# replace the root, the kernel, the device tree and the boot script. Run by
# Makefile's update target in the build container, and by scripts/test-update.sh
# for its test files.
#
#   update-pack.sh OUT ROOT KERNEL DEVICETREE BOOTSCR BOARD CHAIN VERSION BUILD [NAME]
#
# ROOT is the root file system image as the slot takes it (rootfs.ext4),
# KERNEL the kernel as the chain's boot script loads it (Image.lz4 on the
# mainline chain, Image.gz on rkuboot), BOOTSCR the chain's boot script image
# (boot.scr, rkuboot.scr). OUT is written whole or not at all.
#
# GZIP_LEVEL (6) for the root, SLOT_SIZE (1 GiB) the slot it is made for.
# XUP_FORMAT changes the format line, and XUP_VERSION_LINE writes that as the
# version line in place of VERSION, for the tests' refusal cases only.
set -eu

[ $# -ge 9 ] || { echo "usage: update-pack.sh OUT ROOT KERNEL DEVICETREE BOOTSCR BOARD CHAIN VERSION BUILD [NAME]" >&2; exit 2; }
OUT=$1 ROOT=$2 KERNEL=$3 DTB=$4 SCR=$5 BOARD=$6 CHAIN=$7 VERSION=$8 BUILD=$9
shift 9
NAME=${1:-}
SLOT_SIZE=${SLOT_SIZE:-1073741824}
FORMAT=${XUP_FORMAT:-1}

die() { echo "update-pack: $*" >&2; exit 1; }
for f in "$ROOT" "$KERNEL" "$DTB" "$SCR"; do
	[ -f "$f" ] || die "no $f"
done
case $VERSION in
'' | *[!0-9.]* | .* | *. | *..*) die "the version is numbers joined by dots, not '$VERSION'" ;;
esac
case $BUILD in '' | *[!A-Za-z0-9._+-]*) die "the build is one word, not '$BUILD'" ;; esac
case $NAME in *"
"*) die "the name is one line" ;; esac
size() { wc -c < "$1" | tr -d ' '; }
sha() { sha256sum "$1" | cut -d' ' -f1; }

root_size=$(size "$ROOT")
[ "$root_size" -le "$SLOT_SIZE" ] || die "the root image ($root_size bytes) is bigger than the slot ($SLOT_SIZE)"
# A U-Boot legacy image (27 05 19 56) of type script (6, at byte 30)
set -- $(od -An -v -tx1 -N31 "$SCR")
[ "$1$2$3$4" = 27051956 ] && [ "${31}" = 06 ] || die "$SCR isn't a U-Boot script image"

W=$OUT.parts
rm -rf "$W"
mkdir -p "$W"
trap 'rm -rf "$W"' EXIT
gzip -n -"${GZIP_LEVEL:-6}" -c "$ROOT" > "$W/root.ext4.gz"
cp "$KERNEL" "$W/kernel"
cp "$DTB" "$W/devicetree"
cp "$SCR" "$W/boot.scr"
{
	echo "xylem-update $FORMAT"
	echo "board $BOARD"
	echo "chain $CHAIN"
	echo "version ${XUP_VERSION_LINE:-$VERSION}"
	echo "build $BUILD"
	[ -z "$NAME" ] || echo "name $NAME"
	echo "slot_size $SLOT_SIZE"
	echo "root_size $root_size"
	echo "root_sha256 $(sha "$ROOT")"
	for m in root.ext4.gz kernel devicetree boot.scr; do
		echo "member $m $(size "$W/$m") $(sha "$W/$m")"
	done
} > "$W/manifest"

# The members in order; with GNU tar, the same bytes from the same parts
GNU=
tar --version 2> /dev/null | grep -q 'GNU tar' && GNU="--format=ustar --owner=0 --group=0 --numeric-owner --mtime=@0 --mode=0644"
# shellcheck disable=SC2086
tar -C "$W" $GNU -cf "$OUT.part" manifest root.ext4.gz kernel devicetree boot.scr
mv "$OUT.part" "$OUT"
echo "update-pack: $OUT, $(size "$OUT") bytes, manifest $(sha "$W/manifest")"
