#!/bin/sh
# Makefile's update target, in the build container: the update file for the
# release card the last image target made (scripts/update-pack.sh), in the
# volume's updates/ folder, then copied to out/ and checked against that
# copy, as copy-out does the card. Replaces any earlier
# xylem-BOARD-CHAIN-*.xup* in /work/updates and out/. Then writes
# out/xylem-update.json, the release manifest, over every update file in out/
# of this release (scripts/update-json.py).
#
#   update-out.sh OUTPUT BOARD CHAIN UID:GID [CHANNEL]
set -eu
OUTPUT=$1 BOARD=$2 CHAIN=$3 OWNER=$4 CHANNEL=${5:-stable}
I=$OUTPUT/images

case $(cat "$I/xylem-variant" 2> /dev/null) in
release) ;;
release-leaf)
	echo "update: $OUTPUT carries a Leaf zip (LEAF_ZIP); build without LEAF_ZIP before running make update" >&2
	exit 1
	;;
*)
	echo "update: $OUTPUT is not a release build (DEV=1 or incomplete); build a release first" >&2
	exit 1
	;;
esac
case $CHAIN in
mainline) kernel=Image.lz4 script=boot.scr ;;
rkuboot) kernel=Image.gz script=rkuboot.scr ;;
*) echo "update: no chain $CHAIN" >&2; exit 1 ;;
esac
. "$OUTPUT/target/etc/xylem/board"
[ -n "${XYLEM_DTB:-}" ] || { echo "update: the board file names no device tree (XYLEM_DTB)" >&2; exit 1; }
v=$OUTPUT/target/etc/xylem/version
number=$(sed -n 's/^version //p' "$v")
build=$(sed -n 's/^build //p' "$v")
name=$(sed -n 's/^name //p' "$v")
[ -n "$number" ] && [ "$number" != dev ] && [ -n "$build" ] || {
	echo "update: $v has no release version ($number / $build); build a release first" >&2
	exit 1
}
case $build in
*-dirty | unknown) echo "update: build id '$build' is not from a clean commit" >&2; exit 1 ;;
esac
[ -z "${XYLEM_VERSION:-}" ] || [ "$number" = "$XYLEM_VERSION" ] || {
	echo "update: built image is version $number, not VERSION=$XYLEM_VERSION; rebuild first" >&2
	exit 1
}

file=xylem-$BOARD-$CHAIN-$number.xup
mkdir -p /work/updates
find /work/updates /out -maxdepth 1 -name "xylem-$BOARD-$CHAIN-*.xup*" -delete
# It names the file that just went; written again below
rm -f /out/xylem-update.json
sh /src/scripts/update-pack.sh "/work/updates/$file" "$I/rootfs.ext4" "$I/$kernel" "$I/$XYLEM_DTB" \
	"$I/$script" "$BOARD" "$CHAIN" "$number" "$build" "$name"
cp "/work/updates/$file" "/out/$file.part"
sync
[ "$(sha256sum < "/work/updates/$file")" = "$(sha256sum < "/out/$file.part")" ] ||
	{ echo "update: the file came out different, not using it" >&2; exit 1; }
chown "$OWNER" "/out/$file.part"
mv "/out/$file.part" "/out/$file"
ls -l "/out/$file"
python3 -I /src/scripts/update-json.py /out "$file" "$CHANNEL" /src/buildroot/common/min-leaf-version
chown "$OWNER" /out/xylem-update.json
