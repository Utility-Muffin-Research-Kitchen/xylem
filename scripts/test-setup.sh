#!/bin/sh
# Tests the setup file and SSH switch (/usr/sbin/xylem-setup and
# /usr/sbin/xylem-ssh, buildroot/common/rootfs-overlay) from the source tree, in a busybox container with /data and the LEAF drive as tmpfs
# mounts and stand-ins for dropbear and dropbearkey. The cases are a tester's:
# nothing on the card (SSH off), a key alone (with Windows line ends, a
# byte-order mark and a Mac's ._ file), the next boot (SSH back, the same host
# key), the setup file's hostname and ssh=off, a bad hostname, a private key
# copied by mistake, keys with options, and the app's on and off; the cable
# number (cable=NN), with a stand-in for S10usbgadget's restart, on a board
# whose board file gives 61 (the MLP1's) and one whose file gives 60 (the RG
# DS Plus's). From Green Genes' gg-test-setup.sh.
#
#   scripts/test-setup.sh
#
# What dropbear itself does with the keys is checked on a unit.
set -u

if [ "${1:-}" != --inside ]; then
	cd "$(dirname "$0")/.."
	exec docker run --rm --tmpfs /data --tmpfs /mnt/sdcard -v "$PWD":/src:ro busybox:1.37.0 \
		sh "/src/scripts/${0##*/}" --inside
fi

cp /src/buildroot/common/rootfs-overlay/usr/sbin/xylem-setup \
	/src/buildroot/common/rootfs-overlay/usr/sbin/xylem-ssh /usr/sbin/
