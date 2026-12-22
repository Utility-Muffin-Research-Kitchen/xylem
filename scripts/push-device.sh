#!/bin/sh
# The unit's half of scripts/push.sh, sent over and run by it. busybox sh.
#
#   state DTB      paths on stdin ("f PATH", "l PATH" or "d PATH"); prints
#                  what the unit has for each, which boot chain its card is
#                  for, and its boot files
#   apply          installs /.xylem-push (the bundle): test-runs any protected
#                  file first, moves each changed file into place (a rename,
#                  so a running program keeps its old copy), removes what the
#                  new build doesn't have, installs the new file list
#   boot           puts the bundle's boot files on the boot partition: a new
#                  kernel only as /Image.try, which boot.cmd boots once
#   confirm DTB    keeps a kernel that came up on trial: /Image.try becomes
#                  /Image, the modules in VERSION.try move into place
#   clean-try      drops a trial that didn't come up
#
# The boot partition's names are the board's boot.cmd's: the kernel /Image, a
# trial /Image.try with its device tree /try.dtb, and /tried, which boot.cmd
# writes before it boots a trial, so a trial boots once. They belong to the
# one boot chain there is, mainline U-Boot. A card that boots another way
# would be told apart in chain() and get its own names beside these.
#
# state and apply read and write the root filesystem through ROOT, a plain
# bind of / (no submounts), so a file with something mounted over it is seen
# and replaced as it is on the card: a trial's modules bound over the
# kernel's own on a trial boot, say. The stage is in ROOT too, since a rename
# between two mounts fails even on one filesystem.
set -eu

BUNDLE=/.xylem-push
WORK=${XYLEM_PUSH_DEVICE_WORK:-/run/xylem-push}
ROOT=$WORK/root
BOOT=$WORK/boot
STAGE=$ROOT/.xylem-stage

cleanup_mounts() {
	mountpoint -q "$BOOT" && umount "$BOOT" || true
	mountpoint -q "$ROOT" && umount "$ROOT" || true
}
trap cleanup_mounts EXIT

root_bind() {
	mkdir -p "$ROOT"
	mountpoint -q "$ROOT" || mount --bind / "$ROOT"
}

# The boot partition of the card the root is on: by its GPT name, xylem-boot
# (boot on a card from before the base OS); else (a card whose partitions have
# no names) the first
boot_part() {
	sys=$(readlink -f "/sys/dev/block/$(mountpoint -d /)")
	disk=${sys%/*}
	disk=${disk##*/}
	case $disk in
	mmcblk*) [ "$(cat "${sys%/*}/device/type")" = SD ] || {
		echo "push: root is not on an SD card; not mounting its boot partition" >&2
		return 1
	} ;;
	esac
	[ -n "$disk" ] || return 1
	for p in /sys/block/"$disk"/"$disk"*; do
		if grep -qE '^PARTNAME=(xylem-boot|boot)$' "$p/uevent" 2> /dev/null; then
			echo "/dev/${p##*/}"
			return 0
		fi
	done
	case $disk in
	mmcblk*) echo "/dev/${disk}p1" ;;
	*) echo "/dev/${disk}1" ;;
	esac
}

mount_boot() {
	part=$(boot_part)
	mkdir -p "$BOOT"
	if mountpoint -q "$BOOT"; then
		mount -o "remount,$1" "$BOOT"
	else
		mount -o "$1" "$part" "$BOOT"
	fi
}

# Which boot chain the mounted boot partition is for. One so far: mainline
# U-Boot running the board's boot.cmd. Another would be told apart here, by
# a file only its boot partition has, and named in push-prep.py's CHAINS.
chain() {
	echo mainline
}

# Forget a trial's tried mark: /tried. A chain that keeps its mark somewhere
# else clears it here too.
untry() {
	rm -f "$BOOT/tried"
}

