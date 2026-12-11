#!/bin/sh
# Boots over SSH, one row per boot, and the median of each field: the numbers
# a change's boot cost is weighed by. From Green Genes' gg-boots.sh.
#
#   scripts/boots.sh [-n 10] [-l label] [-c] host
#
# Each round reboots the unit, waits for it to answer with a new boot id, and
# reads back the boot screen's readout (the "xylem-splash: from U-Boot
# start:" line in the kernel log) plus any stamps the boot left ("xylem-mark:"
# lines, or Green Genes' "ggmark:"), all in seconds from U-Boot's start. It
# also notes which boot script ran (xylem.script=) and whether the boot before
# was unfinished (xylem.last=), so a boot through the fallback is visible in
# the table.
#
# -c: cold boots. Each round switches the unit off (poweroff) and waits, for
# up to five minutes, for a person to press the power button. That is the
# boot a user gets: a warm reboot skips the PMIC's power-on and may find the
# card already set up. The readout still counts from U-Boot's start, so what
# comes before it (the boot ROM, DDR init and the first stage) isn't in these
# numbers either way.
#
# Writes local/boots/<date>-<host>-<label>.tsv and prints the medians, with
# each field's smallest and largest value. A warm round that doesn't answer
# within 90 s stops the run: press reset and look at /sys/fs/pstore.
#
# SSH: root, with the key in XYLEM_SSH_KEY if set (else ssh's own choice). No
# host-key check: dropbear's host key is new at every boot until the key is
# kept on the card, so there is nothing to pin. The link is the USB cable.
# The unit needs a development image (make DEV=1) to be reached at all.
set -eu

n=10
label=run
cold=
while getopts n:l:c opt; do
	case $opt in
	n) n=$OPTARG ;;
	l) label=$OPTARG ;;
	c) cold=1 ;;
	*) echo "usage: $0 [-n count] [-l label] [-c] host" >&2; exit 2 ;;
	esac
done
shift $((OPTIND - 1))
host=${1:?usage: $0 [-n count] [-l label] [-c] host}

repo=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$repo/local/boots"
out="$repo/local/boots/$(date +%Y%m%d-%H%M)-$host-$label.tsv"

ssh_() {
	set -- -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no \
		-o LogLevel=ERROR -o BatchMode=yes \
		-o ConnectTimeout=3 -o ServerAliveInterval=2 -o ServerAliveCountMax=2 \
		root@"$host" "$@"
	if [ -n "${XYLEM_SSH_KEY:-}" ]; then
		ssh -i "$XYLEM_SSH_KEY" -o IdentitiesOnly=yes "$@"
	else
		ssh "$@"
	fi
}

# The readout and stamps as "name value" pairs, one per line
readout() {
	ssh_ 'dmesg' | awk '
		/xylem-splash: from U-Boot start:/ { s = $0; sub(/.*from U-Boot start: /, "", s); line = s }
		/(xylem-mark|ggmark): / { g = $0; sub(/.*(xylem-mark|ggmark): /, "", g); marks = marks g "\n" }
		END {
			n = split(line, f, /, /)
			for (i = 1; i <= n; i++) { split(f[i], kv, / /); print kv[1], kv[2] }
			printf "%s", marks
		}'
	ssh_ 'tr " " "\n" < /proc/cmdline' | sed -n -E 's/^xylem\.(script|last)=(.*)/\1 \2/p' |
		awk '{ print $1, ($2 == "" ? "-" : $2) }'
	# U-Boot's own records (u-boot/0018: "name=us;" in one property): when
	# U-Boot proper began (board_init_f) and when it started the kernel, on
	# the counter. On a board where nothing of ours runs before U-Boot,
	# board_init_f says how long after the counter's zero U-Boot began.
	ssh_ 'cat /proc/device-tree/bootstage/records 2>/dev/null' | tr ';' '\n' | awk -F= '
		$2 ~ /^[0-9]+$/ && ($1 == "board_init_f" || $1 == "start_kernel") { printf "%s %.3f\n", $1, $2 / 1e6 }'
	# The boot flag, which the boot clears once it is through (S99bootdone,
	# or a frontend's start): still set here, 2 s after SSH, means it hadn't
	# got there, and the next boot will take this one for unfinished
	echo "flag $(ssh_ 'devmem 0x30040000 32 2>/dev/null || echo -')"
}

{
	echo "# $host $label, $(date '+%Y-%m-%d %H:%M'), ${cold:+cold boots, }xylem $(git -C "$repo" rev-parse --short HEAD)"
	echo "# $(ssh_ 'uname -r -v')"
	echo "# image: $(ssh_ '. /etc/os-release 2>/dev/null; echo "$NAME $VERSION_ID $BUILD_ID $VARIANT_ID"; cat /etc/gg-release 2>/dev/null' | tr '\n' ' ')"
} > "$out"

header=
for i in $(seq 1 "$n"); do
	old=$(ssh_ 'cat /proc/sys/kernel/random/boot_id')
	if [ -n "$cold" ]; then
		ssh_ 'poweroff' >/dev/null 2>&1 || true
		echo "boot $i: switched off. Wait ten seconds, then press the power button."
		limit=300
	else
		ssh_ 'reboot' >/dev/null 2>&1 || true
		limit=90
	fi
	start=$(date +%s)
	while :; do
		sleep 1
		new=$(ssh_ 'cat /proc/sys/kernel/random/boot_id' 2>/dev/null) || new=
		[ -n "$new" ] && [ "$new" != "$old" ] && break
		if [ $(($(date +%s) - start)) -gt "$limit" ]; then
			echo "boot $i: no answer after $limit s; stopped. Rows so far: $out" >&2
			exit 1
		fi
	done
	# Let rcS finish before reading, as the flag check above needs
	sleep 2
	r=$(readout)
	if [ -z "$header" ]; then
		header=$(printf '%s\n' "$r" | awk '{ printf "%s%s", (NR > 1 ? "\t" : ""), $1 }')
		printf 'boot\t%s\n' "$header" >> "$out"
	fi
	# Columns as in the first boot's header; a stamp a boot lacks reads "-"
	row=$(printf '%s\n' "$r" | awk -v header="$header" '
		{ v[$1] = $2 }
		END { n = split(header, h, "\t"); for (i = 1; i <= n; i++) printf "%s%s", (i > 1 ? "\t" : ""), ((h[i] in v) ? v[h[i]] : "-") }')
	printf '%s\t%s\n' "$i" "$row" >> "$out"
	printf 'boot %s: %s\n' "$i" "$(printf '%s\n' "$r" | tr '\n' ' ')"
done

echo "medians over $n boots ($out):"
awk -F '\t' '
	/^#/ { next }
	!h { for (c = 2; c <= NF; c++) name[c] = $c; cols = NF; h = 1; next }
	{ rows++; for (c = 2; c <= NF; c++) v[c, rows] = $c }
	END {
		for (c = 2; c <= cols; c++) {
			if (v[c, 1] !~ /^[0-9.]+$/) continue
			m = 0
			for (r = 1; r <= rows; r++) if (v[c, r] ~ /^[0-9.]+$/) a[++m] = v[c, r] + 0
			for (x = 1; x <= m; x++) for (y = x + 1; y <= m; y++) if (a[y] < a[x]) { t = a[x]; a[x] = a[y]; a[y] = t }
			med = (m % 2) ? a[(m + 1) / 2] : (a[m / 2] + a[m / 2 + 1]) / 2
			printf "  %-10s %.3f s (min %.3f, max %.3f)\n", name[c], med, a[1], a[m]
		}
	}' "$out" | tee "${out%.tsv}.medians.txt"
