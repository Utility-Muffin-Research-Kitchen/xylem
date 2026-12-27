#!/bin/sh
# Tests /etc/init.d/storage, the card's data and games partitions, on copies of
# the built card image attached as loop devices, in a privileged container
# that runs the image's own root filesystem: its busybox, sfdisk, partx and
# exfatprogs, against Docker's kernel. The card's root partition is mounted
# read-only throughout, as on the unit, so the kernel can't re-read the
# partition table and the script has to add the games partition on its own.
#
#   make && scripts/test-storage.sh             (VOLUME=, BOARD= as for make)
#   make DEV=1 && DEV=1 scripts/test-storage.sh
#
# A fresh card's first boot and the boots after it, USB storage mode, a power
# cut, a card copied onto a bigger one, a games partition a computer made
# FAT32, a second card (FAT and exFAT, held for a repair, one that won't
# mount, with and without partitions, and found by its slot), cards it must
# leave alone, and a card flashed over: files on LEAF,
# the image written over the card as dd, balenaEtcher and Raspberry Pi
# Imager write it, and the files compared by SHA-256 after the next boot. The
# earlier card is made by this same script.
#
# Across layouts: a card another layout made, flashed with this image. The
# layouts' cards are made by genimage from the board's own genimage.cfg
# (--cards, into the Docker volume CARDS), with empty ext4s for root and data
# and stand-ins for the boot loader and the FAT, which the storage script
# never reads, and the root another size: one whose LEAF is 4 MiB further on
# (as the MLP1's two boot chains differ), one whose LEAF is 4 MiB sooner, and
# Green Genes' DS Plus lab card (a 3 GiB root, LEAF 2 GiB further on).
#
# From Green Genes' gg-test-storage.sh (its main at 1733a12). Partitions are
# found by their GPT names, so it works for any board's layout. It tests the
# script in the source tree, so a change to it needs no rebuild.
set -eu

# What to test, relative to the repository; each can be given in the
# environment
BOARD=${BOARD:-rgdsplus}
VOLUME=${VOLUME:-xylem-work}
BUILDER=${BUILDER:-xylem-builder}
ROOTFS=${ROOTFS:-/work/output-$BOARD/images/rootfs.ext2}
CARD_IMAGE=${CARD_IMAGE:-out/xylem-$BOARD${DEV:+-dev}.img}
SCRIPT=${SCRIPT:-buildroot/common/rootfs-overlay/etc/init.d/storage}
# The Docker volume the layouts' cards are made in, removed at the end, and
# the image the built root is imported as: names of their own, so a test of
# another tree's (Green Genes' storage-test) running beside this one keeps
# its own
CARDS=${CARDS:-xylem-test-storage-cards}
TEST_IMAGE=${TEST_IMAGE:-xylem-storage-test-$BOARD-$$}

# Each layout's card, by genimage from the board's genimage.cfg card image
# (sdcard.img), in the builder with the build volume's genimage
if [ "${1:-}" = --cards ]; then
	G=/work/output-$BOARD/host/bin/genimage
	[ -x "$G" ] || { echo "no genimage at $G: build first" >&2; exit 1; }
	W=/tmp/cards
	rm -rf $W
	mkdir -p $W/in $W/root
	cd $W/in
	for f in idbloader.img u-boot.itb; do
		truncate -s 64K $f
	done
	truncate -s 64M boot.vfat
	truncate -s 256M data.ext4
	mke2fs -q -F -t ext4 -L data data.ext4
	for m in 1020 1028 3072; do
		truncate -s ${m}M root$m.ext4
		mke2fs -q -F -t ext4 root$m.ext4
	done
	layout_card() { # layout_card NAME ROOT-MIB
		sed -n '/^image sdcard.img {/,/^}/p' "/src/buildroot/board/$BOARD/genimage.cfg" |
			awk -v m="$2" '
				/^[[:space:]]*partition rootfs \{/ { in_root = 1 }
				/^[[:space:]]*partition data \{/ { in_data = 1 }
				in_root && /^[[:space:]]*size[[:space:]]*=/ { next }
				in_data && /^[[:space:]]*offset[[:space:]]*=/ { printf "\t\toffset = %dM\n", 80 + m; next }
				/^[[:space:]]*\}/ { in_root = 0; in_data = 0 }
				{ print }
			' > $W/$1.cfg
		ln -sf root$2.ext4 rootfs.ext4
		rm -rf $W/tmp $W/out
		"$G" --config $W/$1.cfg --rootpath $W/root --tmppath $W/tmp --inputpath $W/in \
			--outputpath $W/out > $W/$1.log 2>&1 || { cat $W/$1.log >&2; exit 1; }
		cp --sparse=always $W/out/sdcard.img /cards/$1.img
		rm -f $W/out/sdcard.img
	}
	layout_card further 1028
	layout_card sooner 1020
	layout_card dslab 3072
	exit 0
fi

if [ "${1:-}" != --inside ]; then
	cd "$(dirname "$0")/.."
	[ -f "$CARD_IMAGE" ] || { echo "no $CARD_IMAGE: build the image first" >&2; exit 1; }
	cleanup() {
		docker rmi -f "$TEST_IMAGE" > /dev/null 2>&1 || :
		docker volume rm -f "$CARDS" > /dev/null 2>&1 || :
	}
	trap cleanup EXIT INT TERM
	# The built root filesystem as a Docker image
	docker run --rm --privileged --user root -v "$VOLUME":/work:ro "$BUILDER" sh -c "
		set -e; mkdir -p /mnt/r; mount -o loop,ro $ROOTFS /mnt/r
		tar -C /mnt/r -c .; umount /mnt/r" | docker import - "$TEST_IMAGE" > /dev/null
	docker volume rm "$CARDS" > /dev/null 2>&1 || :
	docker run --rm --user root --tmpfs /tmp:rw,exec,size=4g -v "$VOLUME":/work:ro -v "$PWD":/src:ro -v "$CARDS":/cards \
		-e BOARD="$BOARD" "$BUILDER" sh "/src/scripts/${0##*/}" --cards
	status=0
	docker run --rm --privileged --tmpfs /tmp:rw,exec,size=10g -v "$PWD":/src:ro -v "$CARDS":/cards:ro \
		-e CARD_IMAGE="$CARD_IMAGE" -e SCRIPT="$SCRIPT" "$TEST_IMAGE" \
		/bin/sh "/src/scripts/${0##*/}" --inside || status=$?
	exit $status
fi

STORAGE=/src/$SCRIPT
# The kernel's own /dev. A loop device's partitions can get new numbers when
# the kernel reads the card's table again, and a node made by hand then names
# nothing: on OrbStack's kernel (7.2.12) a run stopped at "a second card,
# exFAT" or lost a score of checks. devtmpfs follows the kernel's numbers.
mount -t devtmpfs devtmpfs /dev

# settle DISK: wait until every partition of DISK opens, with the same numbers
# twice running. Gives up after about 3 s.
settle() {
	settle_last= settle_tries=0
	while :; do
		settle_now=
		for settle_part in /sys/block/"$1"/"$1"p*; do
			[ -e "$settle_part/dev" ] || continue
			if dd if="/dev/${settle_part##*/}" of=/dev/null bs=512 count=1 2> /dev/null; then
				settle_now="$settle_now$(cat "$settle_part/dev") "
			else
				settle_now="$settle_now- "
			fi
		done
		case $settle_now in
		*-*) ;;
		*) [ -n "$settle_now" ] && [ "$settle_now" = "$settle_last" ] && return 0 ;;
		esac
		settle_last=$settle_now
		settle_tries=$((settle_tries + 1))
		if [ $settle_tries -ge 15 ]; then
			echo "settle: $1 never settled: $settle_now"
			for settle_part in /sys/block/"$1"/"$1"p*; do
				echo "  ${settle_part##*/} $(cat "$settle_part/dev") start=$(cat "$settle_part/start") size=$(cat "$settle_part/size")"
			done
			return 1
		fi
		usleep 200000
	done
}
T=/tmp/storage-test
GIB=1073741824
PASS=0 FAIL=0
mkdir -p $T
# One copy of the image, read for every card
cp "/src/$CARD_IMAGE" $T/image.img
IMAGE=$T/image.img

