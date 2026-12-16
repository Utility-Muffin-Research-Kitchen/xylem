#!/bin/sh
# Tests the power button on /etc/init.d/leaf's two screens that say to turn
# the device off ("Leaf isn't installed", "LEAF needs repair") and when Leaf
# is turned off (leaf-off), from the source tree, in a busybox container: LEAF
# and /data as tmpfs mounts (none at the card's place for the repair screen,
# whose drive isn't mounted), and stand-ins for xylem-key (presses from a
# file), xylem-screen, poweroff, leaf-install and leaf-storage-repair.
#
#   scripts/test-leaf-screens.sh
set -u

if [ "${1:-}" != --inside ]; then
	cd "$(dirname "$0")/.."
	docker run --rm --tmpfs /data --tmpfs /mnt/sdcard -v "$PWD":/src:ro busybox:1.37.0 \
		sh "/src/scripts/${0##*/}" --inside mounted || exit 1
	exec docker run --rm --tmpfs /data -v "$PWD":/src:ro busybox:1.37.0 \
		sh "/src/scripts/${0##*/}" --inside repair
fi

T=/tmp/t
RUN=/run/xylem/leaf
mkdir -p $T /etc/init.d /usr/local/sbin /usr/sbin /run/xylem /mnt/sdcard
cp /src/buildroot/common/leaf-overlay/etc/init.d/leaf /etc/init.d/leaf
cp /src/buildroot/common/rootfs-overlay/etc/init.d/S99bootdone /etc/init.d/S99bootdone
chmod 755 /etc/init.d/leaf /etc/init.d/S99bootdone
# Stand-ins, ahead of busybox's in PATH. xylem-key press CODE waits until CODE
# is written to $T/press, ignoring other codes.
cat > /usr/local/sbin/xylem-key << EOF
#!/bin/sh
[ "\$1" = press ] && [ -n "\${2:-}" ] || exit 2
while :; do
	if [ -f $T/press ]; then
		got=0
		grep -qx "\$2" $T/press && got=1
		rm -f $T/press
		[ "\$got" = 1 ] && exit 0
	fi
	usleep 50000
