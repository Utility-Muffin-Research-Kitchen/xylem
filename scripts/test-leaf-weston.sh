#!/bin/sh
# Tests what /etc/init.d/leaf starts Weston with, from the source tree, in a
# busybox container: each board's own file (XYLEM_DIRECT_SCANOUT), no board
# file, and a WESTON_FORCE_RENDERER or an XYLEM_DIRECT_SCANOUT left in the
# environment. xylem-weston is a stand-in that writes down whether
# WESTON_FORCE_RENDERER is set.
#
#   scripts/test-leaf-weston.sh
set -u

if [ "${1:-}" != --inside ]; then
	cd "$(dirname "$0")/.."
	exec docker run --rm -v "$PWD":/src:ro busybox:1.37.0 \
		sh "/src/scripts/${0##*/}" --inside
fi

T=/tmp/t
mkdir -p $T /etc/init.d /etc/xylem /usr/bin /run/xylem/leaf
cp /src/buildroot/common/leaf-overlay/etc/init.d/leaf /etc/init.d/leaf
chmod 755 /etc/init.d/leaf
echo "#!/bin/sh
echo \"\${WESTON_FORCE_RENDERER-unset}\" > $T/got" > /usr/bin/xylem-weston
chmod 755 /usr/bin/xylem-weston
# A Weston for weston-restart to stop: it only replaces one that runs
printf '#!/bin/sh\nsleep 60\n' > $T/weston
chmod 755 $T/weston
: > /dev/kmsg

pass=0 fail=0
check() {
	if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "  ok   $1"; else fail=$((fail + 1)); echo "  FAIL $1: $2, not $3"; fi
}
# started [VAR=VALUE]: what Weston is started with
started() {
	rm -f $T/got
	: > /run/xylem/leaf/weston-started
	$T/weston > /dev/null 2>&1 &
	usleep 200000
	env "$@" /etc/init.d/leaf weston-restart > /dev/null 2>&1 &
	r=$!
	i=0
	while [ ! -s $T/got ] && [ $i -lt 80 ]; do usleep 100000; i=$((i + 1)); done
	kill $r 2> /dev/null
	cat $T/got 2> /dev/null || echo nothing
}

cp /src/buildroot/board/mlp1/rootfs-overlay/etc/xylem/board /etc/xylem/board
check "MLP1: every window painted" "$(started A=1)" 1
check "MLP1, with XYLEM_DIRECT_SCANOUT left in the environment" "$(started XYLEM_DIRECT_SCANOUT=1)" 1
cp /src/buildroot/board/rgdsplus/rootfs-overlay/etc/xylem/board /etc/xylem/board
check "RG DS Plus: windows may go to a panel" "$(started A=1)" unset
check "RG DS Plus, with the variable left in the environment" "$(started WESTON_FORCE_RENDERER=1)" unset
echo XYLEM_DIRECT_SCANOUT=0 >> /etc/xylem/board
check "a board that says 0" "$(started A=1)" 1
rm /etc/xylem/board
check "no board file" "$(started A=1)" 1

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