ok() { PASS=$((PASS + 1)); echo "  ok   $*"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $*"; sed 's/^/         | /' $T/kmsg 2>/dev/null; }
check() { # check DESCRIPTION COMMAND...
	what=$1; shift
	if "$@" > /dev/null 2>&1; then ok "$what"; else bad "$what"; fi
}

# Sparse copy of a file with multi-GiB holes: BusyBox cp has no --sparse flag,
# so copying an 8 GiB test card would expand all trailing zeroes in tmpfs.
sparse_cp() { # sparse_cp SRC DST
	rm -f "$2"
	: > "$2"
	truncate -s 64M "$T/.zero64"
	i=0
	while :; do
		dd if="$1" bs=64M skip=$i count=1 of="$T/.slice64" 2> /dev/null
		[ -s "$T/.slice64" ] || break
		cmp -s "$T/.slice64" "$T/.zero64" ||
			dd if="$T/.slice64" of="$2" bs=64M seek=$i conv=notrunc 2> /dev/null
		i=$((i + 1))
	done
	rm -f "$T/.slice64" "$T/.zero64"
}

# A card: the image copied into a file of the given size, the way a flashed
# card is, with the image's backup GPT left where the image ended
card() { # card FILE BYTES [FROM]
	if [ -n "${3:-}" ]; then
		sparse_cp "$3" "$1"
	else
		cp "$IMAGE" "$1"
	fi
	truncate -s "$2" "$1"
}

attach() { # attach FILE: sets LOOP and DISK, mounts root read-only
	again=0
	while :; do
		LOOP=$(losetup -f)
		losetup -P "$LOOP" "$1"
		DISK=${LOOP#/dev/}
		settle "$DISK" > /dev/null 2>&1 && break
		# Partitions that won't open on this attach: another attach gets them
		# other numbers.
		again=$((again + 1))
		echo "  (attach: the partitions of $LOOP didn't open; attaching again, $again)"
		losetup -d "$LOOP"
		[ $again -lt 8 ] || { echo "attach: gave up"; exit 1; }
		sleep 2
	done
	mkdir -p $T/root $T/data $T/sdcard $T/roms
	mount -t ext4 -o ro "$(part rootfs)" $T/root
	: > $T/kmsg
}

# No udev in the container: devtmpfs makes the nodes, and this waits for them
nodes() { settle "$DISK"; }

detach() {
	for m in $T/roms $T/sdcard $T/data $T/root; do
		grep -q " $m " /proc/mounts && umount "$m"
	done
	losetup -d "$LOOP"
	rm -f $T/games-added
}

# usb_storage: a boot in USB storage mode (S55usbstorage's flag there). The
# second card is $ROMS_DEV when a test makes one, or looked for in the slot
# $ROMS_SLOT, else none; the card repair runner's state is on the test's data
# partition.
ROMS_DEV= ROMS_SLOT=
storage() {
	XYLEM_STORAGE_DISK=$DISK XYLEM_STORAGE_DATA=$T/data XYLEM_STORAGE_MOUNT=$T/sdcard \
		XYLEM_STORAGE_KMSG=$T/kmsg XYLEM_STORAGE_USB=$T/usb-storage${USB:+-on} \
		XYLEM_STORAGE_ADDED=$T/games-added \
		XYLEM_STORAGE_ROMS=$T/roms XYLEM_STORAGE_ROMS_SLOT=$ROMS_SLOT \
		XYLEM_STORAGE_ROMS_DEV=$([ -n "$ROMS_SLOT" ] || echo "${ROMS_DEV:-none}") \
		UMRK_STORAGE_REPAIR_DIR=$T/data/leaf/storage-repair PATH=${CUT:+$T/cut:}$PATH \
		sh ${WHICH:-$STORAGE} "$@"
}
usb_storage() { USB=1 storage "$@"; }
# A power cut: the script killed as it asks sfdisk to add the games entry
mkdir -p $T/cut
cat > $T/cut/sfdisk << EOF
#!/bin/sh
case "\$*" in *--append*)
	in=\$(cat)
	case "\$in" in *name=games*) kill -9 \$PPID; exit 1 ;; esac
	printf '%s\n' "\$in" | exec $(command -v sfdisk) "\$@" ;;
