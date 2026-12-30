#!/bin/sh
# Tests inittab's random seed line (buildroot/common/rootfs-overlay/etc/inittab)
# from the source tree: the line itself, run as busybox's init runs it, in a
# busybox container with /data as a tmpfs mount. The kernel's pool is always
# full there, so an MLP1's early boot is played: a stand-in for seedrng that
# marks its seed by a file saying whether the pool is ready, as busybox's does
# by getrandom, and a FIFO as /dev/random, which a reader waits on until the
# test makes the pool ready. The cases: no seed (a card that came with its games
# partition: making one fills the pool), a seed.no-credit (the boot before had
# no seed, or a power cut), a seed.credit, a pool that is full from the start
# (a board with a hardware random generator), a power cut during the wait, and
# a card without a data partition.
#
#   scripts/test-seed.sh
#
# That the pool fills, and when, is checked on a unit.
set -u

if [ "${1:-}" != --inside ]; then
	cd "$(dirname "$0")/.."
	exec docker run --rm --tmpfs /data -v "$PWD":/src:ro busybox:1.37.0 \
		sh "/src/scripts/${0##*/}" --inside
fi

INITTAB=/src/buildroot/common/rootfs-overlay/etc/inittab
SEEDS=/data/xylem/seedrng
READY=/tmp/pool-ready
mkdir -p /usr/sbin
cat > /usr/sbin/seedrng <<'END'
#!/bin/sh
# seedrng -d DIR: takes both seeds, credits seed.credit alone (which fills the
# pool), and leaves a new one, named by whether the pool is ready
[ "$1" = -d ] || exit 1
mkdir -p "$2" && cd "$2" || exit 1
found=none
for f in seed.no-credit seed.credit; do
	[ -f $f ] || continue
	found=$f:$(cat $f)
	rm -f $f
	[ $f != seed.credit ] || { echo "$found" >> /tmp/credited; : > /tmp/pool-ready; }
done
name=seed.no-credit
[ ! -e /tmp/pool-ready ] || name=seed.credit
n=$(($(cat /tmp/count) + 1)); echo $n > /tmp/count
echo $n > $name
echo "$found > $name:$n" >> /tmp/calls
END
chmod 755 /usr/sbin/seedrng
rm -f /dev/random && mkfifo /dev/random
echo 0 > /tmp/count
: > /tmp/credited

pass=0 fail=0
check() {
	if eval "$2"; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1"; fi
}

echo "== 1. the line"
line=$(sed -n 's/^::once:\(.*seedrng.*\)$/\1/p' "$INITTAB")
check "one, a once entry" '[ "$(grep -v "^#" "$INITTAB" | grep -c seedrng)" = 1 ] && [ -n "$line" ]'

# A boot: the pool empty, unless "full". init runs a command with shell
# characters in it as `sh -c "exec COMMAND"`, and doesn't wait for this one
boot() {
	rm -f $READY; : > /tmp/calls
	[ "${1:-}" != full ] || : > $READY
	sh -c "exec $line" &
	pid=$!
}
running() { kill -0 $pid 2> /dev/null; }
calls() { wc -l < /tmp/calls; }
# Up to 2 s for what the line does by itself
until_() { i=0; until eval "$1"; do i=$((i + 1)); [ $i -lt 40 ] || return 1; usleep 50000; done; }
# The kernel's own entropy is there: whoever reads /dev/random goes on. A write
# to a FIFO nobody reads waits, so at most 2 s
fill() { : > $READY; timeout 2 sh -c 'echo xxxx > /dev/random'; }
seeds() { ls $SEEDS 2> /dev/null | tr '\n' ' '; }

echo "== 2. no seed, the pool not ready"
boot
check "a seed.no-credit first" 'until_ "[ \"\$(seeds)\" = \"seed.no-credit \" ]"'
usleep 300000
check "then it waits for the pool" 'running && [ "$(calls)" = 1 ]'
fill; wait $pid
check "and leaves a seed.credit" '[ "$(seeds)" = "seed.credit " ] && [ "$(calls)" = 2 ]'

echo "== 3. the next boot: credited, and nothing waits"
seed=$(cat $SEEDS/seed.credit)
boot
check "ends by itself" 'until_ "! running"'
check "one run, the seed credited, a new seed.credit" \
	'[ "$(cat /tmp/calls)" = "seed.credit:$seed > seed.credit:$((seed + 1))" ] && [ "$(seeds)" = "seed.credit " ]'

echo "== 4. a seed.no-credit found"
rm -f $SEEDS/*; echo old > $SEEDS/seed.no-credit
boot
until_ '[ "$(calls)" = 1 ]'; usleep 300000
check "it waits" running
fill; wait $pid
check "mixed in, not credited, and a seed.credit left" \
	'head -n 1 /tmp/calls | grep -q "^seed.no-credit:old > seed.no-credit" && [ "$(seeds)" = "seed.credit " ] && ! grep -q old /tmp/credited'

echo "== 5. the power cut during the wait"
rm -f $SEEDS/*
boot
until_ '[ "$(calls)" = 1 ]'; usleep 300000
running && { pkill -f "head -c 1 /dev/random"; kill $pid 2> /dev/null; }; wait $pid 2> /dev/null
check "a seed.no-credit is left" '[ "$(seeds)" = "seed.no-credit " ] && [ "$(calls)" = 1 ]'
boot
until_ '[ "$(calls)" = 1 ]'; usleep 100000; fill; wait $pid
check "the boot after leaves a seed.credit" '[ "$(seeds)" = "seed.credit " ]'

echo "== 6. a pool full from the start, no seed"
rm -f $SEEDS/*
boot full
check "ends by itself" 'until_ "! running"'
check "one run, a seed.credit" '[ "$(calls)" = 1 ] && [ "$(seeds)" = "seed.credit " ]'

echo "== 7. never the same seed credited twice"
check "each once" '[ -s /tmp/credited ] && [ -z "$(sort /tmp/credited | uniq -d)" ]'

echo "== 8. no data partition"
# A container can't unmount /data: a mountpoint that says no instead
mkdir /tmp/bin; printf '#!/bin/sh\nexit 1\n' > /tmp/bin/mountpoint; chmod 755 /tmp/bin/mountpoint
rm -rf /data/xylem
PATH=/tmp/bin:$PATH boot
check "ends by itself, nothing run or made" 'until_ "! running" && [ "$(calls)" = 0 ] && [ ! -e /data/xylem ]'

echo "== $pass passed, $fail failed"
[ "$fail" = 0 ]
