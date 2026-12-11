#!/bin/sh
# Derives buildroot/common/linux/linux.config, the kernel config every board
# starts from, from ROCKNIX's config (linux.config.rocknix) and our changes
# (linux-xylem.config), the way
# plastron does it for the Pixel 2. Runs in the build container against a
# kernel tree with our patches applied, since some options only exist once
# they are:
#
#   sh /src/scripts/kernel-config.sh /work/output-rgdsplus/build/linux-7.1.2
#
# Then rebuild the kernel (build.sh BOARD linux-reconfigure all).
set -eu

TREE=$1
LINUX=/src/buildroot/common/linux
cd "$TREE"

# ROCKNIX's build fills these in; xylem has no initramfs, and the hostname
# comes from the rootfs
sed -e 's/@DEVICENAME@/rgdsplus/' -e 's/@INITRAMFS_SOURCE@//' "$LINUX/linux.config.rocknix" > .config
# Nothing loads modules here: every module goes, unless linux-xylem.config
# builds it in
sed -i 's/^\(CONFIG_[A-Za-z0-9_]*\)=m$/# \1 is not set/' .config
scripts/kconfig/merge_config.sh -m -O . .config "$LINUX/linux-xylem.config" >/dev/null
make ARCH=arm64 olddefconfig >/dev/null

# merge_config warns about requests olddefconfig overrode; say which
grep -E "^(# )?CONFIG_" "$LINUX/linux-xylem.config" | sed -E 's/^# (CONFIG_[A-Za-z0-9_]+) is not set/\1=n/' |
while IFS== read -r symbol want; do
	got=$(grep -E "^$symbol=" .config | cut -d= -f2)
	[ -n "$got" ] || got=n
	[ "$got" = "$want" ] || echo "note: $symbol is $got, not $want" >&2
done

cp .config "$LINUX/linux.config"
echo "linux.config: $(grep -c '=y$' .config) built in, $(grep -c '=m$' .config) modules"