esac
exec $(command -v sfdisk) "\$@"
EOF
chmod +x $T/cut/sfdisk
power_cut() { CUT=1 storage "$@"; }
fails() { ! "$@"; }

# A partition's number and device by GPT name (numbers differ by board: the
# MLP1's uboot entry comes before data)
pnum() { # pnum NAME [DISK-OR-FILE]
	sfdisk --dump "${2:-$LOOP}" 2> /dev/null | sed -n "s/^[^ ]*[^0-9]\([0-9]*\) :.*name=\"$1\".*/\1/p"
}
part() { echo "/dev/${DISK}p$(pnum "$1")"; }
# A partition's field from sfdisk --dump, by GPT name: start, size, type,
# uuid, attrs (only to tell none from some: its commas split it)
field() { # field NAME FIELD [DISK-OR-FILE]
	sfdisk --dump "${3:-$LOOP}" 2> /dev/null | grep "name=\"$1\"" | tr ',' '\n' | sed -n "s/^.*[ :]$2= *//p" | tr -d '"'
}
sectors() { cat "/sys/block/$DISK/size"; }
mounted() { grep -q " $1 $2 " /proc/mounts; }
logged() { grep -q "$1" $T/kmsg; }
dirty() { [ $(( $(od -An -tu1 -j106 -N1 "$(part games)") & 2 )) -ne 0 ]; }
clean() { ! dirty; }
label_is() { { exfatlabel "$(part games)" || tune.exfat -l "$(part games)"; } 2>&1 | grep -q "$1"; }

# Root B: right after data, 1 GiB, root A's type, hidden and no-automount,
# the script's fixed PARTUUID, and LEAF starting where it ends, or after
# that (before: a LEAF another layout put further on). Only beside a 1 GiB
# root A.
ROOTB_UUID=D1A638C0-13CC-57E7-BD9C-35D7EE3FD1E0
rootb_wanted() { [ "$(field rootfs size)" = 2097152 ]; }
rootb_ok() { # rootb_ok [before]
	if ! rootb_wanted; then
		check "no root B beside a root A of $(field rootfs size) sectors" [ -z "$(pnum rootfs_b)" ]
		return
	fi
	de=$(( $(field data start) + $(field data size) ))
	check "root B starts where data ends ($de)" [ "$(field rootfs_b start)" = "$de" ]
	check "root B is 1 GiB" [ "$(field rootfs_b size)" = 2097152 ]
	check "root B's PARTUUID is $ROOTB_UUID" [ "$(field rootfs_b uuid)" = $ROOTB_UUID ]
	check "root B has root A's type" [ "$(field rootfs_b type)" = "$(field rootfs type)" ]
	check "root B is hidden and no-automount" sh -c "sfdisk --dump $LOOP | grep 'name=\"rootfs_b\"' | grep -q 'GUID:62,63'"
	if [ "${1:-}" = before ]; then
		check "games starts after root B ends ($((de + 2097152)))" [ "$(field games start)" -gt $((de + 2097152)) ]
	else
		check "games starts where root B ends" [ "$(field games start)" = $((de + 2097152)) ]
	fi
}

echo "== a fresh 8 GiB card: the first boot"
card $T/card.img $((8 * GIB))
attach $T/card.img
check "start succeeds" storage start
nodes
check "games names the partition this boot added" [ "$(storage games)" = "${DISK}p$(pnum games)" ]
start=$(field games start) size=$(field games size)
data_end=$(( $(field data start) + $(field data size) ))
want=$(( (data_end + 2097152 + 8191) / 8192 * 8192 ))
check "games starts 1 GiB after data, 4 MiB aligned ($start, want $want)" [ "$start" = "$want" ]
rootb_ok
# sfdisk ends it on a 1 MiB boundary at or before the last usable sector
end=$((start + size)) last=$(( $(sectors) - 33 ))
check "games runs to within 1 MiB of the card's end ($end of $last)" [ "$end" -le "$last" -a "$end" -gt $((last - 2048)) ]
check "the backup GPT is at the end of the card" sh -c "sfdisk --dump $LOOP | grep -q 'last-lba: $(( $(sectors) - 34 ))'"
check "32 KiB clusters (shift 6 at byte 109)" [ "$(od -An -tu1 -j109 -N1 "$(part games)" | tr -d ' ')" = 6 ]
check "games is mounted exFAT" mounted $T/sdcard exfat
check "data is mounted ext4" mounted $T/data ext4
check "the creating mark is gone" [ ! -e $T/data/xylem/games-creating ]
check "Spotlight is kept off" [ -e $T/sdcard/.metadata_never_index ]
check "xylem.log says what happened" grep -q "formatted exFAT" $T/sdcard/xylem.log
for p in xylem-boot rootfs data; do
	check "$p keeps hidden and no-automount" sh -c "sfdisk --dump $LOOP | grep 'name=\"$p\"' | grep -q 'GUID:62,63'"
done
check "games has no attributes" [ -z "$(field games attrs)" ]
[ -z "$(pnum uboot)" ] || check "uboot is left without attributes" [ -z "$(field uboot attrs)" ]
echo "hello" > $T/sdcard/game.txt
cp $T/sdcard/xylem.log $T/log.first
check "stop succeeds" storage stop
check "games is unmounted" sh -c "! grep -q ' $T/sdcard ' /proc/mounts"
check "games is exFAT, label LEAF" label_is LEAF
check "games is clean after stop" clean

echo "== the next boot: mounts, writes nothing"
detach
attach $T/card.img
t0=$(cut -d' ' -f1 /proc/uptime)
check "start succeeds" storage start
t1=$(cut -d' ' -f1 /proc/uptime)
echo "  (start took $(echo "$t0 $t1" | awk '{printf "%.0f", ($2 - $1) * 1000}') ms in the container)"
check "nothing logged" [ ! -s $T/kmsg ]
check "the game is still there" grep -q hello $T/sdcard/game.txt
check "xylem.log unchanged" cmp -s $T/log.first $T/sdcard/xylem.log
storage stop
detach

