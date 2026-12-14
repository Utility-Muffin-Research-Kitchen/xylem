#!/bin/sh
# Tests the updater: /usr/sbin/xylem-update, the root slots in the board's
# boot script and the update file (XYLEM-OS-1 "The update file"), on copies
# of the built release card in a privileged container that runs the release's
# own root file system (its busybox, sfdisk, exfatprogs and glibc's loader)
# against Docker's kernel, as scripts/test-storage.sh does.
#
#   make BOARD=rgdsplus VERSION=0.2 && scripts/test-update.sh
#
# It tests the source tree's xylem-update and boot scripts: they are put on
# each card (root A, the boot partition) and into the test's update files,
# so a change to them needs no rebuild. It says whether the card's own copies
# match the source tree's.
#
# What is real here: the card image as built, root B and LEAF as the storage
# script makes them on the first boot, the update files as
# scripts/update-pack.sh makes them, the updater run in the root it is in
# (root A, or the root it wrote to root B) with the release's busybox and
# loader, the root written to root B and read back, the boot partition and
# the data partition, a kill at each step of the apply.
#
# What is simulated, and so needs a unit:
#
# - U-Boot. Neither U-Boot runs here. The boot script's text (as on the card,
#   from its boot partition) runs in a shell with stand-ins for the commands
#   it uses (setenv, test -e, load, fatwrite, source, mw.l, cmp.l, cp.l,
#   setexpr.l, booti), and the boot command's order (main script, fallback
#   script, then the mainline chain's second try). That checks the logic of
#   the slot choice; it doesn't check that U-Boot's hush runs the script as
#   a shell does.
# - The reserved RAM page is a 16-byte file. A warm reset keeps it, a power
#   off clears it.
# - A power cut is a kill of the updater and everything it started. What it
#   had written stays written: a real cut can also lose what was still in the
#   card's cache, which only a unit shows.
# - The kernel doesn't boot: "Linux" is the updater run in the slot's root,
#   with the command line the boot script made. A panic is a warm reset
#   after the boot script set the boot flag; a hang switched off is a power
#   off then.
# - No frontend, boot screen or xylem-screen runs.
set -eu

BOARD=${BOARD:-rgdsplus}
VOLUME=${VOLUME:-xylem-work}
BUILDER=${BUILDER:-xylem-builder}
OUTPUT=${OUTPUT:-/work/output-$BOARD}
CHAINS=${CHAINS:-mainline}
# The Docker volume the test's update files are made in and the imported root
# image, both removed at the end (unless KEEP_FILES=1 keeps the volume)
FILES=${FILES:-xylem-test-update-files}
TEST_IMAGE=${TEST_IMAGE:-xylem-update-test-$BOARD-$$}
UPDATE=buildroot/common/rootfs-overlay/usr/sbin/xylem-update
STORAGE=buildroot/common/rootfs-overlay/etc/init.d/storage

card_of() { case $1 in mainline) echo out/xylem-$BOARD.img ;; rkuboot) echo out/xylem-$BOARD-rkuboot.img ;; esac; }

