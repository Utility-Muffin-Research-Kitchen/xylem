#!/bin/sh
# Tests the two-screen setting from the source tree, in a busybox container
# with /data and the LEAF drive as tmpfs mounts: /usr/sbin/xylem-display's
# screens, info, weston-ini and restart, what xylem-weston starts and does when
# two screens don't start, and the setup file's screens= line
# (/usr/sbin/xylem-setup). A stand-in for the hook (/etc/xylem/weston-restart)
# answers as a frontend's start would (0, 3 or 1) and notes each call. From
# Green Genes' gg-test-screens.sh.
#
#   scripts/test-screens.sh
#
# Twice: as an MLP1 (its board file, weston.ini and rate table, no two-panel
# files), where nothing may change, so what the script of BEFORE (a commit,
# d8652f8 by default: main with HDMI, without two screens) answers and writes is
# compared with this one's: rates, rate, info, hdmi, weston-ini's file rate by
# rate, and `rate HZ` whatever the hook answers; and as an RG DS Plus (its board
# file and two configurations, a stand-in for the shell module).
#
# What Weston does with two panels is seen on a unit.
set -u
BEFORE=${BEFORE:-d8652f8}

if [ "${1:-}" != --inside ]; then
	cd "$(dirname "$0")/.."
	mkdir -p out/test-screens
	git show "$BEFORE:buildroot/common/rootfs-overlay/usr/sbin/xylem-display" > out/test-screens/xylem-display.before || exit 1
	# Privileged only so the test can unmount /data and mount it again
	exec docker run --rm --privileged --tmpfs /data --tmpfs /mnt/sdcard -v "$PWD":/src:ro busybox:1.37.0 \
		sh "/src/scripts/${0##*/}" --inside
fi
# It writes over /usr/sbin and empties the choices on /data: never on a unit
[ -e /.dockerenv ] || { echo "test-screens: --inside is for its own container" >&2; exit 2; }

B=/src/buildroot
cp $B/common/rootfs-overlay/usr/sbin/xylem-display $B/common/rootfs-overlay/usr/sbin/xylem-setup /usr/sbin/
cp /src/out/test-screens/xylem-display.before /usr/sbin/xylem-display-before
printf '#!/bin/sh\nexit 0\n' > /usr/sbin/xylem-ssh
chmod 755 /usr/sbin/xylem-display /usr/sbin/xylem-display-before /usr/sbin/xylem-setup /usr/sbin/xylem-ssh
: > /dev/kmsg
mkdir -p /etc/xylem /run/xylem /usr/lib/weston
CARD=/mnt/sdcard
HOOK=/etc/xylem/weston-restart
MODULE=/usr/lib/weston/xylem-outputs.so
pass=0 fail=0
check() {
	if eval "$2"; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1"; fi
}
# Another board: its files, the choices and what ran, all gone
forget() {
	rm -f /etc/xylem/board /etc/xylem/weston.ini /etc/xylem/weston-two-screens.ini /etc/xylem/display-rates /etc/xylem/weston-restart
	rm -f /usr/lib/weston/xylem-outputs.so /usr/lib/weston/kiosk-two-panels-shell.so
	rm -f /data/xylem/display/rate /data/xylem/display/screens /data/xylem/display/hdmi
	rm -f /run/xylem/weston.ini /run/xylem/weston-shell /run/xylem/display-screens /run/xylem/display-rate
	rm -rf /run/xylem/display
	rm -f /mnt/sdcard/xylem.log /mnt/sdcard/xylem-setup.txt
}
# The shell Weston's start would load: its own lines, from xylem-weston
shell_line() {
	sed -n '/^shell=kiosk-shell.so$/,${p;/weston-shell$/q;}' $B/package/xylem-tools/src/xylem-weston > /tmp/shell.sh
	( . /tmp/shell.sh; echo "$shell" )
}
# The hook, standing in: answers $1. With 0 Weston has started again, so its
# configuration was written by the script in $XD, as xylem-weston does; with
# 0x it came back without that (another rate than asked); 3 is no Weston of the
# frontend's start, 1 one that didn't come back. "" is an image without a hook.
hook() {
	rm -f /etc/xylem/weston-restart /tmp/hook.calls
	[ -n "$1" ] || return 0
	{
		echo '#!/bin/sh'
		echo 'echo restart >> /tmp/hook.calls'
		[ "$1" != 0 ] || echo '"${XD:-/usr/sbin/xylem-display}" weston-ini > /dev/null'
		echo "exit ${1%x}"
	} > $HOOK
	chmod 755 $HOOK
}
# `rate HZ` by one script: its exit, what it said, the rate kept and the one
# running after, and how often it asked for Weston again
try_rate() {
	rm -f /tmp/hook.calls /run/xylem/display-rate /data/xylem/display/rate
	XD=/usr/sbin/$1 $1 rate "$2" > /tmp/out 2> /tmp/err
	echo "exit $?"
	cat /tmp/out /tmp/err
	echo "kept: $(cat /data/xylem/display/rate 2> /dev/null), running: $(cat /run/xylem/display-rate 2> /dev/null)"
	echo "asked: $(cat /tmp/hook.calls 2> /dev/null | tr '\n' ';')"
}
# What weston-ini makes of a board's file when the image has xylem-outputs.so
with_module() { awk '{ print } $0 == "[core]" { print "modules=xylem-outputs.so" }' "$1"; }