echo "== the data partition alone first (S55usbstorage), then the rest"
attach $T/card.img
check "data succeeds" storage data
check "data is mounted ext4" mounted $T/data ext4
check "games isn't mounted" sh -c "! grep -q ' $T/sdcard ' /proc/mounts"
check "games names the games partition" [ "$(storage games)" = "${DISK}p$(pnum games)" ]
check "start succeeds" storage start
check "games is mounted exFAT" mounted $T/sdcard exfat
check "nothing logged" [ ! -s $T/kmsg ]
storage stop
detach

echo "== USB storage mode: games left unmounted for the computer"
attach $T/card.img
: > $T/usb-storage-on
check "start succeeds" usb_storage start
check "data is mounted ext4" mounted $T/data ext4
check "games isn't mounted" sh -c "! grep -q ' $T/sdcard ' /proc/mounts"
check "it said so" logged "USB storage mode"
check "nothing written where games would be" [ ! -e $T/sdcard/xylem.log ]
storage stop
check "data is unmounted at stop" sh -c "! grep -q ' $T/data ' /proc/mounts"
detach
rm -f $T/usb-storage-on

echo "== after a power cut: dirty, repaired before the mount"
attach $T/card.img
b=$(od -An -tu1 -j106 -N1 "$(part games)" | tr -d ' ')
printf "\\$(printf '%03o' $((b | 2)))" | dd of="$(part games)" bs=1 seek=106 count=1 conv=notrunc 2> /dev/null
check "the volume reads dirty" dirty
check "start succeeds" storage start
check "it said so" logged "wasn't unmounted cleanly"
check "fsck.exfat finished with status 0" logged "status 0"
check "the game is still there" grep -q hello $T/sdcard/game.txt
storage stop
check "clean afterwards" clean
detach

echo "== the card copied onto a bigger one: kept as it is"
card $T/big.img $((12 * GIB)) $T/card.img
attach $T/big.img
before=$(field games size)
check "start succeeds" storage start
check "not formatted" sh -c "! grep -q formatted $T/kmsg"
check "the game is still there" grep -q hello $T/sdcard/game.txt
check "games not grown" [ "$(field games size)" = "$before" ]
storage stop
detach
rm -f $T/big.img

echo "== power lost during the first boot's format: finished on the next"
card $T/cut.img $((8 * GIB))
attach $T/cut.img
storage start > /dev/null 2>&1
storage stop
detach
attach $T/cut.img
mount -t ext4 "$(part data)" $T/data && : > $T/data/xylem/games-creating && umount $T/data
dd if=/dev/zero of="$(part games)" bs=1M count=4 2> /dev/null
check "start succeeds" storage start
check "it said so" logged "never finished; formatting it"
check "games is mounted exFAT" mounted $T/sdcard exfat
check "the mark is gone" [ ! -e $T/data/xylem/games-creating ]
storage stop
detach

echo "== a games partition made FAT32 on a computer: mounted as FAT"
attach $T/cut.img
{ mkfs.vfat "$(part games)" || mkdosfs "$(part games)"; } > $T/mkfs.out 2>&1 || { echo "  (mkfs.vfat: $(tail -1 $T/mkfs.out))"; }
check "start succeeds" storage start
check "it said so" logged "isn't exFAT"
check "games is mounted vfat" mounted $T/sdcard vfat
storage stop
detach
rm -f $T/cut.img

# A second card: one partition, as a computer formats one, on its own loop
# device. Sets ROMS_DEV to the partition, which storage() then hands over.
second() { # second FILE vfat|exfat
	rm -f "$1"
	truncate -s 256M "$1"
	echo 'start=2048, type=c' | sfdisk --quiet "$1" > /dev/null 2>&1
	again=0
	while :; do
		SLOOP=$(losetup -f)
		losetup -P "$SLOOP" "$1"
		s=${SLOOP#/dev/}
		settle "$s" > /dev/null 2>&1 && break
		again=$((again + 1))
		echo "  (second: the partition of $SLOOP didn't open; attaching again, $again)"
		losetup -d "$SLOOP"
		[ $again -lt 8 ] || { echo "second: gave up"; exit 1; }
		sleep 2
	done
	ROMS_DEV=/dev/${s}p1
	case "$2" in
	vfat) { mkdosfs "$ROMS_DEV" || mkfs.vfat "$ROMS_DEV"; } > /dev/null 2>&1 ;;
	exfat) mkfs.exfat "$ROMS_DEV" > /dev/null 2>&1 ;;
	esac
}
second_off() {
	grep -q " $T/roms " /proc/mounts && umount $T/roms
	losetup -d "$SLOOP"
	ROMS_DEV=
}
mounted_ro() { grep " $1 " /proc/mounts | grep -q " ro,"; }
writable() { ! mounted_ro "$1" && : > "$1/save.srm"; }

echo "== a second card, FAT: at /roms, with UTF-8 names"
second $T/second.img vfat
attach $T/card.img
check "start succeeds" storage start
check "games is mounted exFAT" mounted $T/sdcard exfat
check "the second card is mounted vfat" mounted $T/roms vfat
check "with UTF-8 names" sh -c "grep ' $T/roms vfat ' /proc/mounts | grep -q utf8"
check "and writable" writable $T/roms
name=$(printf 'Pok\303\251mon \343\203\235\343\202\261\343\203\242\343\203\263.gb')
check "a name with accents and kana can be written" touch "$T/roms/$name"
check "stop succeeds" storage stop
check "the second card is unmounted at stop" sh -c "! grep -q ' $T/roms ' /proc/mounts"
detach
attach $T/card.img
check "the next boot mounts it again" storage start
check "the name reads back as written" [ -e "$T/roms/$name" ]
# By readdir, as a launcher lists it (BusyBox ls prints such bytes as "?")
listed() { for f in "$1"/*; do [ "${f##*/}" = "$2" ] && return 0; done; return 1; }
check "it's listed as written" listed $T/roms "$name"
check "nothing logged" [ ! -s $T/kmsg ]
storage stop
detach

