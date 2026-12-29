#!/bin/sh
# test-rk817-gauge.sh: the RK817 battery gauge's arithmetic (the kernel's
# rk817_charger.c with buildroot/common/linux/patches), on the host.
#
#   scripts/test-rk817-gauge.sh [BOARD...]
#
# Compiles the driver itself against a stand-in for the PMIC's registers
# (test-rk817-gauge.c), with each board's battery from its device tree, and
# runs it through boots, sleeps and charges. Needs a build's downloads in the
# cache volume (the kernel's tarball) and the builder image; both as `make`
# leaves them. SKIP='006*' leaves those patches out, to see what they change.
#
# It tests what the driver makes of the registers. What the PMIC puts in them
# (while off, or asleep) only a unit can say.
set -eu

BUILDER=${BUILDER:-xylem-builder}
CACHE_VOLUME=${CACHE_VOLUME:-xylem-cache}

if [ "${1:-}" != --in-container ]; then
	here=$(cd "$(dirname "$0")/.." && pwd)
	[ $# -gt 0 ] || set -- mlp1 rgdsplus
	exec docker run --rm -e SKIP="${SKIP:-}" -v "$here":/src:ro -v "$CACHE_VOLUME":/cache:ro "$BUILDER" \
		sh /src/scripts/test-rk817-gauge.sh --in-container "$@"
fi
shift

version=$(sed -n 's/^BR2_LINUX_KERNEL_CUSTOM_VERSION_VALUE="\(.*\)"$/\1/p' /src/buildroot/common/common.config)
tarball=/cache/dl/linux/linux-$version.tar.xz
[ -f "$tarball" ] || { echo "test-rk817-gauge: no $tarball; build an image first" >&2; exit 1; }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
driver=drivers/power/supply/rk817_charger.c

# The patches that touch the driver, and every file they touch
patches=
files="include/linux/mfd/rk808.h drivers/power/supply/power_supply_core.c include/linux/fixp-arith.h"
for p in /src/buildroot/common/linux/patches/*.patch; do
	grep -q "^+++ b/$driver" "$p" || continue
	# shellcheck disable=SC2254
	case ${p##*/} in ${SKIP:-none}) echo "without ${p##*/}"; continue ;; esac
	patches="$patches $p"
	files="$files $(sed -n 's/^+++ b\/\([^[:space:]]*\).*/\1/p' "$p")"
done
# shellcheck disable=SC2046
tar -C "$T" -xf "$tarball" --strip-components=1 \
	$(for f in $driver $files; do echo "linux-$version/$f"; done | sort -u)
for p in $patches; do
	# As Buildroot applies them: no fuzz
	patch -d "$T" -p1 -F0 -s < "$p"
done

# The real headers' places, empty: test-rk817-gauge.c has what the driver
# needs of them, but for rk808.h, which is the kernel's
mkdir -p "$T/inc/linux/mfd"
cp "$T/include/linux/mfd/rk808.h" "$T/inc/linux/mfd/"
sed -n 's/^#include <\(.*\)>.*/\1/p' "$T/$driver" "$T/inc/linux/mfd/rk808.h" | sort -u | while read -r h; do
	[ -e "$T/inc/$h" ] || { mkdir -p "$T/inc/${h%/*}"; : > "$T/inc/$h"; }
done
# The kernel's own ocv table lookup
{
	sed -n '/^static inline int fixp_linear_interpolate(/,/^}/p' "$T/include/linux/fixp-arith.h"
	core=$T/drivers/power/supply/power_supply_core.c
	sed -n '/^int power_supply_ocv2cap_simple(/,/^}/p' "$core"
	echo 'static const struct power_supply_battery_ocv_table *'
	sed -n '/^power_supply_find_ocv2cap_table(/,/^}/p' "$core"
	sed -n '/^int power_supply_batinfo_ocv2cap(/,/^}/p' "$core"
} > "$T/inc/ocv2cap.h"

status=0
for board; do
	# The battery's node, then what the board changes in it (the last one counts)
	node=$(cat /src/buildroot/board/"$board"/dts/* | awk '/^\tbattery: battery \{/, /^\t\};/'
		cat /src/buildroot/board/"$board"/dts/* | awk '/^&battery \{/, /^\};/')
	cell() { printf '%s\n' "$node" | sed -n "s/^[[:space:]]*$1 = <\([0-9]*\)>;.*/\1/p" | tail -n 1; }
	table=$(printf '%s' "$node" | tr -d '\n' | sed -e 's/.*ocv-capacity-table-0 = *//' -e 's/;.*//' \
		-e 's/<\([0-9]*\) \([0-9]*\)>/{ \1, \2 }/g')
	[ -n "$table" ] || { echo "test-rk817-gauge: no battery in $board's device tree" >&2; exit 1; }
	cat > "$T/inc/board.h" <<EOF
#define BOARD "$board"
#define FULL_DESIGN_UAH $(cell charge-full-design-microamp-hours)
#define TERM_UA $(cell charge-term-current-microamp)
#define CHARGE_UA $(cell constant-charge-current-max-microamp)
#define CHARGE_UV $(cell constant-charge-voltage-max-microvolt)
#define MAX_UV $(cell voltage-max-design-microvolt)
#define MIN_UV $(cell voltage-min-design-microvolt)
#define OCV_TABLE $table
EOF
	# -fwrapv, as the kernel is built (-fno-strict-overflow)
	gcc -std=gnu11 -O1 -g -fwrapv -Wall -Werror -Wno-unused-function \
		-I"$T/inc" -DDRIVER="\"$T/$driver\"" -o "$T/test" /src/scripts/test-rk817-gauge.c
	"$T/test" || status=1
done
exit $status
