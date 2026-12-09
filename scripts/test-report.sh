#!/bin/sh
# Tests the debug report (/usr/sbin/xylem-report,
# buildroot/common/rootfs-overlay) from the source tree, in a busybox
# container with /data and the LEAF drive as tmpfs mounts, a pstore folder of
# its own, and stand-ins for dmesg and xylem-ssh. The boots are a tester's: one
# after a power-off (no log of the boot before), one after a restart, one
# after a kernel panic, and the boots after it (the panic kept, told once).
#
#   scripts/test-report.sh
#
# What the unit itself reads (the boot ROM record, the cards, the Wi-Fi chip)
# is checked on a unit. From Green Genes' gg-test-report.sh.
set -u

if [ "${1:-}" != --inside ]; then
	cd "$(dirname "$0")/.."
	exec docker run --rm --tmpfs /data --tmpfs /mnt/sdcard -v "$PWD":/src:ro busybox:1.37.0 \
		sh "/src/scripts/${0##*/}" --inside
fi

cp /src/buildroot/common/rootfs-overlay/usr/sbin/xylem-report /usr/sbin/
# An MLP1's board file, then another board's (below)
mkdir -p /etc/xylem; echo XYLEM_BOARD=mlp1 > /etc/xylem/board
# Stand-ins, ahead of busybox's in xylem-report's PATH
cat > /usr/sbin/dmesg <<'EOF2'
#!/bin/sh
echo "[    0.297550] xylem-poweron: on=0x80 off=0x08: starting"
echo "[    2.000000] storage: games partition wasn't unmounted cleanly; checking it"
echo "[    9.000000] wlan0: authenticate with 3c:84:6a:12:ab:CD (local address=02:61:78:01:00:01)"
EOF2
cat > /usr/sbin/xylem-ssh <<'EOF2'
#!/bin/sh
printf 'state=on\nrunning=yes\nport=22\nkeys=1\nfingerprint=SHA256:fakefingerprint\n'
EOF2
chmod 755 /usr/sbin/dmesg /usr/sbin/xylem-ssh
: > /dev/kmsg
export XYLEM_PSTORE=/tmp/pstore XYLEM_RUN=/run/xylem
mkdir -p $XYLEM_PSTORE $XYLEM_RUN
# The release's own os-release, whose NAME once overwrote the script's
printf 'NAME="xylem"\nPRETTY_NAME="xylem beta1 for Leaf"\nBUILD_ID=abc1234\n' > /etc/os-release
echo 10.63.0.1 > $XYLEM_RUN/cable
CARD=/mnt/sdcard REPORT=/mnt/sdcard/xylem-report.txt
mkdir -p $CARD/.system/leaf/platforms/mlp1/launcher
printf 'version=2026-12-07-gabc1234\nbuild=1\n' > $CARD/.system/leaf/platforms/mlp1/launcher/xylem-release
pass=0 fail=0
check() {
	if eval "$2"; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1"; fi
}
has() { grep -qF -- "$1" $REPORT; }
console() { printf '[    1.0] Booting Linux\n[ 50.0] usb0: HOST MAC 02:61:78:01:00:02\n[ 60.0] %s\n' "$1" > $XYLEM_PSTORE/console-ramoops-0; }

echo "== 1. after a power-off: pstore empty"
export XYLEM_BOOT_ID=boot0001
xylem-report write $CARD
check "report written" '[ -s $REPORT ] && [ ! -e $CARD/.xylem-report.txt.tmp ]'
for s in "== Software" "== How it booted" "== How the boot before ended" "== Device" "== Cards" "== SSH and the cable" "== Display" "== Leaf's logs" "== This boot's kernel log"; do
	check "section $s" 'has "$s"'
done
check "Leaf's version" 'has "Leaf: 2026-12-07-gabc1234"'
check "the OS's version" 'has "OS: xylem beta1 for Leaf (build abc1234)"'
check "power on/off from xylem-poweron" 'has "Power on/off: on=0x80 off=0x08: starting"'
check "no log of the boot before" 'has "No log of it: the power was off"'
check "nothing kept" '[ ! -e /data/xylem/last-boot ]'
check "SSH and cable" 'has "SSH state: on" && has "SSH keys: 1" && has "unit at 10.63.0.1, the computer at 10.63.0.2"'
check "storage lines" 'has "storage: games partition"'
check "MACs masked" '! grep -qiE "([0-9a-f]{2}:){5}[0-9a-f]{2}" $REPORT && has "authenticate with xx:xx:xx:xx:xx:xx"'
check "no hostname" '! grep -qF "$(hostname)" $REPORT'