cmd_state() {
	dtb=$1
	root_bind
	list=$WORK/state.files
	modes=$WORK/state.modes
	: > "$list"
	while read -r t p; do
		if [ "$t" = d ]; then
			if [ -d "$ROOT/$p" ]; then echo "D $p"; else echo "- $p"; fi
		elif [ -L "$ROOT/$p" ]; then
			echo "l $p $(readlink "$ROOT/$p")"
		elif [ -f "$ROOT/$p" ]; then
			echo "$ROOT/$p" >> "$list"
		elif [ -e "$ROOT/$p" ]; then
			echo "d $p"
		else
			echo "- $p"
		fi
	done
	if [ -s "$list" ]; then
		if stat -c %a / > /dev/null 2>&1; then
			tr '\n' '\0' < "$list" | xargs -0 stat -c '%a %n' > "$modes"
		else
			: > "$modes"
		fi
		# The modes are read in BEGIN: with no stat (a busybox built without
		# it) the file is empty, and an NR == FNR join would take the hashes
		# for modes. A path may have spaces (OpenAL's "Default HRTF.mhr"): the
		# mode comes first in a modes line, and sha256sum's path starts at 67
		tr '\n' '\0' < "$list" | xargs -0 sha256sum |
			awk -v modes="$modes" -v root="$ROOT/" '
				BEGIN { while ((getline l < modes) > 0) { i = index(l, " "); mode[substr(l, i + 1)] = substr(l, 1, i - 1) } }
				{ p = substr($0, 67); m = (p in mode) ? mode[p] : "-"; p = substr(p, length(root) + 1); print "f", p, $1, m }'
	fi
	mount_boot ro
	c=$(chain)
	echo "c $c"
	case $c in
	mainline) names="Image $dtb boot.scr boot.good.scr" ;;
	esac
	for f in $names; do
		if [ -f "$BOOT/$f" ]; then
			echo "b $f $(sha256sum < "$BOOT/$f" | cut -d' ' -f1)"
		elif [ -e "$BOOT/$f" ] || [ -L "$BOOT/$f" ]; then
			echo "b $f present"
		else
			echo "b $f -"
		fi
	done
	umount "$BOOT"
	rm -f "$list" "$modes"
}

