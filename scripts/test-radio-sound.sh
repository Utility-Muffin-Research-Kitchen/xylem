#!/bin/sh
# Bluetooth and the sound server on a unit, over SSH: the image's own
# xylem-radio, S50pulseaudio and PulseAudio. The cases:
#
# 1. bluetooth on loads PulseAudio's two Bluetooth modules, discover with
#    enable_a2dp_sink=false, and the adapter then offers Audio Source and no
#    Audio Sink (a headset can't make itself the source);
# 2. off and on five times: PulseAudio answers after each off, is the same
#    process throughout, and has each module once (off leaves them in);
# 3. a stuck PulseAudio (SIGSTOP stands in for the hang): bluetooth on still
#    exits 0, within 15 s, with a new PulseAudio that answers and has the
#    modules, and the radio lock is free after. The USB sound card's sink,
#    leaf_usb, is back too. With no USB card in, the sound chip's card poses
#    as one until the test ends: a usbid of its own in a copy of /proc/asound
#    laid over the real one, and the new PulseAudio leaves that card alone
#    (leaf_headphones, or the MLP1's rk817ext), or it would hold it in its
#    first seconds;
# 4. S50pulseaudio stop takes a stuck PulseAudio down (SIGKILL after its 5 s).
#
#   scripts/test-radio-sound.sh host
#
# It restarts PulseAudio twice, so it refuses to run while a game plays
# (RetroArch, Yabadabadoo's included, or a standalone emulator). Bluetooth is left as it was. SSH as root
# with the key in XYLEM_SSH_KEY if set, else ssh's own choice. What a real
# headset does is checked by hand: a headset that connects by itself has to
# come up as bluez_sink.*, and Bluetooth off with it connected must leave
# PulseAudio answering.
set -eu

host=${1:?usage: $0 host}

ssh_() {
	set -- -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no \
		-o LogLevel=ERROR -o BatchMode=yes -o ConnectTimeout=5 \
		root@"$host" "$@"
	if [ -n "${XYLEM_SSH_KEY:-}" ]; then
		ssh -i "$XYLEM_SSH_KEY" -o IdentitiesOnly=yes "$@"
	else
		ssh "$@"
	fi
}