# The test's update files, in the builder with the build's own tools: roots
# with other versions (and this tree's xylem-update), the boot scripts from
# this tree, packed by scripts/update-pack.sh
if [ "${1:-}" = --files ]; then
	I=$OUTPUT/images
	W=/tmp/files
	rm -rf $W
	mkdir -p $W/m /files/scripts
	[ "$(cat "$I/xylem-variant" 2> /dev/null)" = release ] || {
		echo "test-update: $OUTPUT is not a release build (DEV=1 or incomplete); build a release first" >&2
		exit 1
	}
	. "$OUTPUT/target/etc/xylem/board"
	have=$(sed -n 's/^build //p' $OUTPUT/target/etc/xylem/version)
	card_ver=$(sed -n 's/^version //p' $OUTPUT/target/etc/xylem/version)
	[ -n "$card_ver" ] && [ "$card_ver" != dev ] || {
		echo "test-update: $OUTPUT/target/etc/xylem/version has no release version ($card_ver)" >&2
		exit 1
	}
	v1=${card_ver}.1
	v2=${card_ver}.2
	v_older=0.0.1
	[ "$BOARD" = rgdsplus ] && wrong_board=mlp1 || wrong_board=rgdsplus
	# Shrink one working root copy to its used blocks plus small edit headroom
	# so packing, applying and reading back the synthetic test files doesn't
	# hash 800 MiB of trailing zeroes dozens of times (slot_size remains 1 GiB)
	cp "$I/rootfs.ext2" "$W/base.ext4"
	mount -o loop "$W/base.ext4" "$W/m"
	cp "/src/$UPDATE" "$W/m/usr/sbin/xylem-update"
	umount "$W/m"
	e2fsck -fy "$W/base.ext4" > /dev/null 2>&1 || [ $? -le 2 ]
	resize2fs -M "$W/base.ext4" > /dev/null 2>&1
	base_mib=$(( ($(wc -c < "$W/base.ext4") + 1048575) / 1048576 + 16 ))
	truncate -s "${base_mib}M" "$W/base.ext4"
	resize2fs "$W/base.ext4" > /dev/null 2>&1
	root() { # root NAME VERSION BUILD [sick|nomod]
		cp "$W/base.ext4" "$W/$1.ext4"
		mount -o loop "$W/$1.ext4" "$W/m"
		printf 'version %s\nbuild %s\nname test %s\n' "$2" "$3" "$1" > "$W/m/etc/xylem/version"
		# A root whose OS isn't healthy: Weston's own library gone
		[ "${4:-}" != sick ] || rm -f "$W/m/usr/lib/libweston-"*.so*
		# A root whose modules are for another kernel than the one beside it
		[ "${4:-}" != nomod ] || for d in "$W/m/lib/modules"/*; do mv "$d" "$d-other"; done
		umount "$W/m"
	}
	root v1 "$v1" tv1
	root v2 "$v2" tv2
	root sick "$v1" tsick sick
	root nomod "$v1" tnomod nomod
	# Below the card build's own number, for a lab card (dev), which takes it
	root v009 0.0.9 t009
	# A root small enough for the refusals, which never get to its members
	head -c 1048576 /dev/zero > $W/tiny.ext4
	# The boot scripts from this tree; and v2's with a line added, to see
	# that a confirmed update's script replaces the card's
	for c in $CHAINS; do
		case $c in
		mainline) cmd=buildroot/board/$BOARD/boot.cmd ;;
		rkuboot) cmd=buildroot/board/$BOARD/rkuboot/boot.cmd ;;
		*) echo "test-update: unknown chain $c" >&2; exit 1 ;;
		esac
		$OUTPUT/host/bin/mkimage -A arm64 -O linux -T script -C none -n test -d /src/$cmd /files/scripts/$c.scr > /dev/null
		{ cat /src/$cmd; echo "# version $v2 brought this script"; } > $W/$c-v2.cmd
		$OUTPUT/host/bin/mkimage -A arm64 -O linux -T script -C none -n test -d $W/$c-v2.cmd /files/scripts/$c-v2.scr > /dev/null
	done
	pack() { # pack NAME CHAIN ROOT VERSION BUILD [BOARD] [SCRIPT] [AS_CHAIN]
		case ${8:-$2} in mainline) k=Image.lz4 ;; rkuboot) k=Image.gz ;; esac
		[ -f "$I/$k" ] || k=Image.lz4
		GZIP_LEVEL=1 XUP_VERSION_LINE=${XUP_VERSION_LINE:-} sh /src/scripts/update-pack.sh /files/$1-$2.xup $W/$3.ext4 $I/$k \
			$I/$XYLEM_DTB /files/scripts/${7:-$2}.scr ${6:-$BOARD} ${8:-$2} $4 $5 > /dev/null
		tar -xOf /files/$1-$2.xup manifest > /files/$1-$2.manifest
	}
	for c in $CHAINS; do
		case $c in mainline) other=rkuboot ;; rkuboot) other=mainline ;; esac
		pack up1 $c v1 "$v1" tv1
		pack up2 $c v2 "$v2" tv2 "$BOARD" "$c-v2"
		pack sick $c sick "$v1" tsick
		pack nomod $c nomod "$v1" tnomod
		pack v009 $c v009 0.0.9 t009
		# An update whose version is dev: never a version an update has
		XUP_VERSION_LINE=dev pack devver $c tiny "$v1" tdev
		pack board $c tiny "$v1" tv1 "$wrong_board"
		pack wrongchain $c tiny "$v1" tv1 "$BOARD" "$c" "$other"
		pack older $c tiny "$v_older" tolder
		pack same $c tiny "$card_ver" "$have"
	done
	echo "$have" > /files/card-build
	echo "$card_ver" > /files/card-version
	echo "$v1" > /files/v1
	echo "$v2" > /files/v2
	echo "$wrong_board" > /files/wrong-board
	echo "$XYLEM_DTB" > /files/dtb
	rm -rf $W
	exit 0
fi

if [ "${1:-}" != --inside ]; then
	cd "$(dirname "$0")/.."
	for c in $CHAINS; do
		[ -f "$(card_of $c)" ] || { echo "no $(card_of $c): build it first (make BOARD=$BOARD VERSION=0.2)" >&2; exit 1; }
	done
	cleanup() {
		docker rmi -f "$TEST_IMAGE" > /dev/null 2>&1 || :
		[ -n "${KEEP_FILES:-}" ] || docker volume rm -f "$FILES" > /dev/null 2>&1 || :
	}
	trap cleanup EXIT INT TERM
	# The built root file system as a Docker image
	docker run --rm --privileged --user root -v "$VOLUME":/work:ro "$BUILDER" sh -c "
		set -e; mkdir -p /mnt/r; mount -o loop,ro $OUTPUT/images/rootfs.ext2 /mnt/r
		tar -C /mnt/r -c .; umount /mnt/r" | docker import - "$TEST_IMAGE" > /dev/null
	# KEEP_FILES=1: the files the last run made, if it kept them (KEEP_FILES=1
	# then too), when only the cases changed
	if [ -z "${KEEP_FILES:-}" ] || ! docker volume inspect "$FILES" > /dev/null 2>&1; then
		docker volume rm "$FILES" > /dev/null 2>&1 || :
		docker run --rm --privileged --user root --tmpfs /tmp:rw,exec,size=4g -v "$VOLUME":/work:ro -v "$PWD":/src:ro -v "$FILES":/files \
			-e BOARD="$BOARD" -e OUTPUT="$OUTPUT" -e CHAINS="$CHAINS" \
			"$BUILDER" sh "/src/scripts/${0##*/}" --files
	fi
	status=0
	docker run --rm --privileged --tmpfs /tmp:rw,exec,size=7g -v "$PWD":/src:ro -v "$FILES":/files:ro \
		-e BOARD="$BOARD" -e CHAINS="$CHAINS" \
		"$TEST_IMAGE" /bin/sh "/src/scripts/${0##*/}" --inside || status=$?
	exit $status
fi

# Inside: the release's root, privileged. Unset variables are empty, as in
# U-Boot's shell, whose scripts run here
set +eu
T=/tmp/update-test
PASS=0 FAIL=0
mkdir -p $T/r $T/m $T/fat $T/look/data $T/look/leaf $T/look/fat
UPDATE=/src/$UPDATE
STORAGE=/src/$STORAGE
CARD_BUILD=$(cat /files/card-build)
CARD_VER=$(cat /files/card-version)
V1=$(cat /files/v1)
V2=$(cat /files/v2)
WRONG_BOARD=$(cat /files/wrong-board)
XYLEM_DTB=$(cat /files/dtb)

