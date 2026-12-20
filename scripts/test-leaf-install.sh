#!/bin/sh
# test-leaf-install.sh: /usr/sbin/leaf-install (Leaf from a zip on the
# LEAF drive) against a fake card, in Docker, with BusyBox as the image has it.
#
#   scripts/test-leaf-install.sh [BUSYBOX]
#
# BUSYBOX is a unit's own /bin/busybox (aarch64, glibc), run in debian:sid-slim
# (the image's glibc is newer than trixie's). Without it, the busybox:1.37.0
# image, the same BusyBox release built with its own config.
#
# The zips are made here with the host's zip as Leaf's make xylem-zip makes
# them (its release file first, then the tree), with ten 300 KB files so
# the progress has steps to count. The cases: a first install keeping user
# data; an update that drops what the new Leaf lacks and swaps the bundled
# pak; an older zip, a copy of the installed one, a damaged one, a cut-short
# one, one for another board; the newest of two; release.json; a full card; a zip
# still being copied; another run holding the lock; a power cut at each point
# of the install, followed by the next boot's run; one for a newer xylem than
# /etc/xylem/version (kept as it is, screen shown once per zip on /data, later
# boots log only), with or without a Leaf installed, beside one that fits, on a
# dev xylem, after an OS upgrade, with an unreadable version file, and a zip
# that names no xylem; an explicit install request (downgrade, reinstall,
# missing, invalid, not a Leaf zip's name, wrong board, newer xylem, damaged);
# and /etc/xylem/board.
set -eu

repo=$(cd "$(dirname "$0")/.." && pwd)
installer=$repo/buildroot/common/leaf-overlay/usr/sbin/leaf-install
busybox=${1:-}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/xylem-leaf-install.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# A Leaf tree and its zip: NAME VERSION BUILD [PLATFORM] [MIN_XYLEM_VERSION]
mkzip() {
	name=$1 version=$2 build=$3 platform=${4:-mlp1} min=${5:-}
	t=$tmp/tree-$version-$platform
	p=$t/.system/leaf/platforms/$platform
	mkdir -p "$p/launcher/bin" "$p/cores" "$t/Apps/$platform/Bundled.pak" "$t/Themes/Bundled" "$t/Roms" "$t/Saves"
	printf 'version=%s\nbuild=%s\nplatform=%s\n' "$version" "$build" "$platform" > "$p/launcher/xylem-release"
	[ -z "$min" ] || echo "min_xylem_version=$min" >> "$p/launcher/xylem-release"
	echo "session $version" > "$p/launcher/leaf-xylem-session"
	for i in 0 1 2 3 4 5 6 7 8 9; do
		head -c 300000 /dev/urandom > "$p/launcher/bin/jawaka-$i"
	done
	echo "core $version" > "$p/cores/only-in-$version.so"
	echo "pak $version" > "$t/Apps/$platform/Bundled.pak/launch.sh"
	echo "theme $version" > "$t/Themes/Bundled/theme.json"
	rel=.system/leaf/platforms/$platform/launcher/xylem-release
	(cd "$t" && zip -q -X "$tmp/zips/$name" "$rel" && zip -q -X -r "$tmp/zips/$name" . -x "$rel")
}
mkdir -p "$tmp/zips"
mkzip Leaf-1-xylem-mlp1.zip 1 100
mkzip Leaf-2-xylem-mlp1.zip 2 200
mkzip Leaf-3-xylem-mlp1.zip 3 300
mkzip Leaf-4-xylem-mlp1.zip 4 400
mkzip Leaf-5-xylem-mlp1.zip 5 500
mkzip Leaf-6-xylem-mlp1.zip 6 600 rgdsplus
mkzip Leaf-7-xylem-mlp1.zip 7 700 mlp1 0.2.1
mkzip Leaf-8-xylem-mlp1.zip 8 800 mlp1 0.3
mkzip Leaf-9-xylem-mlp1.zip 9 900
mkzip Leaf-10-xylem-mlp1.zip 10 1000 mlp1 0.9
mkzip Leaf-11-xylem-mlp1.zip 11 1100 mlp1 "0.2 "
# Damaged: one byte flipped in the middle; cut short
cp "$tmp/zips/Leaf-3-xylem-mlp1.zip" "$tmp/zips/damaged.zip"
printf '\377' | dd of="$tmp/zips/damaged.zip" bs=1 seek=1500000 conv=notrunc 2> /dev/null
head -c 2000000 "$tmp/zips/Leaf-3-xylem-mlp1.zip" > "$tmp/zips/short.zip"
cp "$installer" "$tmp/leaf-install"

