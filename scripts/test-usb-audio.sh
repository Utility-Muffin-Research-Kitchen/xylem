#!/bin/sh
# Tests the RG DS Plus's USB sound card script (/usr/sbin/xylem-usb-audio,
# buildroot/board/rgdsplus/rootfs-overlay) from the source tree, in a busybox
# container with stand-ins for pactl, /proc/asound and /dev/snd. The cases: a
# headset comes and goes; a microphone alone comes beside it and goes, and the
# headset's sink stays; a second headset takes the sink over, and the first
# one's going leaves it; a PulseAudio that started again gets the sink back for
# the newest card that can play, and only if one is in.
#
#   scripts/test-usb-audio.sh
#
# scripts/test-radio-sound.sh does the restart on a unit.
set -u

if [ "${1:-}" != --inside ]; then
	cd "$(dirname "$0")/.."
	exec docker run --rm -v "$PWD":/src:ro busybox:1.37.0 \
		sh "/src/scripts/${0##*/}" --inside
fi

U=/usr/sbin/xylem-usb-audio
mkdir -p /usr/sbin /usr/bin /t/asound /t/snd
sed 's,/proc/asound,/t/asound,g; s,/dev/snd,/t/snd,g; s,/dev/kmsg,/t/log,g; s,> /t/log,>> /t/log,' \
	/src/buildroot/board/rgdsplus/rootfs-overlay$U > $U
# PulseAudio's modules, a line each; it numbers them on and on
cat > /usr/bin/pactl <<'EOF'
#!/bin/sh
echo "$*" >> /t/calls
case $1 in
list) cat /t/modules ;;
load-module)
	shift
	n=$(($(cat /t/next) + 1)); echo $n > /t/next
	printf '%s\t%s\t%s\n' "$n" "$1" "$2 $3 $4" >> /t/modules
	echo $n ;;
unload-module) grep -q "^$2	" /t/modules && sed -i "/^$2	/d" /t/modules ;;
esac
EOF
chmod 755 $U /usr/bin/pactl
restarted() {
	printf '3\tmodule-alsa-sink\tdevice=hw:aw88166 sink_name=leaf_speaker\n' > /t/modules
	echo 5 > /t/next
}
# card N NAME [plays]: a USB card's files, its control device last
card() {
	mkdir -p /t/asound/card$1; echo "$2" > /t/asound/card$1/id; echo 1234:5678 > /t/asound/card$1/usbid
	[ -z "${3:-}" ] || : > /t/snd/pcmC${1}D0p
	: > /t/snd/pcmC${1}D0c; : > /t/snd/controlC$1
}
gone() { rm -r /t/asound/card$1; rm -f /t/snd/*C$1 /t/snd/pcmC${1}D0?; }
sink() { sed -n 's/.*device=hw:\([0-9]*\) sink_name=leaf_usb.*/\1/p' /t/modules | tr '\n' ' '; }
pass=0 fail=0
check() {
	if eval "$2"; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1"; fi
}
restarted
# The unit's own two cards
for c in 0 1; do mkdir -p /t/asound/card$c; echo own$c > /t/asound/card$c/id; : > /t/snd/pcmC${c}D0p; : > /t/snd/controlC$c; done

echo "== 1. a headset comes and goes"
card 2 Headset plays; $U add 2
check "its sink" '[ "$(sink)" = "2 " ]'
$U remove 2; gone 2
check "no sink" '[ -z "$(sink)" ]'

echo "== 2. a microphone, alone and beside a headset"
card 2 Mic; : > /t/calls; $U add 2; rc=$?
check "exits 0, PulseAudio not asked" '[ $rc = 0 ] && [ ! -s /t/calls ]'
card 3 Headset plays; $U add 3
gone 2; card 2 Mic; $U add 2
check "the headset keeps the sink" '[ "$(sink)" = "3 " ]'
$U remove 2; gone 2
check "and when the microphone goes" '[ "$(sink)" = "3 " ]'

echo "== 3. a second headset"
card 4 Second plays; $U add 4
check "takes the sink over" '[ "$(sink)" = "4 " ]'
$U remove 3; gone 3
check "the first one's going leaves it" '[ "$(sink)" = "4 " ]'

echo "== 4. PulseAudio started again"
$U scan
check "scan with the sink there leaves it" '[ "$(sink)" = "4 " ] && [ "$(cat /t/next)" = 8 ]'
restarted; sleep 1; card 5 Newer plays; sleep 1; card 6 Mic
$U scan
check "the newest card that can play" '[ "$(sink)" = "5 " ]'
gone 4; gone 5; restarted; $U scan; rc=$?
check "only a microphone: no sink, exits 0" '[ $rc = 0 ] && [ -z "$(sink)" ]'
gone 6; $U scan
check "no USB card: no sink" '[ -z "$(sink)" ]'

echo "== 5. arguments"
check "add without a card number fails" '! $U add'
check "add with no number fails" '! $U add x'
check "no action fails" '! $U'

sed 's/^/     /' /t/log
echo "== $pass passed, $fail failed"
[ $fail = 0 ]