# Leaf's own check (xylem/stage-xylem.sh), kept in step with it. Yabadabadoo's
# 32-bit RetroArch runs via ld-linux-armhf.so.3 --argv0 retroarch, so BusyBox
# pidof sees only ld-linux-armhf.so.3: /proc/*/cmdline is read for it.
# shellcheck disable=SC2016 # the unit's shell expands it
running=$(ssh_ '
	pids=$(pidof retroarch PPSSPPSDL flycast dsperate drastic64 mupen64plus yabasanshiro 2>/dev/null || true)
	nl="
"
	for c in /proc/[0-9]*/cmdline; do
		[ -r "$c" ] || continue
		args=$(tr "\0" "\n" < "$c" 2>/dev/null) || continue
		a0=${args%%"$nl"*}
		case $a0 in
		*ld-linux-armhf.so.3)
			case "$nl$args$nl" in
			*"${nl}retroarch${nl}"*|*"/retroarch${nl}"*)
				p=${c#/proc/}; pids="$pids ${p%/cmdline}"
				;;
			esac
			;;
		esac
	done
	echo $pids
')
if [ -n "$running" ]; then
	echo "$host: a game is running (pid $running); quit it first" >&2
	exit 1
fi

ssh_ sh -s << 'EOF'
set -u
R=/usr/sbin/xylem-radio
S=/etc/init.d/S50pulseaudio
export HOME=/run/xylem-radio
pass=0 fail=0
check() { if eval "$2"; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1"; fi; }
mods() { timeout -s KILL 3 pactl list short modules 2> /dev/null; }
count() { mods | awk -v m="$1" '$2 == m' | wc -l; }
answers() { timeout -s KILL 3 pactl info > /dev/null 2>&1; }
now() { cut -d' ' -f1 /proc/uptime; }
since() { awk -v a="$1" -v b="$(now)" 'BEGIN { printf "%.1f", b - a }'; }
was=$($R bluetooth status)

echo "== 1. on: the modules, and no A2DP sink to offer"
$R bluetooth on
check "on exits 0" "[ $? = 0 ]"
check "module-bluetooth-policy once" "[ \$(count module-bluetooth-policy) = 1 ]"
check "module-bluetooth-discover once, enable_a2dp_sink=false" \
	"[ \$(count module-bluetooth-discover) = 1 ] && mods | grep module-bluetooth-discover | grep -q enable_a2dp_sink=false"
sleep 2
uuids=$(bluetoothctl show 2> /dev/null | grep UUID)
check "the adapter offers Audio Source" "echo \"\$uuids\" | grep -q 'Audio Source'"
check "the adapter offers no Audio Sink" "! echo \"\$uuids\" | grep -q 'Audio Sink'"

echo "== 2. off and on five times"
pid=$(pidof pulseaudio)
i=0
while [ $i -lt 5 ]; do
	i=$((i + 1))
	t=$(now); $R bluetooth off; off=$(since "$t")
	check "cycle $i: PulseAudio answers after off ($off s)" answers
	t=$(now); $R bluetooth on; echo "     on $(since "$t") s"
done
check "the same PulseAudio" "[ \"\$(pidof pulseaudio)\" = $pid ]"
check "each module once" "[ \$(count module-bluetooth-discover) = 1 ] && [ \$(count module-bluetooth-policy) = 1 ]"

echo "== 3. a stuck PulseAudio: on starts it again"
U=/usr/sbin/xylem-usb-audio posing=
usb_sink() { mods | grep -q "sink_name=leaf_usb"; }
if [ -x $U ]; then
	if ! ls /proc/asound/card*/usbid > /dev/null 2>&1; then
		posing=0
		mkdir -p /tmp/asound
		cp -r /proc/asound/. /tmp/asound/ 2> /dev/null
		echo 0000:0000 > /tmp/asound/card$posing/usbid
		mount --bind /tmp/asound /proc/asound
		grep -v 'leaf_headphones\|device_id=rk817ext' /etc/pulse/xylem.pa > /tmp/xylem.pa
		mount --bind /tmp/xylem.pa /etc/pulse/xylem.pa
		echo "     no USB sound card in: card $posing poses as one"
	fi
	$U scan
	check "leaf_usb is there before" usb_sink
fi
old=$(pidof pulseaudio)
kill -STOP $old
t=$(now); $R bluetooth on; rc=$?; took=$(since "$t")
new=$(pidof pulseaudio)
check "on exits 0" "[ $rc = 0 ]"
check "within 15 s ($took s)" "awk -v t=$took 'BEGIN { exit !(t < 15) }'"
check "a new PulseAudio ($old, now $new)" "[ -n \"$new\" ] && [ \"$new\" != $old ]"
check "it answers, with the modules" "answers && [ \$(count module-bluetooth-discover) = 1 ]"
[ ! -x $U ] || check "leaf_usb is back" usb_sink
check "the radio lock is free" "timeout 15 $R bluetooth off"
if [ -n "$posing" ]; then
	umount /proc/asound && rm -r /tmp/asound
	umount /etc/pulse/xylem.pa && rm /tmp/xylem.pa
	$U remove $posing
	check "leaf_usb is gone with its card" "! usb_sink"
fi

echo "== 4. S50pulseaudio stop on a stuck PulseAudio"
kill -STOP $(pidof pulseaudio)
t=$(now); $S stop; took=$(since "$t")
check "gone within 8 s ($took s)" "! pidof pulseaudio > /dev/null && awk -v t=$took 'BEGIN { exit !(t < 8) }'"
$S start
n=0
while ! answers && [ $n -lt 50 ]; do usleep 100000; n=$((n + 1)); done
check "started again" answers
[ ! -x $U ] || $U scan

[ "$was" = on ] && $R bluetooth on || $R bluetooth off
echo "== $pass passed, $fail failed (Bluetooth $($R bluetooth status), as it was: $was)"
[ $fail = 0 ]
EOF