if [ -x /usr/sbin/leaf-storage-repair ]; then
	echo "== the second card held for a repair: read-only"
	attach $T/card.img
	mount -t ext4 "$(part data)" $T/data
	id=$(/usr/sbin/leaf-storage-repair uuid "$ROMS_DEV" | cut -d' ' -f1)
	mkdir -p $T/data/leaf/storage-repair/holds
	printf 'state=failed\nrequest_id=test\n' > "$T/data/leaf/storage-repair/holds/$id"
	umount $T/data
	check "start succeeds" storage start
	check "the second card ($id) is mounted read-only" mounted_ro $T/roms
	check "it said so" logged "second card is held"
	check "games is mounted writable" writable $T/sdcard
	rm -f "$T/data/leaf/storage-repair/holds/$id"
	storage stop
	detach
fi

echo "== USB storage mode: the second card left for the computer"
attach $T/card.img
: > $T/usb-storage-on
check "start succeeds" usb_storage start
check "the second card isn't mounted" sh -c "! grep -q ' $T/roms ' /proc/mounts"
storage stop
detach
rm -f $T/usb-storage-on
second_off

echo "== a second card, exFAT"
second $T/second.img exfat
attach $T/card.img
check "start succeeds" storage start
check "the second card is mounted exFAT" mounted $T/roms exfat
check "and writable" writable $T/roms
storage stop
check "the second card is unmounted at stop" sh -c "! grep -q ' $T/roms ' /proc/mounts"
detach

echo "== a second card that won't mount: the games partition still does"
dd if=/dev/zero of="$ROMS_DEV" bs=1M count=4 2> /dev/null
attach $T/card.img
check "start succeeds" storage start
check "games is mounted exFAT" mounted $T/sdcard exfat
check "the second card isn't mounted" sh -c "! grep -q ' $T/roms ' /proc/mounts"
check "it said so" logged "second card .* didn't mount"
storage stop
detach
second_off
rm -f $T/second.img

# The slot, as the kernel shows it: a folder with the card's block device in
# it, and the same partitions. The device nodes are the loop device's under the
# card's names, taken away again after each test.
slot() { # slot DISK: the second slot holds the loop device DISK
	ROMS_SLOT=$T/slot
	b=$ROMS_SLOT/mmc2/mmc2:0001/block/mmcblk97
	rm -rf $ROMS_SLOT
	mkdir -p $b
	for d in /sys/block/"$1" /sys/block/"$1"/"$1"p*; do
		[ -e "$d/dev" ] || continue
		n=mmcblk97${d##*/"$1"}
		[ "$n" = mmcblk97 ] || mkdir -p $b/$n
		mknod /dev/$n b $(tr ':' ' ' < "$d/dev")
	done
}
slot_off() {
	rm -rf $T/slot /dev/mmcblk97*
	ROMS_SLOT=
}
at_roms() { grep -q "^/dev/$1 $T/roms " /proc/mounts; }
# A card without partitions
whole() { # whole FILE vfat|exfat|none
	rm -f "$1"
	truncate -s 256M "$1"
	SLOOP=$(losetup -f)
	losetup -P "$SLOOP" "$1"
	case "$2" in
	vfat) { mkdosfs "$SLOOP" || mkfs.vfat "$SLOOP"; } > /dev/null 2>&1 ;;
	exfat) mkfs.exfat "$SLOOP" > /dev/null 2>&1 ;;
	esac
}

for fs in vfat exfat; do
	echo "== a second card found by its slot, $fs, with a partition"
	second $T/second.img $fs
	slot "${SLOOP#/dev/}"
	attach $T/card.img
	check "start succeeds" storage start
	check "its first partition is mounted" at_roms mmcblk97p1
	check "nothing logged" [ ! -s $T/kmsg ]
	storage stop
	detach
	slot_off
	second_off

	echo "== a second card without partitions, $fs: the whole card"
	whole $T/second.img $fs
	slot "${SLOOP#/dev/}"
	attach $T/card.img
	check "start succeeds" storage start
	check "the whole card is mounted" at_roms mmcblk97
	check "as $fs" mounted $T/roms $fs
	check "and writable" writable $T/roms
	check "nothing logged" [ ! -s $T/kmsg ]
	check "stop succeeds" storage stop
	check "it's unmounted at stop" sh -c "! grep -q ' $T/roms ' /proc/mounts"
	detach
	slot_off
	second_off
done

echo "== a second card whose partitions aren't there yet: waited for"
second $T/second.img exfat
slot "${SLOOP#/dev/}"
mv $T/slot/mmc2/mmc2:0001/block/mmcblk97/mmcblk97p1 $T/later
attach $T/card.img
check "start succeeds" storage start
check "the whole card isn't mounted in the meantime" sh -c "! grep -q ' $T/roms ' /proc/mounts"
usleep 500000
mv $T/later $T/slot/mmc2/mmc2:0001/block/mmcblk97/mmcblk97p1
sleep 1
check "its first partition is mounted once it's there" at_roms mmcblk97p1
storage stop
detach

echo "== a second card with a second partition only: left alone"
mv $T/slot/mmc2/mmc2:0001/block/mmcblk97/mmcblk97p1 $T/slot/mmc2/mmc2:0001/block/mmcblk97/mmcblk97p2
mkfs.exfat "$SLOOP" > /dev/null 2>&1
attach $T/card.img
check "start succeeds" storage start
sleep 6
check "the second card isn't mounted" sh -c "! grep -q ' $T/roms ' /proc/mounts"
storage stop
detach
slot_off
second_off

echo "== a blank second card: left alone"
whole $T/second.img none
slot "${SLOOP#/dev/}"
attach $T/card.img
check "start succeeds" storage start
sleep 6
check "the second card isn't mounted" sh -c "! grep -q ' $T/roms ' /proc/mounts"
storage stop
detach
slot_off
second_off
rm -f $T/second.img

echo "== a card too small for root B and games: left as it is"
card $T/small.img $(( $(ls -l $IMAGE | awk '{print $5}') + 512 * 1048576 ))
attach $T/small.img
check "start fails" sh -c "! XYLEM_STORAGE_DISK=$DISK XYLEM_STORAGE_DATA=$T/data XYLEM_STORAGE_MOUNT=$T/sdcard XYLEM_STORAGE_KMSG=$T/kmsg XYLEM_STORAGE_ROMS_DEV=none sh $STORAGE start"
check "it said so" logged "no room"
check "no games partition" [ -z "$(field games start)" ]
check "no root B" [ -z "$(pnum rootfs_b)" ]
check "no creating mark left" [ ! -e $T/data/xylem/games-creating ]
storage stop
detach
rm -f $T/small.img

