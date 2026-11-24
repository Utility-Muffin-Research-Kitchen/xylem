#!/bin/sh
# Warm reboots over SSH, one line per boot, to see whether the boot chain
# comes back every time and, when it doesn't, where it stopped.
#
#   scripts/reboot-soak.sh [-n 100] [-w 60] [-c cmd] [-o file] [-1] host
#
# Each round runs -c's command on the unit if there is one (to load it the
# way the failing boots were loaded: a GPU mode for the next boot, a
# benchmark), notes the SoC's temperature, runs `reboot`, waits for a new
# boot id, then reads:
#
# - the boot trail's report, /proc/device-tree/chosen/xylem,trail, which
#   U-Boot writes from its record of each boot (u-boot/0031): this boot's
#   number, and "good" or where each of the two boots before it stopped. A
#   number that jumps by more than one means boots in between that reset by
#   themselves, and a good boot whose SPL or U-Boot retried a read or
#   stepped the bus down is noted "retried";
# - /chosen/xylem,lastlog when there is one: the log of a kernel that died
#   before ramoops kept it;
# - the command line's xylem.script, last, cycled, mmc, tune and kload;
# - the boot screen's readout (init and SSH from U-Boot's start), and the
#   sampling phase Linux tuned the card to;
# - how the boot before ended, from pstore (console-ramoops-0's last line);
# - SD card errors in the kernel log (a CRC error on a read at SDR104 costs
#   the controller's whole data timeout, about 0.11 s, before the retry).
#
# A unit that isn't back within the wait (-w seconds) is stuck: the script
# says so and waits for it, for as long as it takes. Press reset (not a long
# press of the power button: RAM keeps the trail through a reset, not
# through a power-off). When it's back, the report of that boot says where
# the stuck one stopped; the script writes it down and carries on, or stops
# there with -1.
#
# Run it only with the person who presses reset knowing it runs: every
# stuck boot needs them at the unit.
#
# The log goes to local/soak-<date>-<host>.log (-o to change it): one line
# per boot, then the full report of every boot that wasn't all good, which
# also goes to <log>-details.log as the soak runs; for a boot that reset by
# itself or got stuck, with the whole pstore console of that boot. What -c's
# command prints goes to <log>-pre.log, under the boot it ran on. SSH as
# root with the key in XYLEM_SSH_KEY if set, else ssh's own choice. No
# host-key check: dropbear's keys are on a tmpfs, new every boot.
set -eu

n=100
wait_s=60
out=
stop_on_stuck=0
pre=
while getopts n:w:c:o:1 opt; do
	case $opt in
	n) n=$OPTARG ;;
	w) wait_s=$OPTARG ;;
	c) pre=$OPTARG ;;
	o) out=$OPTARG ;;
	1) stop_on_stuck=1 ;;
	*) echo "usage: $0 [-n count] [-w seconds] [-c cmd] [-o file] [-1] host" >&2; exit 2 ;;
	esac
done
shift $((OPTIND - 1))
host=${1:?usage: $0 [-n count] [-w seconds] [-c cmd] [-o file] [-1] host}

repo=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$repo/local"
[ -n "$out" ] || out="$repo/local/soak-$(date +%Y%m%d-%H%M)-$host.log"

ssh_() {
	set -- -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no \
		-o LogLevel=ERROR -o BatchMode=yes \
		-o ConnectTimeout=2 -o ServerAliveInterval=2 -o ServerAliveCountMax=2 \
		root@"$host" "$@"
	if [ -n "${XYLEM_SSH_KEY:-}" ]; then
		ssh -i "$XYLEM_SSH_KEY" -o IdentitiesOnly=yes "$@"
	else
		ssh "$@"
	fi
}

now() { perl -MTime::HiRes=time -e 'printf "%.2f\n", time'; }
boot_id() { ssh_ 'cat /proc/sys/kernel/random/boot_id' 2>/dev/null || true; }

# Wait for a boot id other than $1, up to $2 seconds (0: no limit)
wait_new_boot() {
	start=$(now)
	while :; do
		id=$(boot_id)
		if [ -n "$id" ] && [ "$id" != "$1" ]; then
			echo "$id"
			return 0
		fi
		if [ "$2" -gt 0 ] && [ "$(perl -e "print $(now) - $start > $2 ? 1 : 0")" = 1 ]; then
			return 1
		fi
		sleep 1
	done
}

# Everything about the boot that's running, as "key<TAB>value" lines
read_boot() {
	ssh_ '
		t=/proc/device-tree/chosen/xylem,trail
		l=/proc/device-tree/chosen/xylem,lastlog
		printf "trail\t%s\n" "$( [ -r $t ] && tr -d "\000" < $t || echo -)"
		[ -r $l ] && printf "lastlog\t%s\n" "$(tr -d "\000" < $l)"
		for f in $(cat /proc/cmdline); do
			case $f in xylem.script=*|xylem.last=*|xylem.cycled=*|xylem.mmc=*|xylem.tune=*|xylem.kload=*)
				k=${f%%=*}; printf "%s\t%s\n" "${k#xylem.}" "${f#*=}" ;;
			esac
		done
		printf "readout\t%s\n" "$(dmesg | sed -n "s/.*xylem-splash: from U-Boot start: //p" | tail -n 1)"
		printf "pstore\t%s\n" "$(tail -n 1 /sys/fs/pstore/console-ramoops-0 2>/dev/null | sed "s/^\[[ 0-9.]*\] //")"
		printf "lphase\t%s\n" "$(dmesg | sed -n "s/.*fe2b0000.mmc: Successfully tuned phase to //p" | tail -n 1)"
		printf "mmcerr\t%s\n" "$(dmesg | grep -i mmc | grep -i -E "error|timeout|fail|retun|crc|bad|stuck|even though" | sed "s/^\[[ 0-9.]*\] //" | tr "\n" "|")"
	' 2>/dev/null
}

