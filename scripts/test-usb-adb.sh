#!/bin/sh
# Tests the ADB switch (/usr/sbin/xylem-usb, buildroot/common/rootfs-overlay)
# from the source tree, in a busybox container with stand-ins for ADB's daemon,
# the USB gadget and the port's controller. The cases: on and off with a
# computer's cable; off, on and the cable network's return with an accessory in
# the port, which takes the controller away (USB-C headphones on the MLP1); off
# when the controller refuses the gadget. About 10 s: on tries for 5.
#
#   scripts/test-usb-adb.sh
set -u

if [ "${1:-}" != --inside ]; then
	cd "$(dirname "$0")/.."
	exec docker run --rm -v "$PWD":/src:ro busybox:1.37.0 \
		sh "/src/scripts/${0##*/}" --inside
fi

U=/usr/sbin/xylem-usb G=/t/gadget
mkdir -p /usr/sbin /usr/bin /etc/xylem /t/udc /t/data $G/configs/c.1/ncm.usb0 $G/functions $G/strings/0x409
sed 's,/sys/kernel/config/usb_gadget/xylem,/t/gadget,; s,/sys/class/udc,/t/udc,g; s,/dev/usb-ffs,/t/ffs,; s,/data/xylem,/t/data/xylem,; s,^RUN=.*,RUN=/t/run,; s,/proc/device-tree/model,/t/model,; s,> /dev/kmsg,>> /t/log,g' \
	/src/buildroot/common/rootfs-overlay$U > $U
echo XYLEM_BOARD=mlp1 > /etc/xylem/board; printf 'VERSION_ID=0\nPRETTY_NAME=test\n' > /etc/os-release
echo Test > /t/model; echo 1 > $G/strings/0x409/serialnumber
for c in mountpoint mount umount; do printf '#!/bin/sh\n' > /usr/sbin/$c; done
# ep1 is there while the daemon runs
cat > /usr/sbin/ewdbd <<'EOF'
#!/bin/sh
trap 'rm -f /t/ffs/adb/ep1; exit 0' TERM
: > /t/ffs/adb/ep1
while :; do sleep 0.1; done
EOF
chmod 755 $U /usr/sbin/mountpoint /usr/sbin/mount /usr/sbin/umount /usr/sbin/ewdbd

# The kernel keeps the gadget's UDC when an accessory takes the controller
computer() { : > /t/udc/fcc00000.usb; $U port; }
accessory() { rm -f /t/udc/*; }
network() { [ "$(cat $G/UDC)" = fcc00000.usb ] && [ ! -e $G/configs/c.1/ffs.adb ]; }
adb_out() { [ ! -e $G/configs/c.1/ffs.adb ] && ! pidof ewdbd > /dev/null && [ "$($U adb status)" = off ]; }
pass=0 fail=0
check() {
	if eval "$2"; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1"; fi
}
: > $G/UDC; computer

echo "== 1. a computer's cable"
check "on exits 0" '$U adb on'
check "ADB is in the gadget, and on" '[ -e $G/configs/c.1/ffs.adb ] && [ "$($U adb status)" = on ]'
check "off exits 0" '$U adb off'
check "the network alone" 'network && adb_out'

echo "== 2. off with an accessory in"
$U adb on; accessory
check "off exits 0" '$U adb off'
check "ADB is out, and off" 'adb_out'
computer
check "the network is back with the computer" 'network'

echo "== 3. on with an accessory in"
accessory
check "off when off already exits 0" '$U adb off'
check "on exits 1" '! $U adb on 2> /dev/null'
check "ADB is out, and off" 'adb_out'
computer
check "the network is back with the computer" 'network'

echo "== 4. a controller that refuses the gadget"
rm $G/UDC; mkdir $G/UDC
check "off exits 1" '! $U adb off 2> /dev/null'

echo "== $pass passed, $fail failed"
[ $fail = 0 ]