ok() { PASS=$((PASS + 1)); echo "  ok   $*"; }
bad() {
	FAIL=$((FAIL + 1))
	echo "  FAIL $*"
	sed 's/^/         | /' $T/kmsg 2> /dev/null
	sed 's/^/         sim | /' $T/sim.out 2> /dev/null
}
check() { # check DESCRIPTION COMMAND...
	what=$1
	shift
	if "$@" > /dev/null 2>&1; then ok "$what"; else bad "$what"; fi
}
note() { echo "  note $*"; }

# The card, attached as a loop device with its partitions' nodes made by hand
# (no udev here)
attach() {
	n=0
	while [ $n -lt 20 ]; do
		LOOP=$(losetup -f)
		[ -n "$LOOP" ] && losetup -P "$LOOP" "$1" 2> /dev/null && break
		n=$((n + 1))
		sleep 0.1
	done
	DISK=${LOOP#/dev/}
	rm -f /dev/"$DISK"p*
	for p in /sys/block/"$DISK"/"$DISK"p*; do
		[ -e "$p/dev" ] || continue
		mknod "/dev/${p##*/}" b $(tr ':' ' ' < "$p/dev")
	done
}
detach() {
	losetup -d "$LOOP"
	rm -f /dev/"$DISK"p* $T/games-added
}
pnum() { sfdisk --dump "$LOOP" 2> /dev/null | sed -n "s/^[^ ]*[^0-9]\([0-9]*\) :.*name=\"$1\".*/\1/p"; }
part() { echo "/dev/${DISK}p$(pnum "$1")"; }
fatpart() { part xylem-boot; }
sha() { sha256sum | cut -c1-64; }
field() { sed -n "s/^$2 //p" "/files/$1-$CHAIN.manifest"; }
member() { sed -n "s/^member $2 [0-9]* //p" "/files/$1-$CHAIN.manifest"; }

storage() {
	XYLEM_STORAGE_DISK=$DISK XYLEM_STORAGE_DATA=$T/r/data XYLEM_STORAGE_MOUNT=$T/r/mnt/sdcard \
		XYLEM_STORAGE_KMSG=$T/storage-kmsg XYLEM_STORAGE_USB=$T/no-usb-storage \
		XYLEM_STORAGE_ADDED=$T/games-added \
		XYLEM_STORAGE_ROMS=$T/roms XYLEM_STORAGE_ROMS_DEV=none \
		UMRK_STORAGE_REPAIR_DIR=$T/r/data/leaf/storage-repair sh "$STORAGE" "$@"
}

# The RAM page: 16 bytes. A word as eight hex digits, and set (little-endian)
ram_word() { od -An -tx4 -j"$1" -N4 $T/ram | tr -d ' \n'; }
ram_put() { # ram_put OFFSET HEX (with or without 0x)
	h=$(printf '%08x' "0x${2#0x}")
	printf "\\$(printf %o 0x$(echo $h | cut -c7-8))\\$(printf %o 0x$(echo $h | cut -c5-6))\\$(printf %o 0x$(echo $h | cut -c3-4))\\$(printf %o 0x$(echo $h | cut -c1-2))" |
		dd of=$T/ram bs=1 seek="$1" conv=notrunc 2> /dev/null
}

# --- U-Boot, simulated (see the top) ---------------------------------------
# The commands the boot scripts use, as shell functions; the script's text is
# run by this shell with its command words renamed to these. Words of memory
# outside the reserved page are shell variables.
s_key() { a=$(echo "$1" | tr 'A-F' 'a-f'); a=${a#0x}; while [ ${#a} -gt 1 ] && [ "${a#0}" != "$a" ]; do a=${a#0}; done; echo "$a"; }
s_ram() { case $1 in 30040000) echo 0 ;; 30040004) echo 4 ;; 30040008) echo 8 ;; 3004000c) echo 12 ;; *) return 1 ;; esac; }
s_rd() { k=$(s_key "$1"); if o=$(s_ram "$k"); then ram_word "$o"; else eval "echo \${M_$k:-00000000}"; fi; }
s_wr() { k=$(s_key "$1"); if o=$(s_ram "$k"); then ram_put "$o" "$2"; else eval "M_$k=$(printf %08x "$2")"; fi; }
setenv() { n=$1; shift; eval "$n=\$*"; }
u_mw_l() { s_wr "$1" "$2"; }
u_cmp_l() { [ "$(s_rd "$1")" = "$(s_rd "$2")" ]; }
u_cp_l() { s_wr "$2" "0x$(s_rd "$1")"; }
u_setexpr_l() { v=$(printf %x "0x$(s_rd "$2")"); eval "$1=\$v"; }
u_test() {
	if [ "$1" = "!" ]; then shift; ! u_test "$@"; return; fi
	if [ "$1" = -e ]; then [ -e "$T/fat$4" ]; return; fi
	[ "$@" ]
}
u_load() { [ -f "$T/fat$4" ] || return 1; eval "F_$(s_key "$3")=\$T/fat\$4"; filesize=$(printf %x $(wc -c < "$T/fat$4")); }
fatwrite() { [ -z "${FAT_RO:-}" ] || return 1; head -c $((0x$5)) /dev/zero > "$T/fat$4"; }
u_unzip() { :; }
xmark() { :; }
u_source() {
	eval "f=\$F_$(s_key "$1")"
	SN=$((SN + 1))
	tail -c +73 "$f" | sed -e 's/ \*0x/ 0x/g' \
		-e 's/^\(test\|load\|source\|unzip\|mw\.l\|cmp\.l\|cp\.l\|setexpr\.l\) /u_\1 /' \
		-e 's/\(; \|then \|&& \|if \)\(test\|load\|source\|unzip\|mw\.l\|cmp\.l\|cp\.l\|setexpr\.l\) /\1u_\2 /g' \
		-e 's/u_\([a-z]*\)\.l /u_\1_l /g' > $T/sim-$SN.sh
	. $T/sim-$SN.sh
}
booti() { echo "booti $kernel $dtb $bootargs"; exit 0; }