echo "== 1. an MLP1: one panel, a rate table, nothing of two screens"
M=$B/board/mlp1/rootfs-overlay/etc/xylem
cp $M/board $M/weston.ini $M/display-rates /etc/xylem/
check "no two-panel files in the board's overlay or the common one, nor the package in its config" \
	'[ ! -e $M/weston-two-screens.ini ] && [ ! -e $B/common/rootfs-overlay/etc/xylem/weston-two-screens.ini ] && ! grep -rq KIOSK_TWO_PANELS $B/board/mlp1 $B/common'
check "screens is 1" '[ "$(xylem-display screens)" = 1 ]'
xylem-display screens 2 2> /tmp/err; rc=$?
check "screens 2 is refused" '[ $rc = 1 ] && grep -q "one screen to use" /tmp/err'
xylem-display screens 1; rc=$?
check "screens 1 is taken, and nothing kept" '[ $rc = 0 ] && [ ! -e /data/xylem/display/screens ]'
check "info has no screens lines" '! xylem-display info | grep -q screens'
for choice in "" off both tv; do
	[ -z "$choice" ] || xylem-display hdmi $choice
	check "info with HDMI ${choice:-not chosen}: the one before, HDMI's lines in it" \
		'[ "$(xylem-display info)" = "$(xylem-display-before info)" ] && xylem-display info | grep -qx "hdmi=${choice:-tv}" && [ "$(xylem-display hdmi)" = "$(xylem-display-before hdmi)" ]'
done
for module in "" yes; do
	[ -z "$module" ] || : > $MODULE
	for hz in "" 60 100 120 75; do
		mkdir -p /data/xylem/display
		rm -f /data/xylem/display/rate /run/xylem/display-rate
		[ -z "$hz" ] || echo "$hz" > /data/xylem/display/rate
		at="at ${hz:-no choice}${module:+, with xylem-outputs.so}"
		check "rates and rate $at: as before" \
			'[ "$(xylem-display rates)" = "$(xylem-display-before rates)" ] && [ "$(xylem-display rate)" = "$(xylem-display-before rate)" ] && [ -n "$(xylem-display rate)" ]'
		xylem-display-before weston-ini > /dev/null; cp /run/xylem/weston.ini /tmp/ini.before; cp /run/xylem/display-rate /tmp/rate.before
		rm -f /run/xylem/weston.ini /run/xylem/display-rate
		p=$(xylem-display weston-ini)
		check "weston-ini $at: the same file and rate as before" \
			'[ "$p" = /run/xylem/weston.ini ] && cmp -s /run/xylem/weston.ini /tmp/ini.before && cmp -s /run/xylem/display-rate /tmp/rate.before'
	done
