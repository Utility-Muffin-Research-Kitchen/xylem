#!/bin/sh
# Tests a release image's own Leaf zip (LEAF_ZIP) against what is on the card,
# with /etc/init.d/leaf and leaf-install from the source tree, in a busybox
# container: LEAF and /data as tmpfs mounts, small Leaf zips made here with the
# host's zip, and stand-ins for xylem-screen, xylem-weston, xylem-key,
# xylem-mark and poweroff. Each Leaf's session writes its version down, so a
# case sees which Leaf started.
#
# The cases: no Leaf on the card; an older one, with games, saves and settings
# to keep; one that came from no zip; the same one; a newer one; a second start
# after each; an older Leaf put there later; too little room, then enough; a
# copy a power cut stopped; the zip there already; an image that carries none;
# a zip for a newer xylem; USB storage mode, and Leaf turned off.
#
#   scripts/test-leaf-image.sh
set -u

if [ "${1:-}" != --inside ]; then
	cd "$(dirname "$0")/.."
	tmp=$(mktemp -d "${TMPDIR:-/tmp}/xylem-leaf-image.XXXXXX")
	trap 'rm -rf "$tmp"' EXIT
	# NAME VERSION BUILD [MIN_XYLEM_VERSION]
	mkzip() {
		t=$tmp/tree-$2 p=$tmp/tree-$2/.system/leaf/platforms/mlp1/launcher
		mkdir -p "$p" "$t/Apps/mlp1/Bundled.pak" "$t/Roms" "$tmp/zips"
		printf 'version=%s\nbuild=%s\nplatform=mlp1\n' "$2" "$3" > "$p/xylem-release"
		[ -z "${4:-}" ] || echo "min_xylem_version=$4" >> "$p/xylem-release"
		printf '#!/bin/sh\n[ "$1" = start ] || exit 0\necho %s >> /tmp/t/started\n: > "$LEAF_XYLEM_READY_FILE"\nexec sleep 1000\n' "$2" > "$p/leaf-xylem-session"
		echo "pak $2" > "$t/Apps/mlp1/Bundled.pak/launch.sh"
		head -c 3000000 /dev/urandom > "$p/payload"
		(cd "$t" && zip -q -X "$tmp/zips/$1" .system/leaf/platforms/mlp1/launcher/xylem-release &&
			zip -q -X -r "$tmp/zips/$1" . -x .system/leaf/platforms/mlp1/launcher/xylem-release)
	}
	mkzip Leaf-1-xylem-mlp1.zip 1 100
	mkzip Leaf-2-xylem-mlp1.zip 2 200
	mkzip Leaf-3-xylem-mlp1.zip 3 300
	mkzip Leaf-4-xylem-mlp1.zip 4 400 0.9
	docker run --rm --tmpfs /data --tmpfs /mnt/sdcard:size=200m -v "$PWD":/src:ro -v "$tmp/zips":/zips:ro \
		busybox:1.37.0 sh "/src/scripts/${0##*/}" --inside
	exit
fi