# The boot loader's run, warm (a reset: the RAM page kept) or cold (a power
# on: cleared). Sets SLOT (a, b or none), TRIAL (the slot a trial runs, or
# 0), ARGS (the command line) and KFILE and DFILE (what it loaded).
uboot() {
	[ "$1" = warm ] || head -c 16 /dev/zero > $T/ram
	mount -t vfat "$(fatpart)" $T/fat
	(
		SN=0 scriptaddr=0x00c00000 kernel_addr_r=0x02080000 fdt_addr_r=0x01f00000
		case $CHAIN in
		mainline)
			devtype=mmc devnum=1 distro_bootpart=1
			for pass in 1 2; do
				[ $pass = 1 ] || cycled=1
				script=main
				if u_load mmc 1:1 $scriptaddr /boot.scr; then u_source $scriptaddr; fi
				script=good
				if u_load mmc 1:1 $scriptaddr /boot.good.scr; then u_source $scriptaddr; fi
			done
			;;
		rkuboot)
			if u_load mmc 1:4 $scriptaddr /rkuboot.scr; then u_source $scriptaddr; fi
			;;
		esac
		echo none
	) > $T/sim.out 2>&1
	set -f
	set -- $(grep '^booti ' $T/sim.out | head -n 1)
	set +f
	SLOT=none TRIAL=0 ARGS= KFILE= DFILE=
	if [ "${1:-}" = booti ]; then
		KFILE=$2 DFILE=$3
		shift 3
		ARGS=$*
		for w; do
			case $w in xylem.slot=*) SLOT=${w#*=} ;; esac
		done
		confirmed=a
		[ ! -e $T/fat/slot-b ] || confirmed=b
		[ "$SLOT" = "$confirmed" ] || TRIAL=$SLOT
		# What it loaded is the slot's own: kernel and tree in its folder,
		# and its root by PARTUUID
		case $SLOT:$KFILE:$DFILE:$ARGS in
		a:/Image*:/$XYLEM_DTB:*root=PARTUUID=$ROOTA_UUID* | b:/b/Image*:/b/$XYLEM_DTB:*root=PARTUUID=d1a638c0-13cc-57e7-bd9c-35d7ee3fd1e0*) ;;
		*) SLOT=mismatch ;;
		esac
		KSHA=$(sha < "$T/fat$KFILE")
	fi
	umount $T/fat
}

# --- Linux, simulated (see the top) ----------------------------------------
# The slot U-Boot chose: its root mounted read-only, the storage script's
# start (this tree's), then xylem-update boot in that root, with the command
# line U-Boot made. CUT=STEP kills it at that step. Sets RESTARTED when it
# asked for a restart. A boot that went through clears the boot flag, as
# S99bootdone does.
linux() {
	RESTARTED= CODE=0
	case $SLOT in a) r=$(part rootfs) ;; b) r=$(part rootfs_b) ;; *) CODE=255; return 1 ;; esac
	mount -t ext4 -o ro,noload "$r" $T/r || { CODE=254; return 1; }
	mount --bind /dev $T/r/dev
	mount -t proc proc $T/r/proc
	mount --bind /sys $T/r/sys
	mount -t tmpfs tmpfs $T/r/run
	mount -t tmpfs tmpfs $T/r/tmp
	: > $T/r/run/ram
	mount --bind $T/ram $T/r/run/ram
	echo "$ARGS" > $T/r/run/cmdline
	: > $T/r/run/kmsg
	storage start
	XYLEM_UPDATE_DISK=$DISK XYLEM_UPDATE_CMDLINE=/run/cmdline XYLEM_UPDATE_RAM=/run/ram \
		XYLEM_UPDATE_KMSG=/run/kmsg XYLEM_UPDATE_RESTART=': > /run/restarted' XYLEM_UPDATE_SCREEN=true \
		XYLEM_UPDATE_PAUSE=0 XYLEM_UPDATE_CUT=${CUT:-} XYLEM_UPDATE_KERNEL_RELEASE=$KREL \
		XYLEM_UPDATE_NO_DROP_CACHES=1 \
		setsid -w chroot $T/r /usr/sbin/xylem-update boot
	CODE=$?
	[ ! -e $T/r/run/restarted ] || RESTARTED=1
	cp $T/r/run/kmsg $T/kmsg
	# What a frontend would read now (xylem-update info, the OS contract),
	# from the same root, with the data partition as the boot left it
	XYLEM_UPDATE_DISK=$DISK XYLEM_UPDATE_CMDLINE=/run/cmdline XYLEM_UPDATE_RAM=/run/ram \
		chroot $T/r /usr/sbin/xylem-update info > $T/info 2> /dev/null
	INFO_CODE=$?
	tr '\n' '|' < $T/info >> $T/infos
	echo >> $T/infos
	# Through: S99bootdone clears the boot flag
	[ -n "$RESTARTED" ] || [ $CODE != 0 ] || ram_put 0 0
	! mountpoint -q $T/r/run/xylem/boot || umount $T/r/run/xylem/boot
	storage stop
	for m in run/ram run tmp sys proc dev; do umount $T/r/$m; done
	umount $T/r
	return 0
}

# Boots, warm, until one doesn't restart: what a unit does by itself
settle() {
	n=0
	while [ $n -lt 8 ]; do
		linux
		[ -n "$RESTARTED" ] || return 0
		uboot warm
		n=$((n + 1))
	done
	return 1
}