done
check "nothing of two screens in /run" '[ ! -e /run/xylem/weston-shell ] && [ ! -e /run/xylem/display-screens ]'
check "Weston's start takes the kiosk shell" '[ "$(shell_line)" = kiosk-shell.so ]'
# Choosing a rate, whatever the hook answers: a rate offered, one that isn't,
# and one that isn't a number
for answer in "" 3 0 0x 1; do
	hook "$answer"
	for hz in 100 75 fast; do
		before=$(try_rate xylem-display-before $hz)
		now=$(try_rate xylem-display $hz)
		check "rate $hz, the hook ${answer:-not there}: as before ($(echo "$before" | head -n 1))" '[ "$now" = "$before" ]'
	done
done
hook 0
xylem-display rate 120 > /dev/null 2>&1
check "rate 120 restarts Weston once, at 120" \
	'[ "$(cat /tmp/hook.calls)" = restart ] && [ "$(cat /run/xylem/display-rate)" = 120 ]'
hook 0x
xylem-display restart; rc=$?
check "restart is there too: Weston again, once" '[ $rc = 0 ] && [ "$(cat /tmp/hook.calls)" = restart ]'
hook ""
printf 'screens=2\n' > $CARD/xylem-setup.txt
xylem-setup boot
check "the setup file's screens= is an unknown key there" \
	'[ ! -e /data/xylem/display/screens ] && ! grep -q screens $CARD/xylem.log 2> /dev/null && [ ! -e $CARD/xylem-setup.txt ]'
forget

echo "== 2. an RG DS Plus: two panels, no rate table"
D=$B/board/rgdsplus
cp $D/rootfs-overlay/etc/xylem/board $D/rootfs-overlay/etc/xylem/weston.ini $D/rootfs-overlay/etc/xylem/weston-two-screens.ini /etc/xylem/
check "without the shell module there is one screen" \
	'[ "$(xylem-display screens)" = 1 ] && ! xylem-display info | grep -q screens && ! xylem-display screens 2 2> /dev/null'
: > /usr/lib/weston/kiosk-two-panels-shell.so
check "the package is in the board's config" 'grep -qx BR2_PACKAGE_WESTON_KIOSK_TWO_PANELS_XYLEM=y $D/rgdsplus.config'
check "the touchscreen is the bottom panel's" 'grep -q "Goodix.*WL_OUTPUT}=\"DSI-1\"" $D/rootfs-overlay/etc/udev/rules.d/90-xylem-touch.rules'
check "Leaf's second-screen window: on the bottom panel, never focused" \
	'[ "$(sed -n "/^name=DSI-1$/{n;p;}" /etc/xylem/weston-two-screens.ini)" = app-ids=jawaka-second-screen ] && grep -qx passive-app-ids=jawaka-second-screen /etc/xylem/weston-two-screens.ini && ! grep -q jawaka-second-screen /etc/xylem/weston.ini'
check "everything else: on the board's top panel" \
	'[ "$(sed -n "s/^default-output=//p" /etc/xylem/weston-two-screens.ini)" = "$(sed -n "s/^XYLEM_TOP_CONNECTOR=//p" $D/rootfs-overlay/etc/xylem/board)" ]'
check "screens is 2 out of the box, with nothing kept" '[ "$(xylem-display screens)" = 2 ] && [ ! -e /data/xylem/display/screens ]'
check "info: screens=2, nothing running" 'xylem-display info | grep -qx screens=2 && xylem-display info | grep -qx screens-running='
check "info otherwise: the one before" '[ "$(xylem-display info | grep -v "^screens")" = "$(xylem-display-before info)" ]'
p=$(xylem-display weston-ini)
check "weston-ini out of the box: the two-panel file and shell, two screens running" \
	'cmp -s "$p" /etc/xylem/weston-two-screens.ini && [ "$(shell_line)" = kiosk-two-panels-shell.so ] && [ "$(cat /run/xylem/display-screens)" = 2 ]'
mkdir -p /data/xylem/display
for kept in "" 0 3 both; do
	echo "$kept" > /data/xylem/display/screens
	check "a kept \"$kept\" is no choice: 2" '[ "$(xylem-display screens)" = 2 ]'
