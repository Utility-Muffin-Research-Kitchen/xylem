#!/bin/sh
# Update a running unit from the last build, over SSH, without a reflash.
# From Green Genes' gg-push.sh.
#
#   scripts/push.sh [--allow PATH]... [--plan] [--no-reboot] [--userspace] BOARD HOST
#   scripts/push.sh --clean-try BOARD HOST
#   scripts/push.sh --confirm BOARD HOST
#
# Sends only the files that differ from what the unit has (it hashes its own
# copies), removes the files the unit's build had and this one doesn't (its
# /etc/xylem/files), and never touches the protected ones (libc, busybox, the
# boot screen, dropbear, the cable network, inittab, rcS, the SSH key; listed
# in scripts/push-prep.py) unless one is named with --allow: busybox is
# test-run on the unit before it's swapped in. A unit whose image was built
# without /etc/xylem/files just gets nothing removed. A file whose mode alone
# changed isn't sent: the unit's busybox has no stat to read modes with.
#
# A new kernel or new modules go as a trial: the kernel as /Image.try (and
# /try.dtb for a new device tree), the modules as /lib/modules/VERSION.try.
# The push then reboots the unit, which boots the trial once (the board's
# boot.cmd), and keeps it if it comes up running that kernel; if it doesn't
# come up, a reset boots the old /Image again, and --clean-try drops the trial.
# --no-reboot leaves the trial for the next reboot, unconfirmed; --confirm
# keeps a trial kernel the unit is running now (only then: the reboot after an
# unconfirmed trial goes back to the old /Image). --userspace sends the root's
# files only and leaves the unit's kernel, device tree, modules and boot.scr
# as they are (for a card that carries a kernel from somewhere else).
#
# Only a development build (make DEV=1) is pushed. A release, the default,
# has no SSH key and doesn't start dropbear, so its root on a unit would cut
# off the SSH this runs over: the push refuses one.
#
# The build is read from xylem's Docker volume (the Makefile's; XYLEM_VOLUME
# names another, as the Makefile's VOLUME does, and XYLEM_OUTPUT another
# output directory than /work/output-BOARD). The root comes from the build's
# images/rootfs.tar (BR2_TARGET_ROOTFS_TAR). --plan leaves the bundle in
# out/push-BOARD/ without installing it. XYLEM_PUSH_DEVICE_WORK changes the
# unit's scratch directory. SSH as in scripts/boots.sh (XYLEM_SSH_KEY, no
# host-key check).
set -eu

usage() {
	echo "usage: $0 [--allow PATH]... [--plan] [--no-reboot] [--userspace] BOARD HOST" >&2
	echo "       $0 --clean-try BOARD HOST" >&2
	echo "       $0 --confirm BOARD HOST" >&2
	exit 2
}

allow=
reboot=1
userspace=
clean=0
confirm=0
plan=0
while [ $# -gt 0 ]; do
	case $1 in
	--allow) [ $# -ge 2 ] || usage; allow="$allow --allow $2"; shift 2 ;;
	--plan) plan=1; shift ;;
	--no-reboot) reboot=0; shift ;;
	--userspace) userspace=--userspace; shift ;;
	--clean-try) clean=1; shift ;;
	--confirm) confirm=1; shift ;;
	-*) usage ;;
	*) break ;;
	esac