# The card's partitions read-only, to look at; and put a file on LEAF
look() {
	mount -t ext4 -o ro,noload "$(part data)" $T/look/data
	mount -t exfat -o ro "$(part games)" $T/look/leaf
	mount -t vfat -o ro "$(fatpart)" $T/look/fat
}
unlook() { umount $T/look/data $T/look/leaf $T/look/fat; }
put() { # put FILE [NAME]
	mount -t exfat "$(part games)" $T/m
	cp "$1" "$T/m/${2:-${1##*/}}"
	sync
	umount $T/m
}
U=$T/look/data/xylem/update
state() { cat $U/state 2> /dev/null; }
history_has() { grep -q "^$(sha < "/files/$1-$CHAIN.manifest") $2 " $U/history; }
leaf_has() { ls $T/look/leaf | grep -q "$1"; }
writing_lines() { grep -c 'writing slot b$' $T/look/leaf/xylem.log 2> /dev/null || :; }
logged() { grep -q "$1" $T/kmsg; }
root_a_same() { [ "$(sha < "$(part rootfs)")" = "$RA_SHA" ]; }
root_b_is() { [ "$(head -c "$(field "$1" root_size)" "$(part rootfs_b)" | sha)" = "$(field "$1" root_sha256)" ]; }
# Root B's first 16 MiB as the card's first boot left them (the image's
# backup GPT is there, where the image ended)
root_b_untouched() { [ "$(head -c 16777216 "$(part rootfs_b)" | sha)" = "$RB_SHA" ]; }

# The card a case starts from: the built image, its first boot done (root B
# and LEAF made), this tree's updater and boot scripts on it. prepare_ready
# runs the first-boot storage setup once after the first-boot check below so
# later cases start from $T/base-ready.img directly.
fresh_raw() {
	cp $T/base.img $T/card.img
	truncate -s 3G $T/card.img
	head -c 16 /dev/zero > $T/ram
	# Its first boot's storage start: root B and LEAF
	attach $T/card.img
	mount -t ext4 -o ro,noload "$(part rootfs)" $T/r
	storage start
	storage stop
	umount $T/r
	detach
	attach $T/card.img
	RB_SHA=$(head -c 16777216 "$(part rootfs_b)" | sha)
}
prepare_ready() {
	mv $T/base.img $T/base-ready.img
	truncate -s 3G $T/base-ready.img
	attach $T/base-ready.img
	mount -t ext4 -o ro,noload "$(part rootfs)" $T/r
	storage start
	storage stop
	umount $T/r
	detach
}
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
	truncate -s "$(ls -l "$1" | awk '{print $5}')" "$2"
}
fresh() {
	sparse_cp $T/base-ready.img $T/card.img
	head -c 16 /dev/zero > $T/ram
	attach $T/card.img
}
done_card() { detach; rm -f $T/card.img; }

# A confirmed update of FILE from slot FROM to slot TO, every boot checked
confirmed_to() { # confirmed_to FILE TO VERSION
	look
	check "running slot $2, version $3" [ "$SLOT" = "$2" ]
	check "slot $2 is the confirmed one" slot_mark_is "$2"
	check "no state left" [ -z "$(state)" ]
	check "the history says confirmed" history_has "$1" confirmed
	check "no update file left on LEAF" sh -c "! ls $T/look/leaf | grep -qi '\.xup\$'"
	check "no trial marks left" sh -c "! ls $T/look/fat | grep -q '^tr[yi]'"
	unlook
}
# info as the contract has it: these five keys in this order, exit 0
info_is() { # info_is SLOT CHAIN VERSION BUILD STATE
	[ "$INFO_CODE" = 0 ] &&
		[ "$(cat $T/info)" = "$(printf 'slot=%s\nchain=%s\nversion=%s\nbuild=%s\nstate=%s' "$@")" ]
}
slot_mark_is() { if [ "$1" = b ]; then [ -e $T/look/fat/slot-b ]; else [ ! -e $T/look/fat/slot-b ]; fi; }