echo "== a card from before this layout (no data partition): left as it is"
card $T/old.img $((8 * GIB))
sfdisk --quiet --delete $T/old.img "$(pnum data $T/old.img)"
attach $T/old.img
check "start fails" sh -c "! XYLEM_STORAGE_DISK=$DISK XYLEM_STORAGE_DATA=$T/data XYLEM_STORAGE_MOUNT=$T/sdcard XYLEM_STORAGE_KMSG=$T/kmsg XYLEM_STORAGE_ROMS_DEV=none sh $STORAGE start"
check "it said so" logged "no data partition"
check "no games partition" [ -z "$(field games start)" ]
detach
rm -f $T/old.img $T/card.img

# A card flashed over keeps LEAF.

# Files on LEAF as a tester has them (Leaf, games, saves, a folder of many),
# and their SHA-256s in $T/files.sha
fill() {
	mkdir -p "$1/.system/leaf" "$1/Roms/GB" "$1/Saves/GB" "$1/Many files"
	dd if=/dev/urandom of="$1/.system/leaf/leaf.bin" bs=1M count=40 2> /dev/null
	dd if=/dev/urandom of="$1/Roms/GB/A game (USA).gb" bs=1M count=3 2> /dev/null
	dd if=/dev/urandom of="$1/Saves/GB/A game (USA).srm" bs=8K count=1 2> /dev/null
	i=0
	while [ $i -lt 300 ]; do echo "$i" > "$1/Many files/$i.txt"; i=$((i + 1)); done
	(cd "$1" && find . -type f ! -name xylem.log | sort | while read -r f; do sha256sum "$f"; done) > $T/files.sha
}
same_files() { (cd $T/sdcard && sha256sum -c $T/files.sha); }

# The partition table's two copies, the first 34 sectors and the last 33
gpt_sum() { { dd if=$LOOP bs=512 count=34; dd if=$LOOP bs=512 skip=$(( $(sectors) - 33 )); } 2> /dev/null | sha256sum; }

# again FILE [LINE]: the next boot writes nothing and finds the files as they
# were. LINE: what it logs all the same (a FAT LEAF's line, every boot).
again() {
	g=$(gpt_sum)
	cp $T/sdcard/xylem.log $T/log.prev 2> /dev/null || : > $T/log.prev
	storage stop
	detach
	attach "$1"
	check "the next boot: start succeeds" storage start
	if [ -n "${2:-}" ]; then
		check "  nothing logged but \"$2\"" [ -z "$(grep -v "$2" $T/kmsg)" ]
	else
		check "  nothing logged" [ ! -s $T/kmsg ]
		check "  xylem.log unchanged" cmp -s $T/log.prev $T/sdcard/xylem.log
	fi
	check "  the partition table unchanged" [ "$(gpt_sum)" = "$g" ]
	check "  the files are the same" same_files
}

# made FILE BYTES [fat|unformatted]: a card this script made, with files
# on LEAF, shut down. fat: LEAF reformatted FAT32 on a computer, then filled;
# unformatted: LEAF's first format never finished (its first 4 MiB zeroed).
# Sets OLD_START, OLD_SIZE and OLD_UUID, LEAF's entry.
made() {
	card "$1" "$2"
	attach "$1"
	check "the first boot makes LEAF" storage start
	nodes
	OLD_START=$(field games start) OLD_SIZE=$(field games size) OLD_UUID=$(field games uuid)
	case "${3:-}" in
	fat)
		umount $T/sdcard
		{ mkfs.vfat -F 32 -n LEAF "$(part games)" || mkdosfs -n LEAF "$(part games)"; } > /dev/null 2>&1
		mount -t vfat -o utf8 "$(part games)" $T/sdcard
		;;
	esac
	if [ "${3:-}" = unformatted ]; then
		storage stop
		dd if=/dev/zero of="$(part games)" bs=1M count=4 2> /dev/null
	else
		fill $T/sdcard
		storage stop
	fi
	detach
}

# flash FILE [rpi]: the image written over a card, as dd and balenaEtcher
# write it. rpi: as Raspberry Pi Imager does, the card's first and last MiB
# zeroed first, which takes the old table at the card's end with it
flash() {
	if [ "${2:-}" = rpi ]; then
		n=$(( $(ls -l "$1" | awk '{print $5}') / 512 ))
		dd if=/dev/zero of="$1" bs=512 count=2048 conv=notrunc 2> /dev/null
		dd if=/dev/zero of="$1" bs=512 seek=$((n - 2048)) count=2048 conv=notrunc 2> /dev/null
	fi
	dd if="$IMAGE" of="$1" bs=4M conv=notrunc 2> /dev/null
}

# After a boot that added LEAF back (KIND exFAT or FAT): where it was, as
# long, not formatted, root B before it, the files as they were. ROOTB:
# before (LEAF further on, where another layout put it), or none (LEAF where
# root B would go: no root B, and the log says why)
kept() { # kept KIND [before|none]
	check "it said so" logged "earlier games partition ($1) is still at sector $OLD_START"
	check "not formatted" fails logged formatted
	check "games is where it was ($OLD_START)" [ "$(field games start)" = "$OLD_START" ]
	check "and as long ($OLD_SIZE)" [ "$(field games size)" = "$OLD_SIZE" ]
	case "${2:-}" in
	none)
		check "no root B" [ -z "$(pnum rootfs_b)" ]
		check "it said why" logged "no room for root B"
		;;
	*) rootb_ok ${2:-} ;;
	esac
	check "the backup GPT is at the end of the card" sh -c "sfdisk --dump $LOOP | grep -q 'last-lba: $(( $(sectors) - 34 ))'"
	check "the files are the same, by SHA-256" same_files
	check "xylem.log says what happened" grep -q "adding it back" $T/sdcard/xylem.log
	check "no mark left on data" [ ! -e $T/data/xylem/games-keeping ]
}

