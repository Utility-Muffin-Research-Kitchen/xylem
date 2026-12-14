#!/bin/sh
# scripts/test-pm-floor.sh: verifies the PortMaster floor and 32-bit library
# root in the built root filesystem, plus pm-floor's private mount namespaces
# and read-only card handling in a privileged container.
#
#   make VERSION=0.2 && scripts/test-pm-floor.sh   (BOARD=, VOLUME= as for make)
set -eu

BOARD=${BOARD:-rgdsplus}
VOLUME=${VOLUME:-xylem-work}
BUILDER=${BUILDER:-xylem-builder}
ROOTFS=${ROOTFS:-/work/output-$BOARD/images/rootfs.ext2}
TEST_IMAGE=${TEST_IMAGE:-xylem-pm-floor-test-$BOARD-$$}

if [ "${1:-}" != --in-container ]; then
	here=$(cd "$(dirname "$0")/.." && pwd)
	cleanup() {
		docker rmi -f "$TEST_IMAGE" > /dev/null 2>&1 || :
	}
	trap cleanup EXIT INT TERM
	docker run --rm --privileged --user root -v "$VOLUME":/work:ro "$BUILDER" sh -c "
		set -e; mkdir -p /mnt/r; mount -o loop,ro $ROOTFS /mnt/r
		tar -C /mnt/r -c .; umount /mnt/r" | docker import - "$TEST_IMAGE" > /dev/null
	status=0
	docker run --rm --privileged --tmpfs /tmp:rw,exec,size=128m -v "$here/scripts:/t:ro" "$TEST_IMAGE" \
		/bin/sh /t/test-pm-floor.sh --in-container || status=$?
	exit $status
fi

set +e
pass=0 fail=0
ok() { pass=$((pass + 1)); echo "ok   $*"; }
bad() { fail=$((fail + 1)); echo "FAIL $*"; }
check() { d=$1; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }

# ── Rootfs contents ─────────────────────────────────────────────────────
. /etc/xylem/board 2> /dev/null || XYLEM_BOARD=
check "/etc/xylem/board sets XYLEM_BOARD" [ -n "$XYLEM_BOARD" ]
check "pm-floor, systemctl, retroarch installed (no boot-time S15devfd)" \
	sh -c '[ -x /usr/bin/pm-floor ] && [ -x /usr/bin/systemctl ] && [ -x /usr/bin/retroarch ] && [ ! -e /etc/init.d/S15devfd ]'
check "pm-floor start creates /dev/fd and std stream links" \
	sh -c 'rm -f /dev/fd /dev/stdin /dev/stdout /dev/stderr && /usr/bin/pm-floor start >/dev/null 2>&1; [ -L /dev/fd ] && [ -L /dev/stdin ] && [ -L /dev/stdout ] && [ -L /dev/stderr ]'
check "GNU PATH in profile.d and env keeps BusyBox /bin/sh" \
	sh -c '. /usr/share/portmaster-floor/env && [ "${PATH%%:*}" = /usr/gnu/bin ] && tar --version | grep -q "GNU tar" && stat --version | grep -q "GNU coreutils" && [ -L /bin/sh ]'
check "systemctl stub answers 4 for queries and 0 for actions" \
	sh -c '/usr/bin/systemctl status foo; s=$?; /usr/bin/systemctl is-active foo; a=$?; /usr/bin/systemctl restart foo; r=$?; [ "$s" = 4 ] && [ "$a" = 4 ] && [ "$r" = 0 ]'
check "FFmpeg 4 and FLAC 8 compat libraries installed" \
	sh -c 'for f in libavcodec.so.58 libavformat.so.58 libavutil.so.56 libswresample.so.3 libswscale.so.5 libFLAC.so.8; do [ -f "/usr/lib/$f" ] || exit 1; done'
check "OpenMP runtime (libgomp.so.1) installed" \
	sh -c '[ -f /usr/lib/libgomp.so.1 ] || [ -f /lib/libgomp.so.1 ]'
check "no mod_Leaf.txt shipped on the OS root" \
	sh -c '[ ! -e /usr/share/portmaster-floor/mod_Leaf.txt ] && [ -z "$(find / -xdev -name mod_Leaf.txt 2>/dev/null)" ]'
check "32-bit loader and box86 installed" \
	sh -c '[ -L /lib/ld-linux-armhf.so.3 ] && [ -e /lib/ld-linux-armhf.so.3 ] && [ -x /usr/bin/box86 ]'