cat > "$tmp/cases.sh" << 'EOF'
set -u
export LEAF_CARD=/card LEAF_PLATFORM=mlp1 LEAF_NOTICE=/tmp/notice LEAF_HOLD=0 LEAF_RUN=/tmp/run LEAF_DATA=/tmp/data LEAF_POLL_US=2000
printf '#!/bin/sh\necho "$*" >> /tmp/notices\n' > /tmp/notice
chmod 755 /tmp/notice
A=/card/.system/leaf/platforms/mlp1
fails=0 passes=0
ok() { passes=$((passes + 1)); echo "ok   $*"; }
no() { echo "FAIL $*"; fails=$((fails + 1)); }
check() { d=$1; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
has() { grep -q "$2" "$1" 2> /dev/null; }
# A boot: this boot's state gone
boot() { rm -rf /tmp/run; : > /tmp/notices; }
inst() { rc=0; sh /t/leaf-install "$@" 2>> /tmp/stderr || rc=$?; }
# With one more setting: VAR=value
inst_with() { rc=0; env "$1" sh /t/leaf-install 2>> /tmp/stderr || rc=$?; }
installed() { has "$A/launcher/leaf-xylem-session" "session $1"; }
clean() { [ ! -e /card/.system/leaf/install ] && [ ! -e "$A.leaf-old" ] && [ ! -e /card/Apps/mlp1/Bundled.pak.leaf-old ]; }
userdata() {
	has /card/.userdata/mlp1/keep keep && has /card/.umrk/mlp1/library.db db &&
	has /card/Roms/GB/game.gb rom && has /card/Saves/x.srm save
}

echo "# empty card"
boot; inst
check "nothing to do: 1" [ "$rc" = 1 ]
check "nothing on the screen" [ ! -s /tmp/notices ]

echo "# first install"
mkdir -p /card/.userdata/mlp1 /card/.umrk/mlp1 /card/Roms/GB /card/Saves
echo keep > /card/.userdata/mlp1/keep; echo db > /card/.umrk/mlp1/library.db
echo rom > /card/Roms/GB/game.gb; echo save > /card/Saves/x.srm
cp /z/Leaf-1-xylem-mlp1.zip /card/
echo appledouble > /card/._Leaf-1-xylem-mlp1.zip
boot; inst
check "installed: 0" [ "$rc" = 0 ]
check "macOS's ._ file goes with it" [ ! -e /card/._Leaf-1-xylem-mlp1.zip ]
check "Leaf 1 is on the card" installed 1
check "the zip is deleted" [ ! -e /card/Leaf-1-xylem-mlp1.zip ]
check "user data stays" userdata
check "nothing left over" clean
check "the screen said so, 0 to 100" sh -c 'grep -q "^-p 0 -f Leaf 1 Installing Leaf..." /tmp/notices && grep -q "^-p 100 " /tmp/notices'
check "release.json says Leaf 1" sh -c 'grep -q "\"version\": \"1\"" /card/.umrk/mlp1/release.json && grep -q "\"source\": \"leaf-install\"" /card/.umrk/mlp1/release.json'
check "the bar moved between" sh -c '[ "$(grep -c "^-p " /tmp/notices)" -ge 5 ]'
check "xylem.log says so" has /card/xylem.log "Installed Leaf 1"

echo "# update"
mkdir -p /card/Apps/mlp1/User.pak /card/Themes/Mine
echo mine > /card/Apps/mlp1/User.pak/launch.sh; echo mine > /card/Themes/Mine/theme.json
echo added > /card/Apps/mlp1/Bundled.pak/added-by-hand
cp /z/Leaf-2-xylem-mlp1.zip /card/
boot; inst
check "installed: 0" [ "$rc" = 0 ]
check "Leaf 2 is on the card" installed 2
check "what Leaf 1 had alone is gone" [ ! -e "$A/cores/only-in-1.so" ]
check "Leaf 2's own is there" [ -e "$A/cores/only-in-2.so" ]
check "release.json says Leaf 2" grep -q '"release_id": "2"' /card/.umrk/mlp1/release.json
check "the bundled pak is Leaf 2's, whole" sh -c 'grep -q "pak 2" /card/Apps/mlp1/Bundled.pak/launch.sh && [ ! -e /card/Apps/mlp1/Bundled.pak/added-by-hand ]'
check "a pak from elsewhere stays" has /card/Apps/mlp1/User.pak/launch.sh mine
check "the bundled theme is updated" has /card/Themes/Bundled/theme.json "theme 2"
check "a theme of your own stays" has /card/Themes/Mine/theme.json mine
check "user data stays" userdata
check "nothing left over" clean

echo "# an older zip"
cp /z/Leaf-1-xylem-mlp1.zip /card/
boot; inst
check "nothing installed: 1" [ "$rc" = 1 ]
check "Leaf 2 stays" installed 2
check "the zip stays" [ -e /card/Leaf-1-xylem-mlp1.zip ]
check "xylem.log says it's older" has /card/xylem.log "Leaf-1-xylem-mlp1.zip is older"
rm /card/Leaf-1-xylem-mlp1.zip

echo "# a copy of the installed one"
cp /z/Leaf-2-xylem-mlp1.zip "/card/Leaf-2-xylem-mlp1 (1).zip"
boot; inst
check "nothing installed: 1" [ "$rc" = 1 ]
check "the copy is deleted" [ ! -e "/card/Leaf-2-xylem-mlp1 (1).zip" ]

echo "# damaged"
cp /z/damaged.zip /card/Leaf-3-xylem-mlp1.zip
boot; inst
check "refused: 2" [ "$rc" = 2 ]
check "renamed .failed" [ -e /card/Leaf-3-xylem-mlp1.zip.failed ] && [ ! -e /card/Leaf-3-xylem-mlp1.zip ]
check "Leaf 2 stays" installed 2
check "nothing left over" clean
check "the screen said it's damaged" has /tmp/notices "This Leaf zip is damaged"
check "xylem.log says why" has /card/xylem.log "crc error"
inst
check "not tried again: 1" [ "$rc" = 1 ]
rm /card/Leaf-3-xylem-mlp1.zip.failed

echo "# cut short"
cp /z/short.zip /card/Leaf-3-xylem-mlp1.zip
boot; inst
check "refused: 2" [ "$rc" = 2 ]
check "renamed .failed" [ -e /card/Leaf-3-xylem-mlp1.zip.failed ]
check "Leaf 2 stays" installed 2
rm /card/Leaf-3-xylem-mlp1.zip.failed

echo "# another board's"
cp /z/Leaf-6-xylem-mlp1.zip /card/
boot; inst
check "refused: 2" [ "$rc" = 2 ]
check "renamed .failed" [ -e /card/Leaf-6-xylem-mlp1.zip.failed ]
check "the screen names the board" has /tmp/notices "it's Leaf for rgdsplus"
rm /card/Leaf-6-xylem-mlp1.zip.failed

echo "# the newest of two"
cp /z/Leaf-3-xylem-mlp1.zip /z/Leaf-4-xylem-mlp1.zip /card/
boot; inst
check "installed: 0" [ "$rc" = 0 ]
check "Leaf 4 is on the card" installed 4
check "its zip is deleted" [ ! -e /card/Leaf-4-xylem-mlp1.zip ]
check "the older one stays" [ -e /card/Leaf-3-xylem-mlp1.zip ]
rm /card/Leaf-3-xylem-mlp1.zip

echo "# still being copied"
cp /z/Leaf-5-xylem-mlp1.zip /card/
(i=0; while [ $i -lt 12 ]; do echo x >> /card/Leaf-5-xylem-mlp1.zip; usleep 200000; i=$((i + 1)); done) &
boot; inst
wait
check "skipped: 1" [ "$rc" = 1 ]
check "Leaf 4 stays" installed 4
rm /card/Leaf-5-xylem-mlp1.zip

echo "# another run holds the lock"
cp /z/Leaf-5-xylem-mlp1.zip /card/
boot; mkdir -p /tmp/run
flock /tmp/run/install.lock sleep 3 &
usleep 300000
inst
check "busy: 3" [ "$rc" = 3 ]
wait

echo "# power cuts"
for point in unpacked complete old:mlp1 new:mlp1 old:Bundled.pak new:Bundled.pak copied zip-deleted; do
	# From Leaf 4 to Leaf 5, cut at the point, then the next boot's run
	rm -rf /card/Leaf-*.zip "$A" /card/Apps/mlp1/Bundled.pak
	cp /z/Leaf-4-xylem-mlp1.zip /card/; boot; inst
	installed 4 || no "$point: Leaf 4 to start from"
	cp /z/Leaf-5-xylem-mlp1.zip /card/
	boot; inst_with "LEAF_CUT=$point"
	[ "$rc" = 137 ] || no "$point: no cut (rc $rc)"
	boot; inst
	check "$point: Leaf 5 after the next run (rc $rc)" installed 5
	check "$point: nothing left over" clean
	check "$point: the zip is gone" [ ! -e /card/Leaf-5-xylem-mlp1.zip ]
	check "$point: user data stays" userdata
	check "$point: release.json says Leaf 5" grep -q '"version": "5"' /card/.umrk/mlp1/release.json
	check "$point: a pak from elsewhere stays" has /card/Apps/mlp1/User.pak/launch.sh mine
done

echo "# a full card"
cp /z/Leaf-1-xylem-mlp1.zip /small/
boot; inst_with LEAF_CARD=/small
check "not installed: 2" [ "$rc" = 2 ]
check "the zip stays as it is" [ -e /small/Leaf-1-xylem-mlp1.zip ]
check "the screen says how much room" has /tmp/notices "Not enough space for Leaf"
inst_with LEAF_CARD=/small
check "the same boot: still said (2)" [ "$rc" = 2 ]
check "nothing left over" [ ! -e /small/.system/leaf/install ]

echo "# for a newer xylem"
# From Leaf 5, on xylem 0.2.1; Leaf 8 needs 0.3
mkdir -p /etc/xylem
osv() { printf 'version %s\nbuild abc1234\n' "$1" > /etc/xylem/version; }
osv 0.2.1
cp /z/Leaf-8-xylem-mlp1.zip /card/
boot; inst
check "not installed: 2" [ "$rc" = 2 ]
check "Leaf 5 stays" installed 5
check "the zip stays as it is" [ -e /card/Leaf-8-xylem-mlp1.zip ]
check "not renamed .failed" [ ! -e /card/Leaf-8-xylem-mlp1.zip.failed ]
check "nothing unpacked" clean
check "the screen says which xylem" has /tmp/notices "needs xylem 0.3 or newer. This is xylem 0.2.1"
check "xylem.log says so" has /card/xylem.log "Leaf-8-xylem-mlp1.zip wasn't installed: it needs xylem 0.3 or newer"
inst
check "the same boot: still said (2)" [ "$rc" = 2 ]
check "on the screen once a boot" [ "$(grep -c "Leaf needs a newer xylem" /tmp/notices)" = 1 ]
# Next boot on the same xylem: remembered on /data, so no screen and Leaf starts
: > /card/xylem.log
boot; inst
check "next boot, same xylem and zip: 1" [ "$rc" = 1 ]
check "next boot: nothing on the screen" [ ! -s /tmp/notices ]
check "next boot: logged in xylem.log" has /card/xylem.log "Leaf-8-xylem-mlp1.zip still needs a newer xylem"
inst
check "next boot, second run: still 1" [ "$rc" = 1 ]
check "next boot, second run: logged once" [ "$(grep -c "still needs a newer xylem" /card/xylem.log)" = 1 ]
# Different size under the same name: notice comes back
cp /z/Leaf-8-xylem-mlp1.zip /card/Leaf-8-xylem-mlp1.zip
printf '\0' >> /card/Leaf-8-xylem-mlp1.zip
boot; inst
check "different size, same name: 2" [ "$rc" = 2 ]
check "different size: shown on the screen again" has /tmp/notices "Leaf needs a newer xylem"
cp /z/Leaf-8-xylem-mlp1.zip /card/Leaf-8-xylem-mlp1.zip
# Without /data mounted: falls back to showing again on the next boot
boot; inst_with LEAF_DATA=
check "without /data: 2" [ "$rc" = 2 ]
check "without /data: shown on the screen" has /tmp/notices "Leaf needs a newer xylem"
# With no Leaf on the card at all: screen stays across boots
mkdir -p /fresh
cp /z/Leaf-8-xylem-mlp1.zip /fresh/
boot; inst_with LEAF_CARD=/fresh
check "no Leaf installed: 2" [ "$rc" = 2 ]
check "no Leaf installed: the zip stays as it is" sh -c '[ -e /fresh/Leaf-8-xylem-mlp1.zip ] && [ ! -e /fresh/Leaf-8-xylem-mlp1.zip.failed ]'
check "no Leaf installed: nothing unpacked" [ ! -e /fresh/.system ]
boot; inst_with LEAF_CARD=/fresh
check "no Leaf installed, next boot: still 2" [ "$rc" = 2 ]
check "no Leaf installed, next boot: screen still shown" has /tmp/notices "Leaf needs a newer xylem"
rm -rf /fresh
# Beside one that fits (0.2.1, the same): that one installs
cp /z/Leaf-7-xylem-mlp1.zip /card/
boot; inst
check "the newest that fits: 0" [ "$rc" = 0 ]
check "Leaf 7 is on the card" installed 7
check "Leaf 8's zip stays" [ -e /card/Leaf-8-xylem-mlp1.zip ]
check "nothing left over" clean
# After an OS upgrade to 0.3, the remembered zip now installs
osv 0.3
boot; inst
check "after OS upgrade to 0.3: 0" [ "$rc" = 0 ]
check "Leaf 8 is on the card" installed 8
check "its zip is deleted" [ ! -e /card/Leaf-8-xylem-mlp1.zip ]
check "forgotten from /data cache" sh -c '! grep -q "Leaf-8-xylem-mlp1.zip" /tmp/data/leaf-needs-xylem 2>/dev/null'
# A dev xylem takes any (even above 0.3: put Leaf 7 back first, test Leaf 8 on dev)
rm -rf "$A"
cp /z/Leaf-7-xylem-mlp1.zip /card/
osv 0.2.1
boot; inst
cp /z/Leaf-8-xylem-mlp1.zip /card/
osv dev
boot; inst
check "on a dev xylem: 0" [ "$rc" = 0 ]
check "Leaf 8 is on the card (dev)" installed 8
check "its zip is deleted (dev)" [ ! -e /card/Leaf-8-xylem-mlp1.zip ]
# No min_xylem_version: any xylem
osv 0.2.1
cp /z/Leaf-9-xylem-mlp1.zip /card/
boot; inst
check "a zip naming no xylem: 0" [ "$rc" = 0 ]
check "Leaf 9 is on the card" installed 9
# Older than the Leaf installed: said as older, not as for a newer xylem
cp /z/Leaf-8-xylem-mlp1.zip /card/
boot; inst
check "an older one for a newer xylem: 1" [ "$rc" = 1 ]
check "nothing on the screen" [ ! -s /tmp/notices ]
rm /card/Leaf-8-xylem-mlp1.zip
# Number by number, not as text: 0.10 is newer than 0.9
osv 0.10
cp /z/Leaf-10-xylem-mlp1.zip /card/
boot; inst
check "xylem 0.10 takes one for 0.9: 0" [ "$rc" = 0 ]
check "Leaf 10 is on the card" installed 10
# One that isn't numbers ("0.2 ") is never met
cp /z/Leaf-11-xylem-mlp1.zip /card/
boot; inst
check "a min_xylem_version that isn't numbers: 2" [ "$rc" = 2 ]
check "its zip stays as it is" [ -e /card/Leaf-11-xylem-mlp1.zip ]
check "Leaf 10 stays" installed 10
rm /card/Leaf-11-xylem-mlp1.zip
# Unreadable /etc/xylem/version: refuses a zip with min_xylem_version
rm -f /etc/xylem/version
cp /z/Leaf-10-xylem-mlp1.zip /card/Leaf-12-xylem-mlp1.zip
rm -rf "$A"
boot; inst
check "missing /etc/xylem/version refuses min_xylem_version: 2" [ "$rc" = 2 ]
check "missing version: zip stays as it is" [ -e /card/Leaf-12-xylem-mlp1.zip ]
rm -f /card/Leaf-12-xylem-mlp1.zip /tmp/data/leaf-needs-xylem

echo "# explicit install request (Pick Update)"
osv 0.10
cp /z/Leaf-4-xylem-mlp1.zip /card/
boot; inst
installed 4 || no "request setup: Leaf 4"
# Downgrade (build 200 < 400), even with a newer zip (build 500) beside it
cp /z/Leaf-2-xylem-mlp1.zip /z/Leaf-5-xylem-mlp1.zip /card/
mkdir -p /tmp/data
echo "Leaf-2-xylem-mlp1.zip" > /tmp/data/leaf-install-request
boot; inst
check "requested downgrade: 0" [ "$rc" = 0 ]
check "requested downgrade: Leaf 2 installed" installed 2
check "requested downgrade: requested zip deleted" [ ! -e /card/Leaf-2-xylem-mlp1.zip ]
check "requested downgrade: marker removed" [ ! -e /tmp/data/leaf-install-request ]
check "requested downgrade: other zip left alone" [ -e /card/Leaf-5-xylem-mlp1.zip ]
check "requested downgrade: release.json says Leaf 2" grep -q '"version": "2"' /card/.umrk/mlp1/release.json
rm -f /card/Leaf-5-xylem-mlp1.zip
# Reinstall same build (build 200 == 200)
echo "edited" > "$A/cores/only-in-2.so"
cp /z/Leaf-2-xylem-mlp1.zip /card/
echo "Leaf-2-xylem-mlp1.zip" > /tmp/data/leaf-install-request
boot; inst
check "requested reinstall: 0" [ "$rc" = 0 ]
check "requested reinstall: files restored" has "$A/cores/only-in-2.so" "core 2"
check "requested reinstall: zip deleted" [ ! -e /card/Leaf-2-xylem-mlp1.zip ]
check "requested reinstall: marker removed" [ ! -e /tmp/data/leaf-install-request ]
# Missing zip: marker removed and ignored (normal newer zip still installs)
cp /z/Leaf-3-xylem-mlp1.zip /card/
echo "Leaf-missing-xylem-mlp1.zip" > /tmp/data/leaf-install-request
boot; inst
check "request for missing zip ignored, newer installs: 0" [ "$rc" = 0 ]
check "missing zip: Leaf 3 installed" installed 3
check "missing zip: marker removed" [ ! -e /tmp/data/leaf-install-request ]
# Invalid name (path traversal): marker removed and ignored
echo "../etc/passwd" > /tmp/data/leaf-install-request
boot; inst
check "invalid request name ignored: 1" [ "$rc" = 1 ]
check "invalid request: marker removed" [ ! -e /tmp/data/leaf-install-request ]
# Not a Leaf zip's name for this board: ignored, and the file stays as it is
echo notes > /card/notes.txt
echo appledouble > /card/._Leaf-2-xylem-mlp1.zip
cp /z/Leaf-6-xylem-mlp1.zip /card/Leaf-6-xylem-rgdsplus.zip
for req in notes.txt ._Leaf-2-xylem-mlp1.zip Leaf-6-xylem-rgdsplus.zip ""; do
	echo "$req" > /tmp/data/leaf-install-request
	boot; inst
	check "request for '$req' ignored: 1" [ "$rc" = 1 ]
	check "'$req': marker removed" [ ! -e /tmp/data/leaf-install-request ]
	check "'$req': nothing on the screen" [ ! -s /tmp/notices ]
done
check "nothing was renamed" sh -c '! ls /card/*.failed /card/._*.failed 2> /dev/null | grep -q .'
check "notes.txt stays as it is" has /card/notes.txt notes
# and the real zip beside it still installs on that run
cp /z/Leaf-4-xylem-mlp1.zip /card/
echo notes.txt > /tmp/data/leaf-install-request
boot; inst
check "a newer zip beside an ignored request installs: 0" [ "$rc" = 0 ]
check "ignored request: Leaf 4 installed" installed 4
# Back to Leaf 3 for what follows
cp /z/Leaf-3-xylem-mlp1.zip /card/
echo Leaf-3-xylem-mlp1.zip > /tmp/data/leaf-install-request
boot; inst
installed 3 || no "request setup: Leaf 3"
rm -f /card/notes.txt /card/._Leaf-2-xylem-mlp1.zip /card/Leaf-6-xylem-rgdsplus.zip
# Wrong board still refused, marker removed
cp /z/Leaf-6-xylem-mlp1.zip /card/
echo "Leaf-6-xylem-mlp1.zip" > /tmp/data/leaf-install-request
boot; inst
check "requested wrong board refused: 2" [ "$rc" = 2 ]
check "requested wrong board: renamed .failed" [ -e /card/Leaf-6-xylem-mlp1.zip.failed ]
check "requested wrong board: marker removed" [ ! -e /tmp/data/leaf-install-request ]
rm -f /card/Leaf-6-xylem-mlp1.zip.failed
# min_xylem_version still enforced on explicit request, and screen shown even if seen before
osv 0.2.1
cp /z/Leaf-8-xylem-mlp1.zip /card/
boot; inst
check "pre-seed /data seen cache: 2" [ "$rc" = 2 ]
echo "Leaf-8-xylem-mlp1.zip" > /tmp/data/leaf-install-request
boot; inst
check "requested zip for newer xylem refused: 2" [ "$rc" = 2 ]
check "requested newer xylem: zip stays as it is" [ -e /card/Leaf-8-xylem-mlp1.zip ]
check "requested newer xylem: screen shown" has /tmp/notices "Leaf needs a newer xylem"
check "requested newer xylem: marker removed" [ ! -e /tmp/data/leaf-install-request ]
rm -f /card/Leaf-8-xylem-mlp1.zip /tmp/data/leaf-needs-xylem
# Damaged requested zip: refused, marker removed, no loop
cp /z/damaged.zip /card/Leaf-2-xylem-mlp1.zip
echo "Leaf-2-xylem-mlp1.zip" > /tmp/data/leaf-install-request
boot; inst
check "requested damaged zip refused: 2" [ "$rc" = 2 ]
check "requested damaged zip: renamed .failed" [ -e /card/Leaf-2-xylem-mlp1.zip.failed ]
check "requested damaged zip: marker removed" [ ! -e /tmp/data/leaf-install-request ]
check "requested damaged zip: Leaf 3 stays" installed 3
rm -f /card/Leaf-2-xylem-mlp1.zip.failed /etc/xylem/version

echo "# board file (/etc/xylem/board)"
mkdir -p /etc/xylem
echo "XYLEM_BOARD=rgdsplus" > /etc/xylem/board
cp /z/Leaf-6-xylem-mlp1.zip /card/Leaf-6-xylem-rgdsplus.zip
boot; inst_with LEAF_PLATFORM=
check "installed from /etc/xylem/board: 0" [ "$rc" = 0 ]
check "Leaf 6 is on the card for rgdsplus" has /card/.system/leaf/platforms/rgdsplus/launcher/leaf-xylem-session "session 6"

echo
echo "== $passes passed, $fails failed"
[ "$fails" -eq 0 ] || cat /tmp/stderr | tail -20
exit "$fails"
EOF

# The fake cards and scratch tmp: tmpfs, a roomy one and one too small for a zip
mounts="--tmpfs /card:size=64m --tmpfs /small:size=6m --tmpfs /tmp:rw,exec,size=64m"
if [ -n "$busybox" ]; then
	cp "$busybox" "$tmp/busybox"
	chmod 755 "$tmp/busybox"
	docker run --rm $mounts -v "$tmp":/t:ro -v "$tmp/zips":/z:ro debian:sid-slim sh -c \
		'mkdir /bb && /t/busybox --install -s /bb && PATH=/bb exec /bb/sh /t/cases.sh'
else
	docker run --rm $mounts -v "$tmp":/t:ro -v "$tmp/zips":/z:ro busybox:1.37.0 sh /t/cases.sh
fi