layout() { # the cases on $IMAGE's layout, named $1
	echo "== $1: a fresh card: LEAF made and formatted, root B added"
	card $T/f.img $((8 * GIB))
	attach $T/f.img
	# The whole search for a LEAF another layout made, and the format
	t0=$(cut -d' ' -f1 /proc/uptime)
	check "start succeeds" storage start
	t1=$(cut -d' ' -f1 /proc/uptime)
	echo "  (start took $(echo "$t0 $t1" | awk '{printf "%.0f", ($2 - $1) * 1000}') ms in the container)"
	nodes
	check "it formatted LEAF" logged "formatted exFAT"
	rootb_ok
	check "games is mounted exFAT" mounted $T/sdcard exfat
	fill $T/sdcard
	again $T/f.img
	storage stop
	detach
	rm -f $T/f.img

	echo "== $1: a card with files on LEAF, flashed over (dd) and booted"
	made $T/r.img $((8 * GIB))
	flash $T/r.img
	attach $T/r.img
	check "the image's table has no games entry" [ -z "$(pnum games)" ]
	t0=$(cut -d' ' -f1 /proc/uptime)
	check "start succeeds" storage start
	t1=$(cut -d' ' -f1 /proc/uptime)
	echo "  (start took $(echo "$t0 $t1" | awk '{printf "%.0f", ($2 - $1) * 1000}') ms in the container)"
	nodes
	kept exFAT
	check "with its PARTUUID, from the earlier table" [ "$(field games uuid)" = "$OLD_UUID" ]
	check "games is mounted exFAT" mounted $T/sdcard exfat
	again $T/r.img
	storage stop
	check "label LEAF" label_is LEAF
	detach
	rm -f $T/r.img

	# 512 KiB short of 8 GiB, so the zeroed MiB takes LEAF's last 512 KiB too
	echo "== $1: the same, flashed as Raspberry Pi Imager does (the card's last MiB zeroed)"
	made $T/p.img $((8 * GIB - 524288))
	flash $T/p.img rpi
	attach $T/p.img
	check "start succeeds" storage start
	nodes
	kept exFAT
	check "a new PARTUUID: the earlier table is gone" [ "$(field games uuid)" != "$OLD_UUID" ]
	check "games is mounted exFAT" mounted $T/sdcard exfat
	again $T/p.img
	storage stop
	detach
	rm -f $T/p.img

	echo "== $1: a card with LEAF reformatted FAT32, flashed over (dd)"
	made $T/v.img $((8 * GIB)) fat
	flash $T/v.img
	attach $T/v.img
	check "start succeeds" storage start
	nodes
	kept FAT
	check "with its PARTUUID" [ "$(field games uuid)" = "$OLD_UUID" ]
	check "games is mounted vfat" mounted $T/sdcard vfat
	again $T/v.img "isn't exFAT"
	storage stop
	detach
	rm -f $T/v.img

	echo "== $1: power lost between adding root B and adding LEAF back"
	made $T/c.img $((8 * GIB))
	flash $T/c.img
	attach $T/c.img
	check "the boot is cut" fails power_cut start
	storage stop
	detach
	attach $T/c.img
	! rootb_wanted || check "root B is there" [ -n "$(pnum rootfs_b)" ]
	check "LEAF's entry isn't" [ -z "$(pnum games)" ]
	check "the next boot: start succeeds" storage start
	nodes
	kept exFAT
	check "with its PARTUUID, kept on data across the cut" [ "$(field games uuid)" = "$OLD_UUID" ]
	again $T/c.img
	storage stop
	detach
	rm -f $T/c.img

	echo "== $1: a card whose first format never finished, flashed over: made again"
	made $T/h.img $((8 * GIB)) unformatted
	flash $T/h.img
	attach $T/h.img
	check "start succeeds" storage start
	nodes
	check "it said so" logged "has no file system"
	check "it formatted LEAF" logged "formatted exFAT"
	check "games is where it was" [ "$(field games start)" = "$OLD_START" ]
	check "games is mounted exFAT" mounted $T/sdcard exfat
	storage stop
	detach
	rm -f $T/h.img

	# Until 2026-12-09 an earlier table naming LEAF elsewhere left the card as
	# it was (and the unit on the boot screen); now each place is looked at
	echo "== $1: the earlier table names LEAF 4 MiB further, where no volume is: the one at this layout's start is kept"
	made $T/e.img $((8 * GIB))
	sfdisk --quiet --delete $T/e.img "$(pnum games $T/e.img)" > /dev/null 2>&1
	echo "start=$((OLD_START + 8192)), type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name=games" |
		sfdisk --quiet --append $T/e.img > /dev/null 2>&1
	flash $T/e.img
	attach $T/e.img
	check "start succeeds" storage start
	nodes
	check "it said the earlier entry holds nothing" logged "at sector $((OLD_START + 8192)) has no file system"
	kept exFAT
	check "games is mounted exFAT" mounted $T/sdcard exfat
	again $T/e.img
	storage stop
	detach
	rm -f $T/e.img

	for what in other rootfs_b; do
		echo "== $1: something after data, a partition \"$what\" that isn't root B: left as it is"
		card $T/u.img $((8 * GIB))
		de=$(( $(field data start $T/u.img) + $(field data size $T/u.img) ))
		sfdisk --quiet --relocate gpt-bak-std $T/u.img > /dev/null 2>&1
		echo "start=$((de + 8192)), size=8192, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name=$what" |
			sfdisk --quiet --append $T/u.img > /dev/null 2>&1
		attach $T/u.img
		check "it's there" [ -n "$(pnum $what)" ]
		d=$(sfdisk --dump $LOOP 2> /dev/null)
		check "start fails" fails storage start
		check "it said so" logged "something is already after"
		check "the table unchanged" [ "$(sfdisk --dump $LOOP 2> /dev/null)" = "$d" ]
		check "nothing mounted at the games partition's place" fails mounted $T/sdcard exfat
		storage stop
		detach
		rm -f $T/u.img
	done

	echo "== $1: a card that boots this script again, not flashed over"
	made $T/l.img $((8 * GIB))
	attach $T/l.img
	check "start succeeds" storage start
	check "nothing logged" [ ! -s $T/kmsg ]
	check "not formatted" fails logged formatted
	rootb_ok
	check "games is where it was" [ "$(field games start)" = "$OLD_START" ]
	check "the files are the same" same_files
	again $T/l.img
	storage stop
	detach
	rm -f $T/l.img

	echo "== $1: a card made before root B that boots this script without a reflash"
	made $T/l.img $((8 * GIB))
	[ -z "$(pnum rootfs_b $T/l.img)" ] || sfdisk --quiet --delete $T/l.img "$(pnum rootfs_b $T/l.img)" > /dev/null 2>&1
	attach $T/l.img
	check "start succeeds" storage start
	if rootb_wanted; then
		check "root B added" logged "root B added"
	else
		check "nothing logged" [ ! -s $T/kmsg ]
	fi
	check "not formatted" fails logged formatted
	rootb_ok
	check "games is where it was" [ "$(field games start)" = "$OLD_START" ]
	check "the files are the same" same_files
	again $T/l.img
	storage stop
	detach
	rm -f $T/l.img
}