for CHAIN in $CHAINS; do
	case $CHAIN in
	mainline) IMG=/src/out/xylem-$BOARD.img SCR=boot.scr GOOD=boot.good.scr OTHER=rkuboot ;;
	rkuboot) IMG=/src/out/xylem-$BOARD-rkuboot.img SCR=rkuboot.scr GOOD=rkuboot.good.scr OTHER=mainline ;;
	esac
	echo "== $CHAIN: the card ($IMG)"
	cp "$IMG" $T/base.img
	attach $T/base.img
	ROOTA_UUID=$(sfdisk --dump $LOOP 2> /dev/null | grep 'name="rootfs"' | tr ',' '\n' | sed -n 's/^.* uuid= *//p' | tr 'A-F' 'a-f')
	# The card's own copies against this tree's
	mount -t ext4 "$(part rootfs)" $T/m
	if cmp -s $T/m/usr/sbin/xylem-update "$UPDATE"; then
		note "the card's xylem-update is this tree's"
	else
		note "the card's xylem-update differs from this tree's; testing this tree's"
		cp "$UPDATE" $T/m/usr/sbin/xylem-update
	fi
	check "the card's root says version $CARD_VER ($CARD_BUILD)" grep -qx "version $CARD_VER" $T/m/etc/xylem/version
	umount $T/m
	mount -t vfat "$(fatpart)" $T/m
	if [ "$(tail -c +73 $T/m/$SCR | tr -d '\0')" = "$(tail -c +73 /files/scripts/$CHAIN.scr | tr -d '\0')" ]; then
		note "the card's $SCR is this tree's boot script"
	else
		note "the card's $SCR differs from this tree's; testing this tree's"
	fi
	cp /files/scripts/$CHAIN.scr $T/m/$SCR
	cp /files/scripts/$CHAIN.scr $T/m/$GOOD
	umount $T/m
	RA_SHA=$(sha < "$(part rootfs)")
	# The kernel's release, as uname -r gives it on the unit: the one the
	# card's own root has modules for (every update here carries that kernel)
	mount -t ext4 -o ro,noload "$(part rootfs)" $T/m
	KREL=$(ls $T/m/lib/modules | head -n 1)
	# os-release's VERSION_ID is the version the updater compares (the OS
	# contract: numbers joined by dots), BUILD_ID its build
	osr_v=$(sed -n 's/^VERSION_ID=//p' $T/m/usr/lib/os-release)
	osr_b=$(sed -n 's/^BUILD_ID=//p' $T/m/usr/lib/os-release)
	check "os-release says VERSION_ID=$osr_v, the updater's version" [ "$osr_v" = "$(sed -n 's/^version //p' $T/m/etc/xylem/version)" ]
	check "and BUILD_ID=$osr_b, its build" [ "$osr_b" = "$(sed -n 's/^build //p' $T/m/etc/xylem/version)" ]
	umount $T/m
	check "the card's root has modules for its kernel ($KREL)" [ -n "$KREL" ]
	detach
	sync

	echo "== $CHAIN: no update file"
	fresh_raw
	check "the first boot made root B" [ -n "$(pnum rootfs_b)" ]
	check "and LEAF" [ -n "$(pnum games)" ]
	uboot cold
	check "U-Boot boots slot a" [ "$SLOT" = a ]
	check "no trial" [ "$TRIAL" = 0 ]
	check "the command line says xylem.slot=a" sh -c "echo '$ARGS' | grep -q 'xylem.slot=a'"
	linux
	check "the updater runs and asks for no restart" eval '[ $CODE = 0 ] && [ -z "$RESTARTED" ]'
	check "it logs nothing" [ ! -s $T/kmsg ]
	check "info: slot a, $CHAIN, $CARD_VER, no state, exit 0" info_is a $CHAIN "$CARD_VER" "$CARD_BUILD" none
	look
	check "and leaves no state" [ -z "$(state)" ]
	unlook
	done_card
	prepare_ready

	echo "== $CHAIN: an update applied and confirmed ($CARD_VER to $V1)"
	fresh
	put /files/up1-$CHAIN.xup
	uboot cold
	linux
	check "it asks for a restart" [ -n "$RESTARTED" ]
	check "info before the restart: slot a, $CARD_VER, state trial" info_is a $CHAIN "$CARD_VER" "$CARD_BUILD" trial
	check "root A is as it was" root_a_same
	check "root B holds $V1's root, read back" root_b_is up1
	look
	check "the state says slot b is on trial" eval 'state | grep -q "^trial b "'
	check "the update file is gone from LEAF" sh -c "! ls $T/look/leaf | grep -qi 'xup\$'"
	check "slot b's kernel is on the boot partition" [ "$(sha < $T/look/fat/b/$( [ $CHAIN = mainline ] && echo Image || echo Image.gz))" = "$(member up1 kernel)" ]
	check "slot b's device tree too" [ "$(sha < $T/look/fat/b/$XYLEM_DTB)" = "$(member up1 devicetree)" ]
	check "slot a's kernel is as it was" [ -e $T/look/fat/$( [ $CHAIN = mainline ] && echo Image || echo Image.gz) ]
	check "no temporary files left" sh -c "! find $T/look/fat -name '*.new' | grep -q ."
	if [ $CHAIN = mainline ]; then
		check "/try-b is on the boot partition" [ -e $T/look/fat/try-b ]
	else
		check "the RAM page asks for slot b (XYTB at 0x30040008)" [ "$(ram_word 8)" = 58595442 ]
	fi
	check "the boot flag is cleared for the restart" [ "$(ram_word 0)" = 00000000 ]
	unlook
	uboot warm
	check "the restart boots slot b, on trial" [ "$SLOT:$TRIAL" = b:b ]
	check "with $V1's kernel" [ "$KSHA" = "$(member up1 kernel)" ]
	if [ $CHAIN = mainline ]; then
		look
		check "U-Boot marked /tried-b first" [ -e $T/look/fat/tried-b ]
		unlook
	else
		check "U-Boot moved the request to 0x3004000c" [ "$(ram_word 8):$(ram_word 12)" = 00000000:58595442 ]
	fi
	linux
	check "slot b confirms without a restart" eval '[ $CODE = 0 ] && [ -z "$RESTARTED" ]'
	check "it said so" logged "confirmed"
	check "info: slot b, $V1, build tv1, no state" info_is b $CHAIN "$V1" tv1 none
	confirmed_to up1 b "$V1"
	[ $CHAIN = mainline ] || check "the RAM page's request is cleared" [ "$(ram_word 12)" = 00000000 ]
	uboot warm
	check "the next boot is slot b, no trial" [ "$SLOT:$TRIAL" = b:0 ]
	linux
	check "with nothing to do" eval '[ -z "$RESTARTED" ] && [ ! -s $T/kmsg ]'
	uboot cold
	check "a power-on boots slot b too" [ "$SLOT:$TRIAL" = b:0 ]

	echo "== $CHAIN: a second update, to slot a ($V1 to $V2), with its own boot script"
	put /files/up2-$CHAIN.xup
	linux
	check "it asks for a restart" [ -n "$RESTARTED" ]
	uboot warm
	check "the restart boots slot a, on trial" [ "$SLOT:$TRIAL" = a:a ]
	check "with $V2's kernel" [ "$KSHA" = "$(member up2 kernel)" ]
	linux
	confirmed_to up2 a "$V2"
	look
	check "the card's $SCR is the one $V2 brought" [ "$(sha < $T/look/fat/$SCR)" = "$(member up2 boot.scr)" ]
	check "its $GOOD is the card's own" cmp -s $T/look/fat/$GOOD /files/scripts/$CHAIN.scr
	unlook
	uboot cold
	check "the new boot script boots slot a" [ "$SLOT:$TRIAL" = a:0 ]
	check "and runs: its line is in the script U-Boot ran" grep -q "version $V2 brought" $T/sim-1.sh
	done_card

	# A kill at each step, then the power off and on: the card boots the
	# confirmed slot (or, once the trial is marked, the trial), and the boots
	# after that finish the update by themselves
	up1_chunks=$(( ($(field up1 root_size) + 16777215) / 16777216 ))
	mid_chunk=$((up1_chunks / 2))
	[ "$mid_chunk" -ge 2 ] || mid_chunk=2
	for step in applying unmarked write-1 write-$mid_chunk written read-$mid_chunk read boot-new boot script state try deleted; do
		echo "== $CHAIN: power lost at the apply's step '$step'"
		fresh
		put /files/up1-$CHAIN.xup
		uboot cold
		CUT=$step linux
		check "the updater was stopped there" eval '[ $CODE != 0 ] && [ -z "$RESTARTED" ]'
		case $step in
		state | try | deleted) cut_state=trial ;;
		*) cut_state=applying ;;
		esac
		check "info after the cut: slot a, state $cut_state" info_is a $CHAIN "$CARD_VER" "$CARD_BUILD" $cut_state
		check "root A is as it was" root_a_same
		# The apply's first line is on LEAF before the root is written, so a
		# cut while writing shows in xylem.log
		case $step in
		applying | unmarked) ;;
		*)
			look
			check "xylem.log on LEAF says it was writing slot b" [ "$(writing_lines)" = 1 ]
			unlook
			;;
		esac
		uboot cold
		case $CHAIN:$step in
		mainline:try | mainline:deleted) check "the next boot is slot b's trial (marked before the cut)" [ "$SLOT:$TRIAL" = b:b ] ;;
		*) check "the next boot is slot a, the confirmed one" [ "$SLOT:$TRIAL" = a:0 ] ;;
		esac
		check "then the update finishes by itself" settle
		confirmed_to up1 b "$V1"
		check "root B holds $V1's root" root_b_is up1
		# Started over when the cut came before the trial was asked for
		case $step in
		write-* | written | read* | boot* | script) want=2 ;;
		*) want=1 ;;
		esac
		look
		check "xylem.log shows $want write(s) of slot b" [ "$(writing_lines)" = $want ]
		unlook
		done_card
	done

	for step in confirm-slot confirm-script confirm-marks confirm-state; do
		echo "== $CHAIN: power lost while slot b confirms ('$step')"
		fresh
		put /files/up1-$CHAIN.xup
		uboot cold
		linux
		uboot warm
		CUT=$step linux
		check "the updater was stopped there" [ $CODE != 0 ]
		uboot cold
		check "the next boot is slot b" [ "$SLOT" = b ]
		check "it finishes by itself" settle
		confirmed_to up1 b "$V1"
		done_card
	done

	echo "== $CHAIN: a trial that hangs and is switched off"
	fresh
	put /files/up1-$CHAIN.xup
	uboot cold
	linux
	uboot warm
	check "slot b is tried" [ "$SLOT:$TRIAL" = b:b ]
	uboot cold
	check "switched off and on: slot a" [ "$SLOT:$TRIAL" = a:0 ]
	linux
	if [ $CHAIN = mainline ]; then
		check "slot a knows the trial ran (/tried-b) and records a rollback" logged "was tried and didn't confirm"
		check "no restart" [ -z "$RESTARTED" ]
		look
		check "the history says rolled-back" history_has up1 rolled-back
	else
		# rkuboot: the power off lost the request it took, so slot a can't
		# tell a hang from a request lost before the trial: it asks again,
		# once (MAX_ASKS), and then gives up
		check "slot a can't tell, and asks once more" eval '[ -n "$RESTARTED" ] && logged "asking again"'
		uboot warm
		check "slot b is tried again" [ "$SLOT:$TRIAL" = b:b ]
		uboot cold
		check "switched off and on again: slot a" [ "$SLOT:$TRIAL" = a:0 ]
		linux
		check "slot a gives up on it" eval '[ -z "$RESTARTED" ] && logged "never started"'
		look
		check "the history says gave-up" history_has up1 gave-up
	fi
	check "no state left" [ -z "$(state)" ]
	check "no trial marks left" sh -c "! ls $T/look/fat | grep -q '^tr'"
	check "slot a is still the confirmed one" [ ! -e $T/look/fat/slot-b ]
	unlook
	uboot cold
	check "the next boot is slot a, no trial" [ "$SLOT:$TRIAL" = a:0 ]

	echo "== $CHAIN: the same file copied back after it rolled back: refused"
	put /files/up1-$CHAIN.xup
	linux
	check "no restart" [ -z "$RESTARTED" ]
	check "it says it had it before" logged "had it before"
	look
	check "the file is renamed .refused" leaf_has "up1-$CHAIN.xup.refused"
	check "no state" [ -z "$(state)" ]
	unlook
	check "the reason is in xylem.log on LEAF" sh -c "mount -o ro -t exfat $(part games) $T/m && grep -q 'had it before' $T/m/xylem.log; r=\$?; umount $T/m; exit \$r"
	done_card

	echo "== $CHAIN: a trial that panics (a reset with the boot flag still set)"
	fresh
	put /files/up1-$CHAIN.xup
	uboot cold
	linux
	uboot warm
	check "slot b is tried" [ "$SLOT:$TRIAL" = b:b ]
	check "the boot flag is set as the kernel starts" [ "$(ram_word 0)" = 58594c42 ]
	uboot warm
	check "the reset boots slot a" [ "$SLOT:$TRIAL" = a:0 ]
	check "after the fallback script (xylem.last=unfinished)" sh -c "echo '$ARGS' | grep -q 'xylem.last=unfinished'"
	linux
	check "slot a records the rollback" eval '[ -z "$RESTARTED" ] && logged "was tried and didn.t confirm"'
	look
	check "the history says rolled-back" history_has up1 rolled-back
	unlook
	done_card

	echo "== $CHAIN: a trial whose root isn't healthy (Weston's library gone)"
	fresh
	put /files/sick-$CHAIN.xup
	uboot cold
	linux
	uboot warm
	check "slot b is tried" [ "$SLOT:$TRIAL" = b:b ]
	linux
	check "it doesn't confirm, and restarts" eval '[ -n "$RESTARTED" ] && logged "isn.t healthy"'
	uboot warm
	check "the restart boots slot a" [ "$SLOT:$TRIAL" = a:0 ]
	linux
	check "slot a records the rollback" eval '[ -z "$RESTARTED" ] && logged "didn.t confirm"'
	look
	check "the history says rolled-back" history_has sick rolled-back
	check "slot a is the confirmed one" [ ! -e $T/look/fat/slot-b ]
	unlook
	done_card

	echo "== $CHAIN: a trial whose root has no modules for its kernel"
	fresh
	put /files/nomod-$CHAIN.xup
	uboot cold
	linux
	uboot warm
	check "slot b is tried" [ "$SLOT:$TRIAL" = b:b ]
	linux
	check "it doesn't confirm, and restarts" eval '[ -n "$RESTARTED" ] && logged "no modules for the kernel it runs"'
	uboot warm
	check "the restart boots slot a" [ "$SLOT:$TRIAL" = a:0 ]
	linux
	look
	check "the history says rolled-back" history_has nomod rolled-back
	unlook
	echo "== $CHAIN: power lost while slot a records that rollback"
	done_card
	fresh
	put /files/sick-$CHAIN.xup
	uboot cold
	linux
	uboot warm
	linux
	uboot warm
	CUT=rollback linux
	uboot cold
	check "the next boot is slot a, no trial" [ "$SLOT:$TRIAL" = a:0 ]
	linux
	check "with nothing to do" eval '[ -z "$RESTARTED" ] && [ ! -s $T/kmsg ]'
	look
	check "the history says rolled-back" history_has sick rolled-back
	unlook
	echo "== $CHAIN: then another update to the same slot, over the marks that cut left"
	put /files/up1-$CHAIN.xup
	check "it applies and confirms by itself" settle
	confirmed_to up1 b "$V1"
	done_card

	if [ $CHAIN = rkuboot ]; then
		echo "== $CHAIN: power lost as slot a asks again"
		fresh
		put /files/up1-$CHAIN.xup
		uboot cold
		linux
		uboot warm
		uboot cold
		CUT=ask linux
		uboot cold
		check "the next boot is slot a" [ "$SLOT:$TRIAL" = a:0 ]
		linux
		check "slot a gives up on it (it asked twice)" eval '[ -z "$RESTARTED" ] && logged "never started"'
		done_card
	fi

	echo "== $CHAIN: files that are refused"
	fresh
	cp /files/up1-$CHAIN.xup $T/format2.xup
	printf 2 | dd of=$T/format2.xup bs=1 seek=525 conv=notrunc 2> /dev/null
	cp /files/up1-$CHAIN.xup $T/damaged.xup
	printf XXXXXXXXXXXXXXXX | dd of=$T/damaged.xup bs=1 seek=5000000 conv=notrunc 2> /dev/null
	uboot cold
	for c in "board-$CHAIN.xup:for the board $WRONG_BOARD" "wrongchain-$CHAIN.xup:for the $OTHER boot chain" \
		"format2.xup:format 2 isn't one" "damaged.xup:its root.ext4.gz is damaged" \
		"older-$CHAIN.xup:older than this system" "same-$CHAIN.xup:is version $CARD_VER already" \
		"devver-$CHAIN.xup:its version (dev) isn't a version"; do
		f=${c%%:*} why=${c#*:}
		[ -f /files/$f ] && put /files/$f || put $T/$f
		linux
		check "$f: refused, no restart" [ -z "$RESTARTED" ]
		check "$f: because '$why'" logged "$why"
		look
		check "$f: renamed .refused" leaf_has "$f.refused"
		check "$f: no state" [ -z "$(state)" ]
		unlook
		check "$f: root B untouched" root_b_untouched
	done
	echo "== $CHAIN: a lab card (version dev) takes a numbered update, even one below the release's"
	done_card
	fresh
	mount -t ext4 "$(part rootfs)" $T/m
	printf 'version dev\nbuild labtest\nname dev\n' > $T/m/etc/xylem/version
	umount $T/m
	uboot cold
	linux
	check "info: version dev, build labtest" info_is a $CHAIN dev labtest none
	put /files/devver-$CHAIN.xup
	linux
	check "a dev-versioned file is refused here too" eval '[ -z "$RESTARTED" ] && logged "its version (dev) isn.t a version"'
	put /files/v009-$CHAIN.xup
	linux
	check "0.0.9 is taken: a restart to try it" eval '[ -n "$RESTARTED" ] && logged "version 0.0.9 written to slot b"'
	check "info before the restart: dev, state trial" info_is a $CHAIN dev labtest trial
	uboot warm
	check "the restart boots slot b, on trial" [ "$SLOT:$TRIAL" = b:b ]
	linux
	check "it confirms" eval '[ -z "$RESTARTED" ] && logged "confirmed"'
	check "info: slot b, 0.0.9" info_is b $CHAIN 0.0.9 t009 none
	look
	check "the history says confirmed" history_has v009 confirmed
	unlook
	put /files/up1-$CHAIN.xup
	linux
	check "and from 0.0.9, numbers compare again: $V1 is newer, taken" eval '[ -n "$RESTARTED" ] && logged "version '"$V1"' written to slot a"'
	done_card
	fresh
	uboot cold

	echo "== $CHAIN: a boot script without slots (no xylem.slot=): nothing happens"
	put /files/up1-$CHAIN.xup
	ARGS=$(echo "$ARGS" | sed 's/ xylem.slot=a//')
	linux
	check "no restart, nothing logged" eval '[ -z "$RESTARTED" ] && [ ! -s $T/kmsg ]'
	check "info: slot none, still all five keys" info_is none $CHAIN "$CARD_VER" "$CARD_BUILD" none
	look
	check "the file stays" leaf_has "up1-$CHAIN.xup\$"
	unlook
	check "root B untouched" root_b_untouched
	done_card
	rm -f $T/base-ready.img $T/base.img
done

# Every info this run read, one per line with | for its line ends, for the
# contract's reader (leaf-contracts, contracts/xylem-os) to replay
sort -u $T/infos | sed 's/^/INFO /'
echo "== $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