done
[ $# -eq 2 ] || usage
[ $plan -eq 0 ] || { [ $clean -eq 0 ] && [ $confirm -eq 0 ]; } || usage
board=$1
host=$2

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$repo/out/push-$board
output=${XYLEM_OUTPUT:-/work/output-$board}
device_work=${XYLEM_PUSH_DEVICE_WORK:-/run/xylem-push}
case $device_work in /*) ;; *) usage ;; esac
case $device_work/ in *[!a-zA-Z0-9_./-]*|*/../*|*/./*|*//*) usage ;; esac

# As in scripts/boots.sh, but for three missed keepalives where it allows two
ssh_() {
	set -- -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no \
		-o LogLevel=ERROR -o BatchMode=yes \
		-o ConnectTimeout=3 -o ServerAliveInterval=2 -o ServerAliveCountMax=3 \
		root@"$host" "$@"
	if [ -n "${XYLEM_SSH_KEY:-}" ]; then
		ssh -i "$XYLEM_SSH_KEY" -o IdentitiesOnly=yes "$@"
	else
		ssh "$@"
	fi
}

prep() {
	docker run --rm --user root -v "${XYLEM_VOLUME:-xylem-work}":/work:ro -v "$repo":/src:ro -v "$work":/out \
		xylem-builder python3 -I /src/scripts/push-prep.py "$@"
}

device() {
	ssh_ "XYLEM_PUSH_DEVICE_WORK='$device_work' sh '$device_work/device.sh' $*"
}

# The unit's half goes over at the first use, and is taken off again when this
# ends, however it ends
upload_device() {
	trap cleanup_device EXIT
	ssh_ "umask 077; mkdir -p '$device_work' && cat > '$device_work/device.sh'" \
		< "$repo/scripts/push-device.sh"
}

cleanup_device() {
	ssh_ "cd '$device_work' 2>/dev/null || exit 0; rm -f device.sh state.files state.modes; \
		rmdir boot root 2>/dev/null || :; cd /; rmdir '$device_work' 2>/dev/null || :" || true
}

reboot_and_wait() {
	old=$(ssh_ 'cat /proc/sys/kernel/random/boot_id')
	ssh_ 'reboot' > /dev/null 2>&1 || true
	start=$(date +%s)
	while :; do
		sleep 1
		new=$(ssh_ 'cat /proc/sys/kernel/random/boot_id' 2> /dev/null) || new=
		[ -n "$new" ] && [ "$new" != "$old" ] && return 0
		[ $(($(date +%s) - start)) -gt 90 ] && return 1
	done
}

# What the unit runs, from its /etc/os-release: name, version, commit, board
image() {
	ssh_ '. /etc/os-release 2>/dev/null; echo "$NAME $VERSION_ID $BUILD_ID $VARIANT_ID"'
}

mkdir -p "$work"
for f in new.manifest new.paths new.files new.dtb new.kernel old.files device.state bundle.tar plan.summary; do
	rm -f "$work/$f"
done

if [ $clean = 1 ]; then
	upload_device
	device clean-try
	exit 0
fi
if [ $confirm = 1 ]; then
	ssh_ 'grep -q "xylem.try=1" /proc/cmdline' || {
		echo "push: the unit isn't running a trial kernel (no xylem.try=1); nothing to keep" >&2
		exit 1
	}
	prep manifest "$output" /out
	upload_device
	device confirm "$(cat "$work/new.dtb")"
	exit 0
fi

echo "push: reading the build ($board)"
prep manifest "$output" /out

# A release is never pushed. Both variants come from one build folder, so the
# last `make` decides which this is: a development build's root has
# root/.ssh/authorized_keys and etc/init.d/S50dropbear, a release has neither
# (buildroot/common/post-build.sh).
lacks=
for f in root/.ssh/authorized_keys etc/init.d/S50dropbear; do
	grep -q "^f $f " "$work/new.manifest" || lacks="$lacks $f"
done
if [ -n "$lacks" ]; then
	echo "push: the build in $output is a release, not a development build: its root lacks$lacks." >&2
	echo "      A development build has root/.ssh/authorized_keys and etc/init.d/S50dropbear, a release" >&2
	echo "      has neither, and a release's root on the unit would cut off SSH. Nothing sent." >&2
	echo "      Build a development image first: make BOARD=$board DEV=1" >&2
	exit 1
fi

echo "push: reading the unit ($host)"
# One board's build onto another's unit would go through file by file, and
# leave it unbootable. The unit's /etc/os-release names its board
# (VARIANT_ID, buildroot/common/post-build.sh); an image from before that
# has none, and goes through with a word.
unit_board=$(ssh_ '. /etc/os-release 2>/dev/null; echo "${VARIANT_ID:-}"')
if [ -z "$unit_board" ]; then
	echo "push: the unit's /etc/os-release names no board (an older image); taking it for $board"
elif [ "$unit_board" != "$board" ]; then
	echo "push: the unit is a $unit_board, and this is a $board build; nothing sent" >&2
	exit 1
fi
upload_device
dtb=$(cat "$work/new.dtb")
ssh_ 'cat /etc/xylem/files 2> /dev/null || true' > "$work/old.files"
[ -s "$work/old.files" ] || echo "push: the unit has no /etc/xylem/files (its image was built without one): nothing will be removed"
device state "$dtb" < "$work/new.paths" > "$work/device.state"

# shellcheck disable=SC2086
if ! prep plan "$output" /out $allow $userspace; then
	exit 1
fi
. "$work/plan.summary"
[ $plan -eq 0 ] || exit 0
if [ "$changed" = 0 ] && [ "$removed" = 0 ] && [ "$mkdirs" = 0 ] && [ -z "$boot" ]; then
	echo "push: the unit already has this build"
	exit 0
fi

ssh_ "mount -o remount,rw / && rm -rf /.xylem-push && mkdir /.xylem-push && tar -x -f - -C /.xylem-push" < "$work/bundle.tar"
device apply
device boot
ssh_ 'rm -rf /.xylem-push'

if [ "$kernel" = 0 ]; then
	echo "push: done ($(image))"
	exit 0
fi
if [ $reboot = 0 ]; then
	echo "push: the new kernel is on trial at the next reboot; then run: $0 --confirm $board $host (to keep it)"
	exit 0
fi

want=$(cat "$work/new.kernel")
echo "push: rebooting into the trial kernel ($want)"
if ! reboot_and_wait; then
	echo "push: the unit didn't come back in 90 s. Press reset: it boots the old /Image." >&2
	echo "      Then: $0 --clean-try $board $host" >&2
	exit 1
fi
running=$(ssh_ 'uname -v')
if ssh_ 'grep -q "xylem.try=1" /proc/cmdline' && [ "$running" = "$want" ]; then
	upload_device
	device confirm "$dtb"
	echo "push: done ($(image))"
else
	echo "push: the unit came back on the old kernel ($running), not the trial ($want)." >&2
	echo "      The trial is still on the card, marked tried. Drop it: $0 --clean-try $board $host" >&2
	exit 1
fi