layout "the image's layout ($CARD_IMAGE)"

# Across layouts: a card another layout made, flashed with this image. Where
# each puts LEAF: 1 GiB after data, 4 MiB aligned
FURTHER=/cards/further.img SOONER=/cards/sooner.img DSLAB=/cards/dslab.img
lstart() { # lstart IMAGE
	de=$(( $(field data start "$1") + $(field data size "$1") ))
	echo $(( (de + 2097152 + 8191) / 8192 * 8192 ))
}
# from IMAGE FILE BYTES [fat|unformatted]: a card on IMAGE's layout
# onto FILE [rpi]: this image written over it
from() { was=$IMAGE IMAGE=$1; shift; made "$@"; IMAGE=$was; }
onto() { flash "$@"; }
echo "== across layouts: LEAF at sector $(lstart $IMAGE) on this image's card, $(lstart $FURTHER) on the one further on, $(lstart $SOONER) on the one sooner, $(lstart $DSLAB) on Green Genes' DS Plus lab card"

# kept_across KIND ROOTB FILE [uuid]: LEAF added back where the other layout
# put it, then the next boot (ROOTB: before or none, as kept() takes it)
kept_across() {
	nodes
	kept "$1" "$2"
	check "it said it's another layout's" logged "where another layout put it"
	[ "${4:-}" != uuid ] || check "with its PARTUUID" [ "$(field games uuid)" = "$OLD_UUID" ]
	case "$1" in
	exFAT) check "games is mounted exFAT" mounted $T/sdcard exfat; again "$3" ;;
	FAT) check "games is mounted vfat" mounted $T/sdcard vfat; again "$3" "isn't exFAT" ;;
	esac
	storage stop
	detach
	rm -f "$3"
}

for how in dd rpi; do
	case $how in dd) size=$((8 * GIB)) uuid=uuid ;; rpi) size=$((8 * GIB - 524288)) uuid= ;; esac
	echo "== across: a card whose LEAF is 4 MiB further on, flashed with this image ($how): kept, root B before it"
	from $FURTHER $T/x.img $size
	onto $T/x.img ${how#dd}
	attach $T/x.img
	check "start succeeds" storage start
	kept_across exFAT before $T/x.img $uuid

	echo "== across: a card whose LEAF is 4 MiB sooner, flashed with this image ($how): kept, without root B"
	from $SOONER $T/x.img $size
	onto $T/x.img ${how#dd}
	attach $T/x.img
	check "start succeeds" storage start
	kept_across exFAT none $T/x.img $uuid
done

echo "== a fresh card's first boot in USB storage mode: games named for the computer"
card $T/fresh.img $((8 * GIB))
attach $T/fresh.img
: > $T/usb-storage-on
check "start succeeds" usb_storage start
check "games isn't mounted" sh -c "! grep -q ' $T/sdcard ' /proc/mounts"
check "games names the partition this boot added" [ "$(storage games)" = "${DISK}p$(pnum games)" ]
storage stop
detach
rm -f $T/usb-storage-on $T/fresh.img

echo "== across: Green Genes' DS Plus lab card, flashed with this image (dd): kept, 2 GiB further on"
from $DSLAB $T/x.img $((8 * GIB))
onto $T/x.img
attach $T/x.img
check "start succeeds" storage start
kept_across exFAT before $T/x.img uuid

echo "== across: a card whose LEAF is 4 MiB further on, reformatted FAT32 (no start recorded), flashed with this image (rpi): found by its length"
from $FURTHER $T/x.img $((8 * GIB - 524288)) fat
onto $T/x.img rpi
attach $T/x.img
check "start succeeds" storage start
kept_across FAT before $T/x.img

# The earlier table is gone once the cut boot moved the backup GPT: the next
# boot goes by the mark on data, which keeps the PARTUUID when there was one
for how in dd rpi; do
	case $how in dd) uuid=uuid ;; rpi) uuid= ;; esac
	echo "== across: power lost between root B and LEAF's entry, a card whose LEAF is 4 MiB further on under this image ($how)"
	from $FURTHER $T/x.img $((8 * GIB))
	onto $T/x.img ${how#dd}
	attach $T/x.img
	check "the boot is cut" fails power_cut start
	storage stop
	detach
	attach $T/x.img
	! rootb_wanted || check "root B is there" [ -n "$(pnum rootfs_b)" ]
	check "LEAF's entry isn't" [ -z "$(pnum games)" ]
	check "the mark on data says where" sh -c "mount -t ext4 -o ro $(part data) $T/data && grep -q '^$OLD_START ' $T/data/xylem/games-keeping; r=\$?; umount $T/data; exit \$r"
	check "the next boot: start succeeds" storage start
	kept_across exFAT before $T/x.img $uuid
done

echo "== across: a card whose LEAF is 4 MiB further on and whose first format never finished, flashed with this image (dd): a new LEAF"
from $FURTHER $T/x.img $((8 * GIB)) unformatted
onto $T/x.img
attach $T/x.img
check "start succeeds" storage start
nodes
check "it said so" logged "at sector $OLD_START has no file system"
check "it formatted LEAF" logged "formatted exFAT"
check "games is where this layout puts it ($(lstart $IMAGE))" [ "$(field games start)" = "$(lstart $IMAGE)" ]
rootb_ok
fill $T/sdcard
again $T/x.img
storage stop
detach
rm -f $T/x.img

rm -f $T/image.img
echo "== $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