cmd_apply() {
	mount -o remount,rw /
	root_bind
	rm -rf /.xylem-stage "$STAGE"
	mkdir -p "$STAGE"
	tar -x -f "$BUNDLE/payload.tar" -C "$STAGE"

	# Protected files allowed this once: each must run before anything moves
	while read -r p; do
		[ -n "$p" ] || continue
		case $p in
		bin/busybox)
			"$STAGE/bin/busybox" true &&
				"$STAGE/bin/busybox" sh -c 'exit 0' &&
				"$STAGE/bin/busybox" ls / > /dev/null || {
				echo "push: the new busybox failed its test run; nothing installed" >&2
				exit 1
			}
			echo "push: the new busybox runs; replacing it"
			;;
		*)
			[ -e "$STAGE/$p" ] || { echo "push: $p missing from the payload" >&2; exit 1; }
			;;
		esac
	done < "$BUNDLE/allowed"

	# Directories the build has and the unit doesn't (mount points)
	while read -r mode p; do
		[ -n "$p" ] || continue
		mkdir -p "$ROOT/$p"
		chmod "$mode" "$ROOT/$p"
	done < "$BUNDLE/mkdirs"

	n=0
	while read -r p; do
		[ -n "$p" ] || continue
		if [ -d "$ROOT/$p" ] && [ ! -L "$ROOT/$p" ]; then
			echo "push: /$p is a directory on the unit; skipped" >&2
			continue
		fi
		d=${p%/*}
		[ "$d" = "$p" ] || mkdir -p "$ROOT/$d"
		# A link in the way would take the file into what it points at
		[ -L "$ROOT/$p" ] && rm -f "$ROOT/$p"
		mv -f "$STAGE/$p" "$ROOT/$p"
		n=$((n + 1))
	done < "$BUNDLE/changed"

	r=0
	while read -r p; do
		[ -n "$p" ] || continue
		if [ -f "$ROOT/$p" ] || [ -L "$ROOT/$p" ]; then
			rm -f "$ROOT/$p"
			r=$((r + 1))
		fi
	done < "$BUNDLE/removed"

	mkdir -p "$ROOT/etc/xylem"
	cp "$BUNDLE/files" "$ROOT/etc/xylem/files.new"
	mv -f "$ROOT/etc/xylem/files.new" "$ROOT/etc/xylem/files"
	rm -rf "$STAGE"
	sync
	echo "push: installed $n, removed $r"
}

cmd_boot() {
	[ -d "$BUNDLE/boot" ] || return 0
	mount_boot rw
	# The fallback script, only for a card that has none, first: it's the
	# boot script the card booted with, before a new one replaces it. The
	# build's copy is for a card with no boot script at all.
	good=$BOOT/boot.good.scr
	if [ -f "$BUNDLE/boot/boot.good.scr" ] && [ ! -e "$good" ] && [ ! -L "$good" ]; then
		if [ -f "$BOOT/boot.scr" ]; then
			cp "$BOOT/boot.scr" "$good.new"
			echo "push: boot partition: boot.good.scr (the card's own boot.scr)"
		else
			cp "$BUNDLE/boot/boot.good.scr" "$good.new"
			echo "push: boot partition: boot.good.scr (the build's)"
		fi
		mv -n "$good.new" "$good"
		rm -f "$good.new"
	fi
	for f in "$BUNDLE"/boot/*; do
		[ -f "$f" ] || continue
		case ${f##*/} in boot.good.scr) continue ;; esac
		dest=$BOOT/${f##*/}
		cp "$f" "$dest.new"
		mv -f "$dest.new" "$dest"
		echo "push: boot partition: ${f##*/}"
	done
	# A fresh trial: a tried mark left by an earlier one would skip it. Only
	# when this push brings one: a push without a kernel leaves the mark, so
	# a trial already tried and failed stays off.
	[ ! -f "$BUNDLE/boot/Image.try" ] || untry
	sync
	umount "$BOOT"
}

cmd_confirm() {
	dtb=$1
	v=$(uname -r)
	mount_boot rw
	[ -f "$BOOT/Image.try" ] && mv -f "$BOOT/Image.try" "$BOOT/Image"
	[ -f "$BOOT/try.dtb" ] && mv -f "$BOOT/try.dtb" "$BOOT/$dtb"
	untry
	sync
	umount "$BOOT"
	if [ -n "$v" ] && [ -d "/lib/modules/$v.try" ]; then
		mount -o remount,rw /
		umount "/lib/modules/$v" 2> /dev/null || true
		rm -rf "/lib/modules/$v.old"
		[ -d "/lib/modules/$v" ] && mv "/lib/modules/$v" "/lib/modules/$v.old"
		mv "/lib/modules/$v.try" "/lib/modules/$v"
		rm -rf "/lib/modules/$v.old"
	fi
	sync
	echo "push: kept the new kernel ($(uname -v))"
}

cmd_clean_try() {
	mount_boot rw
	rm -f "$BOOT/Image.try" "$BOOT/try.dtb"
	untry
	sync
	umount "$BOOT"
	mount -o remount,rw /
	for d in /lib/modules/*.try; do
		[ -d "$d" ] && rm -rf "$d"
	done
	sync
	echo "push: trial removed; the kernel the card had stays"
}

case "${1:-}" in
state) cmd_state "$2" ;;
apply) cmd_apply ;;
boot) cmd_boot ;;
confirm) cmd_confirm "$2" ;;
clean-try) cmd_clean_try ;;
*) echo "usage: $0 state DTB|apply|boot|confirm DTB|clean-try" >&2; exit 2 ;;
esac