done
EOF
echo "#!/bin/sh
echo \"\$*\" >> $T/screens" > /usr/local/sbin/xylem-screen
echo "#!/bin/sh
echo poweroff >> $T/poweroff" > /usr/local/sbin/poweroff
echo '#!/bin/sh' > /usr/local/sbin/xylem-mark
# Whether the key watcher still ran when the installer started
echo "#!/bin/sh
if ps | grep -q '[x]ylem-key press 116'; then echo running; else echo stopped; fi >> $T/install
exit 1" > /usr/sbin/leaf-install
echo '#!/bin/sh
[ "$1" = has-failed-hold ]' > /usr/sbin/leaf-storage-repair
chmod 755 /usr/local/sbin/* /usr/sbin/leaf-install /usr/sbin/leaf-storage-repair
# Not a kernel log here: a file, which leaf's log() rewrites a line at a time
: > /dev/kmsg

pass=0 fail=0
check() {
	if eval "$2"; then pass=$((pass + 1)); echo "  ok   $1"; else fail=$((fail + 1)); echo "  FAIL $1"; fi
}
# wait_for SECONDS TEST: true once TEST is, checked every 0.1 s
wait_for() {
	n=0
	until eval "$2"; do
		n=$((n + 1))
		[ "$n" -lt $(($1 * 10)) ] || return 1
		usleep 100000
	done
}
watchers() { ps | grep -c '[x]ylem-key press 116'; }
start() {
	rm -rf $RUN $T/screens $T/poweroff $T/install $T/press
	sh /etc/init.d/leaf run &
	LEAF=$!
}
finish() {
	kill $LEAF 2> /dev/null
	pkill -f 'xylem-key press 116' 2> /dev/null
	pkill -f 'sleep 60' 2> /dev/null
	wait 2> /dev/null
}
press() { echo "$1" > $T/press.tmp && mv $T/press.tmp $T/press; }
powered_off() { [ -s $T/poweroff ]; }

if [ "$2" = mounted ]; then
	echo "== no Leaf on the card: a press of the power button turns it off"
	start
	check "the screen" 'wait_for 5 "grep -q \"^Leaf isn.t installed\" $T/screens 2> /dev/null"'
	check "it says to press the power button" 'grep -q "Press the power button to turn the device off" $T/screens'
	check "not to hold it" '! grep -q "Hold the power button" $T/screens'
	check "a key watcher runs" 'wait_for 3 "[ \$(watchers) = 1 ]"'
	check "xylem.log says why" 'grep -q "Leaf isn.t on the card" /mnt/sdcard/xylem.log'
	sleep 5
	check "still one watcher after a few rounds" '[ $(watchers) = 1 ]'
	press 115
	sleep 3
	check "Volume Up does nothing" '! powered_off'
	press 116
	check "the power button turns it off" 'wait_for 3 powered_off'
	check "once" '[ $(wc -l < $T/poweroff) = 1 ]'
	check "the screen says so" 'grep -qx "Turning off" $T/screens'
	check "the kernel log says so" 'grep -q "power button on Leaf.s screen: turning off" /dev/kmsg'
	check "the watcher is stopped" 'wait_for 2 "[ \$(watchers) = 0 ]"'
	finish

	echo "== a Leaf zip copied while the screen shows: no watcher while it installs"
	start
	check "a key watcher runs" 'wait_for 5 "[ \$(watchers) = 1 ]"'
	: > /mnt/sdcard/Leaf-2026-12-09-xylem-mlp1.zip
	check "the installer ran" 'wait_for 5 "[ -s $T/install ]"'
	check "with the watcher stopped" '[ "$(head -1 $T/install)" = stopped ]'
	rm -f /mnt/sdcard/Leaf-*.zip
	check "the screen and its watcher back after a refused zip" 'wait_for 5 "[ \$(watchers) = 1 ]"'
	press 116
	check "the power button turns it off" 'wait_for 3 powered_off'
	finish

	echo "== usb-storage: no watcher, the power button left alone"
	mkdir -p /run/xylem && : > /run/xylem/usb-storage
	start
	sleep 3
	check "no key watcher" '[ $(watchers) = 0 ]'
	check "no screen of leaf's" '[ ! -s $T/screens ]'
	press 116
	sleep 3
	check "not turned off" '! powered_off'
	finish
	rm -f /run/xylem/usb-storage

	echo "== leaf-off: watcher runs with no screen, power button turns it off"
	mkdir -p /data/xylem && : > /data/xylem/leaf-off
	start
	check "a key watcher runs" 'wait_for 3 "[ \$(watchers) = 1 ]"'
	check "no screen of leaf's before press" '[ ! -s $T/screens ]'
	press 116
	check "the power button turns it off" 'wait_for 3 powered_off'
	check "the watcher is stopped" 'wait_for 2 "[ \$(watchers) = 0 ]"'
	finish
	rm -f /data/xylem/leaf-off
else
	echo "== the LEAF drive needs repair (not mounted, held): the power button turns it off"
	mkdir -p /data/leaf/storage-repair/holds
	: > /data/leaf/storage-repair/holds/1234-ABCD
	start
	check "the screen" 'wait_for 5 "grep -q \"LEAF needs repair\" $T/screens 2> /dev/null"'
	check "it says to press the power button" 'grep -q "Press the power button to turn the device off" $T/screens'
	check "a key watcher runs" 'wait_for 3 "[ \$(watchers) = 1 ]"'
	press 116
	check "the power button turns it off" 'wait_for 3 powered_off'
	check "the watcher is stopped" 'wait_for 2 "[ \$(watchers) = 0 ]"'
	finish
fi

echo "== $pass passed, $fail failed"
[ "$fail" -eq 0 ]