check "32-bit Mali blob and wrappers under /usr/lib32/mali, no Mesa leftovers" \
	sh -c '[ -f /usr/lib32/mali/libmali.so.1 ] && [ ! -L /usr/lib32/mali/libmali.so.1 ] && [ -f /usr/lib32/mali/libmali-hook.so.1 ] && for l in libEGL.so.1 libGLESv1_CM.so.1 libGLESv2.so.2 libgbm.so.1; do [ -f "/usr/lib32/mali/$l" ] && [ -L "/usr/lib32/$l" ] || exit 1; done && [ ! -e /usr/lib32/dri ] && [ ! -e /usr/lib32/gbm ] && ! ls /usr/lib32/libgallium-* >/dev/null 2>&1'
check "BusyBox unshare and stat -c available" \
	sh -c 'unshare -m true && [ -n "$(/bin/busybox stat -c %d:%i /)" ]'

# ── pm-floor mount namespace and second-card tests ──────────────────────
mkdir -p /roms/ports /opt/tools /mnt/sdcard /run /data
mount -t tmpfs leaf /mnt/sdcard
mount -t tmpfs run /run
mkdir -p /mnt/sdcard/Roms/PORTS/game1 "/mnt/sdcard/.userdata/$XYLEM_BOARD/portmaster/PortMaster"
echo leaf > /mnt/sdcard/Roms/PORTS/game1/id
touch "/mnt/sdcard/.userdata/$XYLEM_BOARD/portmaster/PortMaster/control.txt"

card() { # $1 = rw|ro, $2 = with ports on the card (yes|no)
	umount /roms 2>/dev/null || true
	mount -t tmpfs card /roms
	mkdir -p /roms/Roms/GBA
	echo save > /roms/notes.txt
	[ "$2" = yes ] && mkdir -p /roms/Roms/PORTS/game2 && echo card > /roms/Roms/PORTS/game2/id
	[ "$1" = ro ] && mount -o remount,ro /roms
	true
}

# 1. global namespace: /opt/tools only, nothing on the card
card rw no
out=$(pm-floor start 2>&1); rc=$?
check "global: exit 0 ($out)" [ "$rc" = 0 ]
check "global: /opt/tools bound from $XYLEM_BOARD userdata" \
	sh -c 'grep -q " /opt/tools " /proc/mounts && [ -f /opt/tools/PortMaster/control.txt ] && [ ! -e /opt/tools/PortMaster/mod_Leaf.txt ]'
check "global: /roms/ports not bound and nothing made on the card" \
	sh -c '! grep -q " /roms/ports " /proc/mounts && [ ! -e /roms/ports ]'
umount /opt/tools

# 2. private namespace, rw card without ports, ports on LEAF
card rw no
inside=$(unshare -m --propagation private sh -c 'pm-floor start >/dev/null 2>&1; echo rc=$?; cat /roms/ports/game1/id; cat /roms/notes.txt; ls /roms/Roms; echo x > /roms/notes.txt && cat /roms/notes.txt')
check "private rw: exit 0, LEAF ports on /roms/ports, card folders visible" \
	sh -c 'printf "%s\n" "$1" | grep -q "rc=0" && printf "%s\n" "$1" | grep -qx leaf && printf "%s\n" "$1" | grep -qx GBA' -- "$inside"
check "private rw: card write through, nothing made on card, no mounts leaked" \
	sh -c '[ "$(cat /roms/notes.txt)" = x ] && [ ! -e /roms/ports ] && ! grep -q " /roms/ports \| /opt/tools " /proc/mounts'

# 3. private namespace, read-only card without ports
card ro no
inside=$(unshare -m --propagation private sh -c 'pm-floor start 2>&1; echo rc=$?; cat /roms/ports/game1/id')
check "private ro: exit 0 and LEAF ports on /roms/ports" \
	sh -c 'printf "%s\n" "$1" | grep -q "rc=0" && printf "%s\n" "$1" | grep -qx leaf' -- "$inside"

# 4. private namespace, ports on the card
card rw yes
inside=$(unshare -m --propagation private sh -c 'pm-floor start /roms/Roms/PORTS >/dev/null 2>&1; echo rc=$?; cat /roms/ports/game2/id')
check "private card ports: bound" \
	sh -c 'printf "%s\n" "$1" | grep -qx card' -- "$inside"

# 5. private namespace, ports folder missing on a read-only card
card ro no
inside=$(unshare -m --propagation private sh -c 'pm-floor start /roms/Roms/PORTS 2>&1; echo rc=$?; grep -c " /roms/ports " /proc/mounts')
check "private ro missing: exit 0 and explains why" \
	sh -c 'printf "%s\n" "$1" | grep -q "rc=0" && printf "%s\n" "$1" | grep -q "can'\''t be made"' -- "$inside"

echo "== $pass passed, $fail failed"
[ "$fail" -eq 0 ]