done
printf 1 > /data/xylem/display/screens
check "a kept 1 without an end of line is one" '[ "$(xylem-display screens)" = 1 ]'
rm -f /data/xylem/display/screens
xylem-display screens 1; rc=$?
check "screens 1 is kept" '[ $rc = 0 ] && [ "$(cat /data/xylem/display/screens)" = 1 ] && [ "$(xylem-display screens)" = 1 ]'
check "Weston that runs keeps its two: screens-running=2" 'xylem-display info | grep -qx screens=1 && xylem-display info | grep -qx screens-running=2'
p=$(xylem-display weston-ini)
check "weston-ini: the top-only file" 'cmp -s "$p" /etc/xylem/weston.ini'
check "the kiosk shell, one screen running" '[ "$(shell_line)" = kiosk-shell.so ] && [ "$(cat /run/xylem/display-screens)" = 1 ]'
xylem-display screens 2; rc=$?
check "screens 2 is kept" '[ $rc = 0 ] && [ "$(cat /data/xylem/display/screens)" = 2 ] && [ "$(xylem-display screens)" = 2 ]'
check "Weston that runs keeps its one: screens-running=1" 'xylem-display info | grep -qx screens=2 && xylem-display info | grep -qx screens-running=1'
p=$(xylem-display weston-ini)
check "weston-ini: the two-panel file" 'cmp -s "$p" /etc/xylem/weston-two-screens.ini'
check "the two-panel shell, two screens running" \
	'[ "$(shell_line)" = kiosk-two-panels-shell.so ] && xylem-display info | grep -qx screens-running=2'
# Weston takes a shell's name as the file's only when it has "-shell.so" in it,
# and adds "-shell.so" to any other (frontend/main.c, wet_load_shell): the
# first name in Green Genes, kiosk-shell-two-panels.so, was never found
check "a name Weston loads as it is, and the one the package installs" \
	'case $(shell_line) in *-shell.so) grep -q "usr/lib/weston/$(shell_line)\$" $B/package/weston-kiosk-two-panels-xylem/weston-kiosk-two-panels-xylem.mk ;; *) false ;; esac'
check "and nothing else in /run" \
	'[ "$(ls /run/xylem | sort | tr "\n" " ")" = "display-screens weston-shell weston.ini " ]'
: > $MODULE
with_module /etc/xylem/weston-two-screens.ini > /tmp/two.ini
with_module /etc/xylem/weston.ini > /tmp/one.ini
p=$(xylem-display weston-ini)
check "with xylem-outputs.so the two-panel file loads it too, once" \
	'cmp -s "$p" /tmp/two.ini && [ "$(grep -c "^modules=xylem-outputs.so$" "$p")" = 1 ]'
xylem-display screens 3 2> /tmp/err; rc=$?
check "screens 3 is refused, 2 kept" '[ $rc = 1 ] && [ "$(xylem-display screens)" = 2 ]'
xylem-display screens 1
p=$(xylem-display weston-ini)
check "back to 1: the top-only file, the kiosk shell" 'cmp -s "$p" /tmp/one.ini && [ "$(shell_line)" = kiosk-shell.so ] && [ ! -e /run/xylem/weston-shell ]'
rm -f /usr/lib/weston/xylem-outputs.so

# Leaf's switch: the choice, then the display again (xylem-display restart)
hook ""
xylem-display restart 2> /tmp/err; rc=$?
check "restart with no hook: nothing to do, exit 0" '[ $rc = 0 ] && [ ! -s /tmp/err ]'
hook 3
xylem-display screens 2
xylem-display restart 2> /tmp/err; rc=$?
check "restart with no Weston of the frontend's: exit 0, the next one takes it" \
	'[ $rc = 0 ] && [ ! -s /tmp/err ] && [ "$(cat /tmp/hook.calls)" = restart ] && xylem-display info | grep -qx screens-running=1'
hook 0
xylem-display restart 2> /tmp/err; rc=$?
check "restart: Weston again, once, now with two" \
	'[ $rc = 0 ] && [ ! -s /tmp/err ] && [ "$(cat /tmp/hook.calls)" = restart ] && xylem-display info | grep -qx screens-running=2 && [ "$(shell_line)" = kiosk-two-panels-shell.so ]'