echo "== 2. after a restart: the boot before's log"
export XYLEM_BOOT_ID=boot0002
console "the last line before the restart"
xylem-report keep
check "kept on /data" '[ -s /data/xylem/last-boot/console-ramoops-0 ] && grep -q "boot boot0002" /data/xylem/last-boot/saved'
xylem-report write $CARD
check "told: a restart" 'has "By a restart, the reset button or a hang"'
check "its last lines" 'has "the last line before the restart"'
check "its kernel log, masked" 'has "== The boot before: kernel log" && has "HOST MAC xx:xx:xx:xx:xx:xx"'
check "kept once a boot" '[ ! -e /data/xylem/last-boot.1 ]'

echo "== 3. after a kernel panic"
export XYLEM_BOOT_ID=boot0003
console "Kernel panic - not syncing: sysrq triggered crash"
printf 'Panic#1 Part1\n<0>[ 70.0] Kernel panic - not syncing: sysrq triggered crash\n' > $XYLEM_PSTORE/dmesg-ramoops-0
xylem-report write $CARD
check "told: a panic" 'has "In a kernel panic or oops"'
check "the panic record" 'has "== The boot before: panic (dmesg-ramoops-0)" && has "Panic#1 Part1"'
check "the panic kept apart too" '[ -e /data/xylem/last-panic/dmesg-ramoops-0 ]'
check "the panic deleted from pstore once kept" '[ ! -e $XYLEM_PSTORE/dmesg-ramoops-0 ] && [ -e /data/xylem/last-boot/dmesg-ramoops-0 ]'
check "the restart's set turned .1" 'grep -q "boot boot0002" /data/xylem/last-boot.1/saved'

echo "== 4. the boot after: the panic told once, kept as an earlier boot's"
export XYLEM_BOOT_ID=boot0004
console "a quiet boot"
xylem-report write $CARD
check "told: a restart" 'has "By a restart, the reset button or a hang"'
check "the earlier panic mentioned" 'has "An earlier boot ended in a panic (kept" && has "== An earlier boot'"'"'s panic"'
check "the panic not told as the boot before's" '! has "== The boot before: panic"'
check "earlier boots' last lines" 'has "The two boots before that are kept too" && has "== An earlier boot (ended before" && has "Kernel panic - not syncing"'

echo "== 5. two more boots: three sets kept"
for b in boot0005 boot0006; do
	export XYLEM_BOOT_ID=$b
	console "boot before $b"
	xylem-report keep
done
check "last-boot, .1, .2, no .3" '[ -d /data/xylem/last-boot.2 ] && [ ! -e /data/xylem/last-boot.3 ] && grep -q boot0006 /data/xylem/last-boot/saved && grep -q boot0004 /data/xylem/last-boot.2/saved'
export XYLEM_BOOT_ID=boot0007
console "boot before boot0007"
xylem-report write $CARD
check "the panic outlives the boots after it" '[ ! -e /data/xylem/last-boot.3 ] && has "An earlier boot ended in a panic (kept" && has "Panic#1 Part1"'

echo "== 6. a second panic: two kept, the newest first"
export XYLEM_BOOT_ID=boot0008
console "Kernel panic - the second"
printf 'Panic#2 Part1\n' > $XYLEM_PSTORE/dmesg-ramoops-0
xylem-report keep
check "last-panic and last-panic.1" 'grep -q "Panic#2" /data/xylem/last-panic/dmesg-ramoops-0 && grep -q "Panic#1" /data/xylem/last-panic.1/dmesg-ramoops-0'
export XYLEM_BOOT_ID=boot0009
console "after the second"
xylem-report write $CARD
check "both panics told, neither twice" '[ "$(grep -c "^== An earlier boot'"'"'s panic" $REPORT)" = 2 ] && ! has "== The boot before: panic"'
xylem-report write /nonexistent 2> /dev/null; check "write without a folder exits 2" '[ $? = 2 ]'

echo "== another board: Leaf's folders by the board file's XYLEM_BOARD"
check "an MLP1's logs folder, with its board file" 'has ".userdata/mlp1/logs/"'
mkdir -p $CARD/.system/leaf/platforms/rgdsplus/launcher
echo XYLEM_BOARD=rgdsplus > /etc/xylem/board
printf 'version=2026-12-08-gdef5678\nbuild=2\n' > $CARD/.system/leaf/platforms/rgdsplus/launcher/xylem-release
xylem-report write $CARD
check "that board's Leaf" 'has "Leaf: 2026-12-08-gdef5678" && ! has "Leaf: 2026-12-07-gabc1234"'
check "that board's logs folder" 'has ".userdata/rgdsplus/logs/" && ! has ".userdata/mlp1/logs/"'
rm -f /etc/xylem/board

echo "== $pass passed, $fail failed"
[ "$fail" = 0 ]
