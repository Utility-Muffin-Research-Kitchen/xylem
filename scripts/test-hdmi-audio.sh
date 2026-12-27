#!/bin/sh
# Tests the MLP1's HDMI sound script (/usr/sbin/xylem-hdmi-audio,
# buildroot/board/mlp1/rootfs-overlay) from the source tree, in a busybox
# container with stand-ins for pactl, /proc/asound, the TV's EDID and
# /run/xylem. The cases: the run at every start, with no TV yet, leaves
# PulseAudio alone; a TV with sound gets the sink and loses it when it goes; a
# monitor without speakers gets none; a PulseAudio that started again gets the
# sink back while the TV is on, and a stale "leaf_hdmi" is set right once it's
# gone.
#
#   scripts/test-hdmi-audio.sh
set -u

if [ "${1:-}" != --inside ]; then
	cd "$(dirname "$0")/.."
	exec docker run --rm -v "$PWD":/src:ro busybox:1.37.0 \
		sh "/src/scripts/${0##*/}" --inside
fi

H=/usr/sbin/xylem-hdmi-audio
mkdir -p /usr/sbin /usr/bin /t/asound /t/run /t/drm/card0-HDMI-A-1
sed 's,/run/xylem,/t/run,g; s,/proc/asound,/t/asound,g; s,/sys/class/drm,/t/drm,g;
	s,/etc/xylem/board,/t/board,g; s,/dev/kmsg,/t/log,g; s,> /t/log,>> /t/log,' \
	/src/buildroot/board/mlp1/rootfs-overlay$H > $H
echo 'XYLEM_HDMI_CONNECTOR="HDMI-A-1"' > /t/board
# PulseAudio's modules, a line each; it numbers them on and on
cat > /usr/bin/pactl <<'EOF'
#!/bin/sh
echo "$*" >> /t/calls
case $1 in
info) ;;
list) cat /t/modules ;;
load-module)
	shift
	n=$(($(cat /t/next) + 1)); echo $n > /t/next
	printf '%s\t%s\t%s\n' "$n" "$1" "$2 $3" >> /t/modules
	echo $n ;;
unload-module) grep -q "^$2	" /t/modules && sed -i "/^$2	/d" /t/modules ;;
esac
EOF
chmod 755 $H /usr/bin/pactl
restarted() {
	printf '3\tmodule-alsa-card\tdevice_id=rk817ext name=0\n' > /t/modules
	echo 5 > /t/next
}
# edid yes|no: a TV's EDID with a CTA block, its "basic audio" bit set or not
edid() {
	b=0; [ "$1" = yes ] && b=64
	{ head -c 128 /dev/zero; printf "\\002\\003\\000\\$(printf %o $b)"; head -c 124 /dev/zero; } \
		> /t/drm/card0-HDMI-A-1/edid
}
active() { mkdir -p /t/run/display; echo "$1" > /t/run/display/hdmi-active; }
said() { cat /t/run/display/hdmi-audio 2> /dev/null || echo missing; }
sink() { grep -c 'sink_name=leaf_hdmi' /t/modules; }
asked() { [ -s /t/calls ]; }
pass=0 fail=0
check() {
	if eval "$2"; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1"; fi
}
restarted

echo "== 1. the run at every start: the card comes, no TV looked at yet"
mkdir -p /t/asound/HDMI; : > /t/calls; $H; rc=$?
check "exits 0, PulseAudio not asked, no file" '[ $rc = 0 ] && ! asked && [ "$(said)" = missing ]'
active panel; : > /t/calls; $H
check "the panel alone: still not asked" '! asked && [ "$(sink)" = 0 ]'

echo "== 2. a TV with sound comes and goes"
edid yes; active tv; $H
check "its sink, and the file says so" '[ "$(sink)" = 1 ] && [ "$(said)" = leaf_hdmi ]'
: > /t/calls; $H
check "again: the sink stays, nothing loaded" '[ "$(sink)" = 1 ] && ! grep -q load-module /t/calls'
active panel; : > /t/calls; $H
check "gone: PulseAudio asked, sink dropped, file off" 'asked && [ "$(sink)" = 0 ] && [ "$(said)" = off ]'
: > /t/calls; $H
check "then again: not asked" '! asked'

echo "== 3. a monitor without speakers"
edid no; active tv; : > /t/calls; $H
check "no sink, not asked" '[ "$(sink)" = 0 ] && ! asked && [ "$(said)" = off ]'

echo "== 4. PulseAudio started again"
edid yes; active both; $H
check "a TV with sound on both: its sink" '[ "$(sink)" = 1 ]'
restarted; $H
check "after the restart: the sink again" '[ "$(sink)" = 1 ] && [ "$(said)" = leaf_hdmi ]'
restarted; active panel; : > /t/calls; $H
check "restarted while the TV went: file set right" 'asked && [ "$(sink)" = 0 ] && [ "$(said)" = off ]'

sed 's/^/     /' /t/log 2> /dev/null
echo "== $pass passed, $fail failed"
[ $fail = 0 ]