hook 0
xylem-display screens 1 && xylem-display restart; rc=$?
check "screens 1 and restart: back to one" '[ $rc = 0 ] && xylem-display info | grep -qx screens-running=1 && [ "$(shell_line)" = kiosk-shell.so ]'
hook 1
xylem-display restart 2> /tmp/err; rc=$?
check "restart when Weston doesn't come back: exit 1, and it says so" \
	'[ $rc = 1 ] && grep -qx "xylem-display: Weston didn.t come back" /tmp/err'
xylem-display bogus 2> /tmp/err; rc=$?
check "the usage names screens and restart" '[ $rc = 2 ] && grep -q "screens \[1|2\]|restart" /tmp/err'
hook ""
umount /data
xylem-display screens 1 2> /tmp/err; rc=$?
check "no data partition: refused" '[ $rc = 1 ] && grep -q "no data partition" /tmp/err'
check "and screens reads 2" '[ "$(xylem-display screens)" = 2 ]'
mount -t tmpfs none /data
check "/data mounted again for the rest" 'mountpoint -q /data'

echo "== 3. the setup file on an RG DS Plus"
rm -f /run/xylem/display-screens
xylem-display screens 1
printf 'screens = 2\r\n' > $CARD/xylem-setup.txt
xylem-setup boot
check "screens=2 kept, logged, the file gone" \
	'[ "$(xylem-display screens)" = 2 ] && grep -qx "setup: screens 2" $CARD/xylem.log && [ ! -e $CARD/xylem-setup.txt ]'
xylem-display weston-ini > /dev/null
printf 'screens=2\n' > $CARD/xylem-setup.txt
xylem-setup boot
check "again with the display up at 2: already" 'grep -qx "setup: screens 2 (already)" $CARD/xylem.log'
printf 'screens=1\n' > $CARD/xylem-setup.txt
xylem-setup boot
check "screens=1 with the display up at 2: from the next start" \
	'[ "$(xylem-display screens)" = 1 ] && grep -q "setup: screens 1 from the next start (the display is up with 2)" $CARD/xylem.log'
printf 'screens=both\n' > $CARD/xylem-setup.txt
xylem-setup boot
check "screens=both is skipped, 1 kept" '[ "$(xylem-display screens)" = 1 ] && grep -q "screens is 1 or 2, not \"both\"" $CARD/xylem.log'