T=/tmp/t
RUN=/run/xylem/leaf
CARD=/mnt/sdcard
BUNDLE=/usr/share/xylem/leaf-bundle
MARK=/data/xylem/leaf-bundle-copied
LAUNCHER=$CARD/.system/leaf/platforms/mlp1/launcher
mkdir -p $T /etc/init.d /etc/xylem /usr/local/sbin /usr/sbin /usr/bin
cp /src/buildroot/common/leaf-overlay/etc/init.d/leaf /src/buildroot/common/rootfs-overlay/etc/init.d/S99bootdone /etc/init.d/
cp /src/buildroot/common/leaf-overlay/usr/sbin/leaf-install /usr/sbin/
echo "version 0.3" > /etc/xylem/version
echo "#!/bin/sh
echo \"\$*\" >> $T/screens" > /usr/local/sbin/xylem-screen
for s in /usr/bin/xylem-weston /usr/local/sbin/xylem-mark /usr/local/sbin/poweroff; do echo '#!/bin/sh' > $s; done
echo '#!/bin/sh
exec sleep 1000' > /usr/local/sbin/xylem-key
chmod 755 /etc/init.d/* /usr/sbin/leaf-install /usr/local/sbin/* /usr/bin/xylem-weston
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
# A boot: this boot's state gone, then Leaf's entry
boot() {
	kill ${LEAF:-} 2> /dev/null
	pkill -f 'sleep 1000' 2> /dev/null
	wait 2> /dev/null
	rm -rf $RUN $T/screens $T/started
	mkdir -p /run/xylem
	: > $T/screens
	sh /etc/init.d/leaf run &
	LEAF=$!
}
# The image written to the card: a new data partition, and its own zip ($1)
image() {
	rm -rf /data/xylem $BUNDLE
	[ -z "${1:-}" ] || { mkdir -p $BUNDLE; cp "/zips/Leaf-$1-xylem-mlp1.zip" $BUNDLE/; }
}
# The card: a Leaf ($1, none without it) with a player's own files
card() {
	rm -rf $CARD/* $CARD/.[!.]*
	[ -z "${1:-}" ] || unzip -q "/zips/Leaf-$1-xylem-mlp1.zip" -d $CARD
	mkdir -p $CARD/Roms/GB $CARD/Saves $CARD/.userdata/mlp1
	echo rom > $CARD/Roms/GB/game.gb
	echo save > $CARD/Saves/game.srm
	echo keep > $CARD/.userdata/mlp1/settings
}
started() { [ "$(tail -n 1 $T/started 2> /dev/null)" = "$1" ]; }
starts() { wait_for "${2:-20}" "started $1"; }
kept() {
	[ "$(cat $CARD/Roms/GB/game.gb $CARD/Saves/game.srm $CARD/.userdata/mlp1/settings | tr '\n' ' ')" = "rom save keep " ]
}
no_zip() { ! ls $CARD/*.zip $CARD/.*.part > /dev/null 2>&1; }
quiet() { [ ! -s $T/screens ]; }

echo "== no Leaf on the card: the image's is installed"
image 2; card; boot
check "Leaf 2 starts" 'starts 2'
check "marked, and no zip left" '[ -e $MARK ] && no_zip'

echo "== an older Leaf: replaced, the player's files kept"
image 2; card 1; boot
check "Leaf 2 starts" 'starts 2'
check "Leaf 1 never did" '! grep -qx 1 $T/started'
check "games, save and settings are as they were" kept
check "the bundled pak is Leaf 2's" 'grep -qx "pak 2" $CARD/Apps/mlp1/Bundled.pak/launch.sh'
check "marked, and no zip left" '[ -e $MARK ] && no_zip'
check "the screen showed the install" 'grep -q "Installing Leaf" $T/screens'
boot
check "the next start: Leaf 2, with no screen" 'starts 2 && quiet'

echo "== a Leaf from no zip (staged over SSH): replaced"
image 2; card 3; rm $LAUNCHER/xylem-release; boot
check "Leaf 2 starts" 'starts 2'
check "the player's files kept" kept

echo "== the same Leaf: left alone"
image 2; card 2; boot
check "Leaf 2 starts, with no screen" 'starts 2 && quiet'
check "marked, and no zip" '[ -e $MARK ] && no_zip'

echo "== a newer Leaf (an older image written back): left alone"
image 2; card 3; boot
check "Leaf 3 starts, with no screen" 'starts 3 && quiet'
check "marked, and no zip" '[ -e $MARK ] && no_zip'
card 1; boot
check "an older Leaf put there later stays" 'starts 1 && quiet && no_zip'

echo "== too little room: the older Leaf starts, and it's said once"
image 2; card 1
dd if=/dev/zero of=$CARD/Roms/big bs=1M count=$(($(df -Pm $CARD | awk 'NR == 2 { print $4 }') - 10)) 2> /dev/null
boot
check "the screen says so" 'wait_for 5 "grep -q \"^Not enough space for the new Leaf\" $T/screens"'
short=$(sed -n 's/.*needs \([0-9]*\) MB more.*/\1/p' $T/screens)
check "with how much: $short MB" '[ "${short:-0}" -gt 5 ] && [ "$short" -lt 40 ]'
check "Leaf 1 starts" 'starts 1'
check "not marked, no zip or part of one" '[ ! -e $MARK ] && no_zip'
check "xylem.log says so" 'grep -q "newer Leaf wasn.t installed: the LEAF drive needs $short MB" $CARD/xylem.log'
boot
check "the next start says nothing" 'starts 1 5 && quiet && [ "$(grep -c "newer Leaf wasn.t installed" $CARD/xylem.log)" = 1 ]'
rm $CARD/Roms/big; boot
check "with room: Leaf 2 starts" 'starts 2'
check "the player's files kept, marked, no zip left" 'kept && [ -e $MARK ] && no_zip'

echo "== exactly the room it asks for is enough"
image 2; card 1
dd if=/dev/zero of=$CARD/Roms/big bs=1M count=$(($(df -Pm $CARD | awk 'NR == 2 { print $4 }') - 10 - short)) 2> /dev/null
boot
check "Leaf 2 starts" 'starts 2'

echo "== a copy a power cut stopped: made again"
image 2; card 1; head -c 100000 /zips/Leaf-2-xylem-mlp1.zip > $CARD/.Leaf-2-xylem-mlp1.zip.part; boot
check "Leaf 2 starts" 'starts 2'
check "no part of one left" no_zip

echo "== the same zip on the card already: installed from there"
image 2; card 1; cp /zips/Leaf-2-xylem-mlp1.zip $CARD/; boot
check "Leaf 2 starts" 'starts 2'
boot
check "the next start: Leaf 2, no screen, marked" 'starts 2 && quiet && [ -e $MARK ] && no_zip'

echo "== an image without a Leaf zip: nothing changes"
image; card 1; boot
check "Leaf 1 starts, with no screen" 'starts 1 && quiet'
check "no mark" '[ ! -e $MARK ]'

echo "== a zip for a newer xylem than the image's: the older Leaf stays"
image 4; card 1; boot
check "Leaf 1 starts, with no screen" 'starts 1 && quiet && no_zip'

echo "== USB storage mode, and Leaf turned off: the card is left alone"
image 2; card 1; mkdir -p /run/xylem; : > /run/xylem/usb-storage; boot; sleep 3
check "USB storage: no copy, no mark" 'no_zip && [ ! -e $MARK ] && [ ! -e $T/started ]'
rm /run/xylem/usb-storage; mkdir -p /data/xylem; : > /data/xylem/leaf-off; boot; sleep 3
check "Leaf off: no copy, no mark" 'no_zip && [ ! -e $MARK ] && [ ! -e $T/started ]'

kill $LEAF 2> /dev/null
echo "== $pass passed, $fail failed"
[ "$fail" -eq 0 ]