# Stand-ins: dropbearkey writes a key file; dropbear forks, writes its pid
# file (-P) and sleeps, recording its arguments
cat > /usr/sbin/dropbearkey <<'EOF'
#!/bin/sh
case "$1" in
-t) echo "fake-$2-key" > "$4"; chmod 600 "$4" ;;
-y) echo "Public key portion is:"; echo "ssh-ed25519 AAAAfake root@x"; echo "Fingerprint: SHA256:fakefingerprint" ;;
esac
EOF
cat > /usr/sbin/dropbear <<'EOF'
#!/bin/sh
echo "$@" > /tmp/dropbear.args
pidf=
while [ $# -gt 0 ]; do [ "$1" = -P ] && pidf=$2; shift; done
( sleep 300 & echo $! > "$pidf" ) &
EOF
chmod 755 /usr/sbin/dropbearkey /usr/sbin/dropbear
: > /dev/kmsg; mkdir -p /run
CARD=/mnt/sdcard
pass=0 fail=0
check() {
	if eval "$2"; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1"; fi
}

echo "== 1. out of the box: nothing on the card, nothing on /data"
xylem-setup boot
check "SSH off by default" '[ "$(xylem-ssh status)" = off ]'
check "no dropbear running" '[ ! -s /run/dropbear.pid ]'
check "no log on the card" '[ ! -e $CARD/xylem.log ]'

echo "== 2. a key alone, CRLF and a BOM, plus a Mac ._ file"
printf '\357\273\277ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIabc+def/123= helaas@mac\r\n# a comment\r\n' > $CARD/authorized_keys
echo junk > $CARD/._authorized_keys
xylem-setup boot
check "SSH on" '[ "$(xylem-ssh status)" = on ]'
check "key copied without CR/BOM" '[ "$(cat /data/xylem/ssh/authorized_keys)" = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIabc+def/123= helaas@mac" ]'
check "keys 600, dir 700" '[ "$(stat -c %a /data/xylem/ssh/authorized_keys)" = 600 ] && [ "$(stat -c %a /data/xylem/ssh)" = 700 ]'
check "card files gone" '[ ! -e $CARD/authorized_keys ] && [ ! -e $CARD/._authorized_keys ]'
check "dropbear running with -R -s -D" 'kill -0 $(cat /run/dropbear.pid) && grep -q -- "-R -s -D /data/xylem/ssh -P /run/dropbear.pid -p 22" /tmp/dropbear.args'
check "host key made" '[ -s /data/xylem/ssh/dropbear_ed25519_host_key ]'
check "log says so" 'grep -q "1 SSH key(s) for root from authorized_keys" $CARD/xylem.log && grep -q "setup: SSH on" $CARD/xylem.log'
xylem-ssh info > /tmp/info
check "info" 'grep -qx state=on /tmp/info && grep -qx running=yes /tmp/info && grep -qx keys=1 /tmp/info && grep -qx fingerprint=SHA256:fakefingerprint /tmp/info && grep -qx port=22 /tmp/info'

echo "== 3. next boot: no files, SSH comes back, the same host key"
kill $(cat /run/dropbear.pid); rm -f /run/dropbear.pid
before=$(cat /data/xylem/ssh/dropbear_ed25519_host_key)
xylem-setup boot
check "dropbear started at boot" 'kill -0 $(cat /run/dropbear.pid)'
check "host key kept" '[ "$(cat /data/xylem/ssh/dropbear_ed25519_host_key)" = "$before" ]'

echo "== 4. setup file: hostname, ssh=off, unknown key, bad line"
printf 'hostname = mlp1-helaas\r\nSSH=Off\ncolour=green\nnonsense\n' > $CARD/xylem-setup.txt
xylem-setup boot
check "hostname kept on /data" '[ "$(cat /data/xylem/hostname)" = mlp1-helaas ]'
check "SSH off" '[ "$(xylem-ssh status)" = off ] && [ ! -s /run/dropbear.pid ]'
check "setup file gone" '[ ! -e $CARD/xylem-setup.txt ]'
check "bad line logged" 'grep -q "\"nonsense\" isn'"'"'t key=value" $CARD/xylem.log'
check "keys kept" '[ -s /data/xylem/ssh/authorized_keys ]'

echo "== 5. a bad hostname; a private key as authorized_keys.txt"
printf 'hostname=-bad_name-\n' > $CARD/xylem-setup.txt
printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\n-----END OPENSSH PRIVATE KEY-----\n' > $CARD/authorized_keys.txt
xylem-setup boot
check "hostname unchanged" '[ "$(cat /data/xylem/hostname)" = mlp1-helaas ]'
check "private key deleted from the card" '[ ! -e $CARD/authorized_keys.txt ]'
check "private key not used, old keys kept" 'grep -q helaas@mac /data/xylem/ssh/authorized_keys'
check "log says private key" 'grep -q "held a private key" $CARD/xylem.log'
check "SSH still off" '[ "$(xylem-ssh status)" = off ]'

echo "== 6. keys with options and two types; ssh=on in the file"
printf 'from="10.61.0.0/24" ssh-ed25519 AAAAC3NzaKEY1 a@b\necdsa-sha2-nistp256 AAAAE2VjKEY2 c@d\nnot a key\n' > $CARD/authorized_keys
printf 'ssh=on\n' > $CARD/xylem-setup.txt
xylem-setup boot
check "two keys" '[ "$(grep -c . /data/xylem/ssh/authorized_keys)" = 2 ]'
check "SSH on" '[ "$(xylem-ssh status)" = on ] && kill -0 $(cat /run/dropbear.pid)'

echo "== 7. xylem-ssh off then on, as the app would"
xylem-ssh off
check "off stops it" '[ ! -s /run/dropbear.pid ] && [ "$(xylem-ssh status)" = off ]'
xylem-ssh on
check "on starts it" 'kill -0 $(cat /run/dropbear.pid) && [ "$(xylem-ssh status)" = on ]'
xylem-ssh bogus 2> /dev/null; check "usage exits 2" '[ $? = 2 ]'

echo "== 8. the cable number, on a board whose file gives 61 (the MLP1's)"
mkdir -p /etc/xylem; echo XYLEM_CABLE=61 > /etc/xylem/board
# S10usbgadget's stand-in: records the call and, as the real one, puts the
# number the data partition holds into /run/xylem/cable
cat > /tmp/fake-gadget <<'EOF2'
#!/bin/sh
echo "$1" >> /tmp/gadget.calls
n=$(cat /data/xylem/cable 2> /dev/null || echo 61)
echo "10.$n.0.1" > /run/xylem/cable
[ ! -e /tmp/gadget.fail ]
EOF2
chmod 755 /tmp/fake-gadget
export XYLEM_GADGET_INIT=/tmp/fake-gadget
mkdir -p /run/xylem; echo 10.61.0.1 > /run/xylem/cable; : > /tmp/gadget.calls
calls() { grep -c . /tmp/gadget.calls; }
printf 'cable=63\n' > $CARD/xylem-setup.txt
xylem-setup boot
check "cable 63 kept on /data" '[ "$(cat /data/xylem/cable)" = 63 ]'
check "the cable restarted once" '[ "$(calls)" = 1 ] && [ "$(cat /tmp/gadget.calls)" = restart ]'
check "now at 10.63.0.1" '[ "$(cat /run/xylem/cable)" = 10.63.0.1 ]'
check "log says so" 'grep -q "setup: cable network 10.63.0.1 (the computer is 10.63.0.2)" $CARD/xylem.log'
printf 'Cable = 63\r\n' > $CARD/xylem-setup.txt
xylem-setup boot
check "the same number: no restart" '[ "$(calls)" = 1 ] && grep -q "cable network 10.63.0.1 (already)" $CARD/xylem.log'
for bad in 60 62 100 6 abc 63x; do
	printf 'cable=%s\n' "$bad" > $CARD/xylem-setup.txt
	xylem-setup boot
done
check "60, 62, 100, 6, abc, 63x refused; 63 kept" '[ "$(cat /data/xylem/cable)" = 63 ] && [ "$(calls)" = 1 ]'
check "60 and 62 named as other devices'" '[ "$(grep -c "is another device" $CARD/xylem.log)" = 2 ]'
check "the others logged" '[ "$(grep -c "cable is 61 or 63 to 99, not" $CARD/xylem.log)" = 4 ]'
printf 'cable=61\n' > $CARD/xylem-setup.txt
xylem-setup boot
check "61: back to the default" '[ "$(cat /data/xylem/cable)" = 61 ] && [ "$(cat /run/xylem/cable)" = 10.61.0.1 ] && [ "$(calls)" = 2 ]'
touch /tmp/gadget.fail
printf 'cable=99\n' > $CARD/xylem-setup.txt
xylem-setup boot
check "a failed restart: from the next start" '[ "$(cat /data/xylem/cable)" = 99 ] && grep -q "cable network 10.99.0.1 from the next start" $CARD/xylem.log'
rm -f /tmp/gadget.fail

echo "== 9. a board with its own cable number (XYLEM_CABLE=60 in the board file)"
echo XYLEM_CABLE=60 > /etc/xylem/board
rm -f /data/xylem/cable; echo 10.60.0.1 > /run/xylem/cable; : > /tmp/gadget.calls
printf 'cable=61\n' > $CARD/xylem-setup.txt
xylem-setup boot
check "61 refused there, as the MLP1's" '[ ! -e /data/xylem/cable ] && [ "$(calls)" = 0 ] && grep -q "cable 61 is another device.s (61 the MLP1, 62 the RG DS); use 60 or 63 to 99" $CARD/xylem.log'
printf 'cable=64\n' > $CARD/xylem-setup.txt
xylem-setup boot
check "64 taken" '[ "$(cat /data/xylem/cable)" = 64 ] && [ "$(cat /run/xylem/cable)" = 10.64.0.1 ]'
printf 'cable=60\n' > $CARD/xylem-setup.txt
xylem-setup boot
check "60: back to its own" '[ "$(cat /data/xylem/cable)" = 60 ] && [ "$(cat /run/xylem/cable)" = 10.60.0.1 ] && [ "$(calls)" = 2 ]'
printf 'cable=7\n' > $CARD/xylem-setup.txt
xylem-setup boot
check "a bad number names its own" 'grep -q "cable is 60 or 63 to 99, not \"7\"" $CARD/xylem.log'
rm -f /etc/xylem/board

echo "== log on the card:"; cat $CARD/xylem.log
echo "== $pass passed, $fail failed"
[ "$fail" = 0 ]