echo "== 4. Weston's start, when two screens don't start"
# xylem-weston with stand-ins for what it runs: a weston that notes how it was
# called (its shell, and how many outputs its file leaves on), writes a line to
# its log, and ends as $WESTON_ENDS says for the two-panel shell (an exit
# status, "crash" for a SEGV of its own, or "stays" for one that runs until it
# is stopped), and with $KIOSK_ENDS (0 unless set) for the kiosk shell, which
# comes up (its socket is there) unless that is an error. It says
# a line on stderr, then adds one to its log, as Weston does; what xylem-weston
# and its programs say goes to that same log, as Leaf's start has it, unless
# $OUT names another file.
mkdir -p /tmp/bin /tmp/other
for t in xylem-frame udevd udevadm; do printf '#!/bin/sh\nexit 0\n' > /tmp/bin/$t; done
printf '#!/bin/sh\n[ "$1" != now ] || echo mali\n' > /tmp/bin/xylem-gpu
# It says on stdout what it marked, as the real one does
printf '#!/bin/sh\necho "mark $1"\n' > /tmp/bin/xylem-mark
# The socket of a Weston that comes up: busybox makes one only as syslogd's
syslogd -n -O /dev/null &
syslogd=$!
n=0
while [ ! -S /dev/log ] && [ $n -lt 50 ]; do usleep 100000; n=$((n + 1)); done
cp -a /dev/log /tmp/socket
kill $syslogd
printf '#!/bin/sh\necho "$*" >> /tmp/modprobe.calls\n' > /tmp/bin/modprobe
cat > /tmp/bin/weston << 'WESTON'
#!/bin/sh
for a in "$@"; do case $a in --shell=*) shell=${a#--shell=} ;; --config=*) config=${a#--config=} ;; --log=*) log=${a#--log=} ;; esac; done
echo "$shell $(($(grep -c "^name=" "$config") - $(grep -c "^mode=off" "$config"))) output(s)" >> /tmp/weston.calls
echo "$shell says" >&2
echo "log of $shell" >> "$log"
if [ "$shell" = kiosk-shell.so ]; then
	[ ! -e /tmp/fork.runs ] || echo "the last one's fork has the display" >> /tmp/weston.calls
	[ "${KIOSK_ENDS:-0}" != 0 ] || { cp -a /tmp/socket /run/xylem/xdg/wayland-1; sleep 0.2; }
	exit "${KIOSK_ENDS:-0}"
fi
case $WESTON_ENDS in
stays) trap 'exit 0' TERM; echo $$ > /tmp/weston.pid; sleep 5 & wait ;;
crash) kill -SEGV $$ ;;
fails-late) usleep 300000; exit 1 ;;
hangs) trap '' TERM; sleep 9 & while :; do wait; usleep 100000; done ;;
crash-forked) /tmp/other/fork/weston & usleep 100000; kill -SEGV $$ ;;
comes-up) cp -a /tmp/socket /run/xylem/xdg/wayland-1; exit 1 ;;
crashes-at-stop) trap 'kill -SEGV $$' TERM; cp -a /tmp/socket /run/xylem/xdg/wayland-1; sleep 20 & wait ;;
*) exit "$WESTON_ENDS" ;;
esac
WESTON
chmod 755 /tmp/bin/*
start_weston() {
	rm -f /tmp/weston.calls /tmp/weston.pid /tmp/modprobe.calls /run/xylem/weston-two-screens.log /run/xylem/xdg/wayland-1
	[ -z "${SOCKET:-}" ] || cp -a /tmp/socket /run/xylem/xdg/wayland-1
	WESTON_ENDS=$1 KIOSK_ENDS=${2:-0} PATH=/tmp/bin:$PATH sh ${XW:-$B/package/xylem-tools/src/xylem-weston} > "${OUT:-/run/xylem/weston.log}" 2>&1
	sleep 0.3 # the late modules' subshell
}
TWO="kiosk-two-panels-shell.so 2 output(s)"
ONE="kiosk-shell.so 1 output(s)"
for ends in 1 crash; do
	# With nothing chosen, as a new unit is, and with two chosen
	if [ $ends = 1 ]; then rm -f /data/xylem/display/screens; else xylem-display screens 2; fi
	start_weston $ends
	check "two screens that end by themselves ($ends): started again on one" \
		'[ "$(cat /tmp/weston.calls)" = "$TWO
$ONE" ]'
	check "and one is the choice kept, so the next start has a picture" \
		'[ "$(cat /data/xylem/display/screens)" = 1 ] && [ "$(xylem-display screens)" = 1 ] && [ "$(cat /run/xylem/display-screens)" = 1 ] && [ ! -e /run/xylem/weston-shell ]'
	check "and the failed start's log is kept beside the new one, nothing of one in the other" \
		'[ "$(cat /run/xylem/weston-two-screens.log)" = "mark udev-settled
mark mali-loaded
kiosk-two-panels-shell.so says
log of kiosk-two-panels-shell.so" ] && [ "$(cat /run/xylem/weston.log)" = "kiosk-shell.so says
log of kiosk-shell.so
mark weston-ready
mark late-modules" ]'
	check "and the late modules are loaded once" '[ "$(wc -l < /tmp/modprobe.calls)" = 1 ]'
done
# The choice can't be put back when /data is read-only or full: one screen all
# the same, and the choice stays two, to be tried again at the next start
for data in ro size=4k; do
	umount /data
	mount -t tmpfs -o size=1m none /data
	xylem-display screens 2
	mount -o remount,$data /data
	start_weston 1
	check "two screens that end by themselves, /data $data: one screen all the same" \
		'[ "$(cat /tmp/weston.calls)" = "$TWO
$ONE" ] && [ "$(cat /run/xylem/display-screens)" = 1 ] && [ ! -e /run/xylem/weston-shell ]'
	check "and the choice couldn't be put back" '[ "$(xylem-display screens)" = 2 ]'
done
umount /data
mount -t tmpfs none /data
xylem-display screens 2
OUT=/tmp/weston.out start_weston 1
check "started by hand, its messages stay where they went" 'grep -qx "kiosk-two-panels-shell.so says" /tmp/weston.out && grep -qx "kiosk-shell.so says" /tmp/weston.out'
# One that makes its socket and ends at once was never ready
xylem-display screens 2
start_weston comes-up
check "two screens that end right after their socket is there: not marked ready, then one" \
	'[ "$(cat /tmp/weston.calls)" = "$TWO
$ONE" ] && ! grep -q weston-ready /run/xylem/weston-two-screens.log && grep -q weston-ready /run/xylem/weston.log && [ "$(xylem-display screens)" = 1 ] && [ ! -e /run/xylem/display-screens.new ]'
# The GPU driver forks Weston, and the fork outlives a crash for a moment: it is
# no other Weston, but it has the display until it's gone
mkdir -p /tmp/other/fork
printf '#!/bin/sh\n: > /tmp/fork.runs\nsleep 0.5\nrm /tmp/fork.runs\n' > /tmp/other/fork/weston
chmod 755 /tmp/other/fork/weston
xylem-display screens 2
start_weston crash-forked
check "a crash whose fork outlives it: one screen once the fork is gone" \
	'[ "$(cat /tmp/weston.calls)" = "$TWO
$ONE" ] && [ "$(xylem-display screens)" = 1 ]'
# A socket left by a Weston that crashed is nobody's: this one isn't ready by it
xylem-display screens 2
SOCKET=dead start_weston fails-late
check "a dead Weston's socket: this one isn't marked ready by it" \
	'[ "$(cat /tmp/weston.calls)" = "$TWO
$ONE" ] && ! grep -q "weston-ready\|late-modules" /run/xylem/weston-two-screens.log && grep -q weston-ready /run/xylem/weston.log'
# One that hangs without a socket (20 s, one second here)
sed 's/\$i -lt 400/$i -lt 20/' $B/package/xylem-tools/src/xylem-weston > /tmp/xylem-weston.short
xylem-display screens 2
XW=/tmp/xylem-weston.short start_weston hangs &
hangs=$!
n=0
while kill -0 $hangs 2> /dev/null && [ $n -lt 70 ]; do usleep 100000; n=$((n + 1)); done
check "two screens that hang without a socket: ended, then one" \
	'[ $n -lt 70 ] && [ "$(cat /tmp/weston.calls)" = "$TWO
$ONE" ] && [ "$(xylem-display screens)" = 1 ]'
[ $n -lt 70 ] || kill -9 $(pidof weston)
wait $hangs
# What stops Weston on one screen too isn't the second screen's doing
xylem-display screens 2
start_weston 1 1
check "two screens and one that end by themselves: two stays the choice" \
	'[ "$(cat /tmp/weston.calls)" = "$TWO
$ONE" ] && [ "$(xylem-display screens)" = 2 ]'
# A Weston that runs already has the display and the socket: by hand, over SSH
printf '#!/bin/sh\nsleep 20\n' > /tmp/other/weston
chmod 755 /tmp/other/weston
/tmp/other/weston &
other=$!
xylem-display screens 2
echo 1 > /run/xylem/display-screens
SOCKET=keep start_weston 1
check "another Weston runs: nothing started, its socket and its files stay, the choice kept" \
	'[ ! -e /tmp/weston.calls ] && [ -S /run/xylem/xdg/wayland-1 ] && [ "$(cat /run/xylem/display-screens)" = 1 ] && [ "$(xylem-display screens)" = 2 ]'
start_weston 1
check "and one that isn't up yet: no second try, the choice kept" \
	'[ "$(cat /tmp/weston.calls)" = "$TWO" ] && [ "$(xylem-display screens)" = 2 ]'
kill $other
xylem-display screens 2
for ends in 0 143 137; do
	start_weston $ends
	check "two screens stopped from outside ($ends): left stopped, the choice kept" \
		'[ "$(cat /tmp/weston.calls)" = "$TWO" ] && [ "$(xylem-display screens)" = 2 ]'
done
start_weston stays &
n=0
while [ ! -s /tmp/weston.pid ] && [ $n -lt 50 ]; do usleep 100000; n=$((n + 1)); done
kill "$(cat /tmp/weston.pid)"
wait
check "two screens that run until stopped: left stopped, the choice kept" \
	'[ "$(cat /tmp/weston.calls)" = "$TWO" ] && [ "$(xylem-display screens)" = 2 ]'
# Leaf stops Weston for a restart, and Weston crashes as it ends: that is no
# start that failed, so there is one new Weston, and two stays the choice
mkdir -p /etc/init.d
cp $B/common/leaf-overlay/etc/init.d/leaf /etc/init.d/leaf
cp $B/package/xylem-tools/src/xylem-weston /usr/bin/xylem-weston
chmod 755 /etc/init.d/leaf /usr/bin/xylem-weston
mkdir -p /run/xylem/leaf
: > /run/xylem/leaf/weston-started
xylem-display screens 2
leaf_weston() { WESTON_ENDS=crashes-at-stop PATH=/tmp/bin:$PATH "$@" > /dev/null 2>&1; }
rm -f /tmp/weston.calls /run/xylem/xdg/wayland-1
leaf_weston setsid xylem-weston &
n=0
while [ ! -S /run/xylem/xdg/wayland-1 ] && [ $n -lt 50 ]; do usleep 100000; n=$((n + 1)); done
usleep 300000
leaf_weston /etc/init.d/leaf weston-restart; rc=$?
check "Leaf restarts a Weston that crashes as it ends: started once, on two" \
	'[ $rc = 0 ] && sleep 1 && [ "$(cat /tmp/weston.calls)" = "$TWO
$TWO" ] && [ "$(xylem-display screens)" = 2 ]'
# Between two Westons there is only xylem-weston: a stop ends that as well, and
# a Leaf that starts then leaves it to start the next one
kill -9 $(pidof xylem-weston) $(pidof weston) 2> /dev/null
printf '#!/bin/sh\nsleep 0.6\n' > /tmp/bin/xylem-gpu
rm -f /tmp/weston.calls /run/xylem/xdg/wayland-1
leaf_weston setsid xylem-weston &
usleep 300000
leaf_weston /etc/init.d/leaf shutdown
sleep 2.5
check "Leaf's shutdown while Weston is about to start: none starts" '[ ! -e /tmp/weston.calls ]'
sed -n '/^compositor() {$/,/^}$/p' /etc/init.d/leaf > /tmp/compositor.sh
leaf_compositor() { ( RUN=/run/xylem/leaf; log() { :; }; weston_start() { echo start >> /tmp/starts; }; . /tmp/compositor.sh; compositor ); }
leaf_weston setsid xylem-weston &
usleep 300000
rm -f /tmp/starts
leaf_compositor
check "a Leaf that starts while Weston is about to: it waits for that one" '[ ! -e /tmp/starts ] && pidof weston > /dev/null'
kill -9 $(pidof xylem-weston) $(pidof weston) 2> /dev/null
usleep 200000
leaf_compositor
check "and with neither there, it starts one" '[ "$(cat /tmp/starts)" = start ]'
printf '#!/bin/sh\n[ "$1" != now ] || echo mali\n' > /tmp/bin/xylem-gpu
# What waits for the first frame to load the late modules is no xylem-weston:
# Leaf would wait for it before it starts Weston again
cp /tmp/other/weston /tmp/other/xylem-frame
/tmp/other/xylem-frame &
frame=$!
xylem-display screens 1
rm -f /run/xylem/xdg/wayland-1
KIOSK_ENDS=1 PATH=/tmp/bin:$PATH xylem-weston > /dev/null 2>&1
check "a Weston that ended before its first frame: no xylem-weston is left" \
	'! pidof xylem-weston > /dev/null && pidof late-modules > /dev/null'
kill $frame $(pidof late-modules)
xylem-display screens 1
start_weston 1 1
check "one screen on this board that ends with an error: one start" '[ "$(cat /tmp/weston.calls)" = "$ONE" ]'
# An MLP1: one shell, and an error there is nobody's to start again
forget
cp $M/board $M/weston.ini $M/display-rates /etc/xylem/
start_weston 1 1
check "an MLP1 whose Weston ends with an error: one start, as before" \
	'[ "$(cat /tmp/weston.calls)" = "kiosk-shell.so $(grep -c "^\[output\]" $M/weston.ini) output(s)" ]'

echo "== $pass passed, $fail failed"
[ "$fail" = 0 ]