field() { printf '%s\n' "$1" | awk -F '\t' -v k="$2" '$1 == k { sub(/^[^\t]*\t/, ""); print; exit }'; }

log() { printf '%s\n' "$*" | tee -a "$out"; }

log "# $host, $(date '+%Y-%m-%d %H:%M'), $n warm reboots, before each: ${pre:-nothing}"
log "# boot	trail#	degC	secs	script	last	cycled	init	ssh	lphase	before	mmc errors"
id=$(boot_id)
[ -n "$id" ] || { echo "no answer from $host" >&2; exit 1; }
prev_seq=
stuck=0
hidden=0
details="${out%.log}-details.log"
: > "$details"

i=1
while [ "$i" -le "$n" ]; do
	# -c's command runs on the boot just read (boot i - 1); what it prints
	# goes to <log>-pre.log under that boot's number
	if [ -n "$pre" ]; then
		{
			echo "## boot $((i - 1)) (trail ${prev_seq:--})"
			ssh_ "$pre" 2>&1
		} >> "${out%.log}-pre.log" || true
	fi
	# the SoC's hottest zone as the reboot starts, in degrees
	deg=$(ssh_ 'cat /sys/class/thermal/thermal_zone*/temp' 2>/dev/null | sort -n | tail -n 1)
	deg=${deg:+$((deg / 1000))}
	t0=$(now)
	ssh_ 'reboot' >/dev/null 2>&1 || true
	note=
	if ! newid=$(wait_new_boot "$id" "$wait_s"); then
		stuck=$((stuck + 1))
		log "# boot $i: not back after ${wait_s} s, stuck ($stuck so far). Press reset; waiting."
		printf '\a' >&2
		newid=$(wait_new_boot "$id" 0)
		note=after-reset
	fi
	id=$newid
	secs=$(perl -e "printf '%.1f', $(now) - $t0")
	sleep 2		# rcS done, S99bootdone has cleared the boot mark
	b=$(read_boot)
	trail=$(field "$b" trail)
	seq=$(printf '%s\n' "$trail" | sed -n 's/^boot \([0-9]*\).*/\1/p')
	if [ -n "$prev_seq" ] && [ -n "$seq" ] && [ "$seq" -gt $((prev_seq + 1)) ] && [ -z "$note" ]; then
		hidden=$((hidden + seq - prev_seq - 1))
		note=reset-by-itself
	fi
	prev_seq=$seq
	# A good boot whose SPL or U-Boot retried a read or stepped the bus
	# down says so in the report's last part (the boot just before this
	# one): noted on its line, and its report in the details
	case "${trail##*;}" in *retried*|*stepped*) note=${note:-retried} ;; esac
	readout=$(field "$b" readout)
	init=$(printf '%s\n' "$readout" | sed -n 's/.*init \([0-9.]*\).*/\1/p')
	sshup=$(printf '%s\n' "$readout" | sed -n 's/.*ssh \([0-9.]*\).*/\1/p')
	log "$i	${seq:--}	${deg:--}	$secs	$(field "$b" script)	$(field "$b" last)	$(field "$b" cycled)	${init:--}	${sshup:--}	$(field "$b" lphase)	$(field "$b" pstore | cut -c1-40)	$(field "$b" mmcerr | cut -c1-120)${note:+	$note}"
	# A panic shows in pstore's last line (the first boot of a soak has
	# no number before it to compare with)
	case "$(field "$b" pstore)" in
	*"Rebooting in"*|*"Kernel panic"*) note=${note:-panic} ;;
	esac
	stopped=
	case "$trail" in *stopped*|-|"") stopped=1 ;; esac
	if [ -n "$stopped" ] || [ -n "$note" ]; then
		{
			echo "## boot $i (trail $seq)${note:+, $note}"
			echo "$trail"
			ll=$(field "$b" lastlog)
			[ -z "$ll" ] || echo "lastlog: $ll"
			# The boot before this one reset by itself, panicked or got
			# stuck: its whole console, as ramoops kept it (a crash's
			# PC, with exception-trace or print-fatal-signals on). A
			# stuck boot can be one the trail calls good: it got to
			# Linux and was stuck there.
			if [ -n "$note" ]; then
				echo "pstore (the boot before):"
				ssh_ 'cat /sys/fs/pstore/console-ramoops-0' 2>/dev/null |
					sed 's/^/  /'
			fi
			echo "mmc: $(field "$b" mmc) tune: $(field "$b" tune) kload: $(field "$b" kload)"
		} >> "$details"
	fi
	if [ "$note" = after-reset ] && [ "$stop_on_stuck" = 1 ]; then
		break
	fi
	i=$((i + 1))
done

{
	echo "# $((i > n ? n : i)) boots: $stuck stuck, $hidden reset by themselves (from the trail's numbers)"
	cat "$details"
} | tee -a "$out"
echo "log: $out"
