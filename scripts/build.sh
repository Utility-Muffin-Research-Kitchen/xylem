#!/bin/sh
# Runs inside the build container. /src is this repository (read-only); /work is
# a Docker volume, because Buildroot needs a case-sensitive filesystem and the
# Mac's isn't.
#
#   build.sh BOARD [make targets...]
#
# Configures Buildroot for one board into /work/output-BOARD, from two
# fragments: buildroot/common/common.config, what every RK356x board's image
# has, then buildroot/board/BOARD/BOARD.config over it. Then it checks that
# every line of both made it into the final config, and builds.
#
# Buildroot builds each package once and doesn't notice when its inputs in
# this repository change. So before it builds, this rebuilds what those inputs
# belong to when they differ from the last build's:
#
#   the kernel's patches              the kernel, unpacked and patched again
#   the kernel's config or fragments  the kernel, reconfigured
#   the board's device tree           the kernel, built again
#   the busybox fragment              busybox
#   the board's boot.cmd              the boot script
#   a package of ours built from the tree (package/*, SITE_METHOD = local)
#                                     that package, every time (they're small)
#
# Not noticed: a Buildroot option turned on or off for a package that is
# already built, and a file taken out of an overlay (Buildroot never deletes
# from the root). After either, `make rebuild`.
set -eu

BOARD=${1:?usage: build.sh BOARD [make targets...]}
shift

X=/src/buildroot
BUILDROOT_VERSION=2026.02.3
BUILDROOT=/work/buildroot-$BUILDROOT_VERSION
OUTPUT=${XYLEM_OUTPUT:-/work/output-$BOARD}
case "${XYLEM_LEAF:-1}" in
0 | 1) LEAF=${XYLEM_LEAF:-1} ;;
*) echo "build: bad XYLEM_LEAF='$XYLEM_LEAF' (use 0 or 1)" >&2; exit 1 ;;
esac
case "${XYLEM_PORTMASTER:-1}" in
0 | 1) PORTMASTER=${XYLEM_PORTMASTER:-1} ;;
*) echo "build: bad XYLEM_PORTMASTER='$XYLEM_PORTMASTER' (use 0 or 1)" >&2; exit 1 ;;
esac
case "${XYLEM_LIB32:-$PORTMASTER}" in
0 | 1) LIB32=${XYLEM_LIB32:-$PORTMASTER} ;;
*) echo "build: bad XYLEM_LIB32='$XYLEM_LIB32' (use 0 or 1)" >&2; exit 1 ;;
esac
FRAGMENTS="$X/common/common.config $X/board/$BOARD/$BOARD.config"
[ "$LEAF" != 1 ] || FRAGMENTS="$FRAGMENTS $X/common/leaf.config"
[ "$PORTMASTER" != 1 ] || FRAGMENTS="$FRAGMENTS $X/common/portmaster.config"

die() { echo "build: $*" >&2; exit 1; }

[ "$PORTMASTER:$LIB32" != 0:1 ] || die "XYLEM_LIB32=1 requires XYLEM_PORTMASTER=1"
# A release with the Leaf layer has what Leaf counts on: the floor's Python and
# the 32-bit root (the Makefile's check, for a build run without it)
[ -n "${XYLEM_DEV:-}" ] || [ "$LEAF" != 1 ] || [ "$PORTMASTER:$LIB32" = 1:1 ] ||
	die "a release with Leaf (XYLEM_LEAF=1) needs XYLEM_PORTMASTER=1 and XYLEM_LIB32=1"

case $BOARD in
""|*[!a-z0-9]*) die "no board '$BOARD'" ;;
esac
[ -d "$X/board/$BOARD" ] || die "no board '$BOARD' (buildroot/board has: $(ls "$X/board" | tr '\n' ' '))"
for f in $FRAGMENTS; do
	[ -f "$f" ] || die "$f is missing"
done
if [ -n "${XYLEM_LEAF_ZIP:-}" ]; then
	case $XYLEM_LEAF_ZIP in
	/*) zip=$XYLEM_LEAF_ZIP ;;
	*) zip=/src/$XYLEM_LEAF_ZIP ;;
	esac
	[ -f "$zip" ] || die "no LEAF_ZIP at $XYLEM_LEAF_ZIP (must be inside the checkout)"
	case ${zip##*/} in
	[Ll]eaf*-xylem-"$BOARD".zip | [Ll]eaf*-xylem-"$BOARD"[!a-z0-9]*.zip) ;;
	*) die "LEAF_ZIP isn't a Leaf zip for this board ($BOARD): $XYLEM_LEAF_ZIP" ;;
	esac
	for_board=$(unzip -p "$zip" ".system/leaf/platforms/$BOARD/launcher/xylem-release" 2> /dev/null | sed -n 's/^platform=//p' | head -n 1)
	[ "$for_board" = "$BOARD" ] || die "LEAF_ZIP holds no Leaf for this board ($BOARD): $XYLEM_LEAF_ZIP"
fi

if [ -f "$OUTPUT/.xylem-portmaster" ] && [ "$(cat "$OUTPUT/.xylem-portmaster")" = 1 ] &&
	[ "$PORTMASTER" = 0 ] && [ -d "$OUTPUT/target" ]; then
	die "cannot switch PORTMASTER=1 to PORTMASTER=0 in an existing build folder (Buildroot leaves removed packages in target/); run 'make PORTMASTER=0 rebuild' instead"
fi

mkdir -p /work
if [ -d /cache ] && [ -w /cache ]; then
	DL_DIR=/cache/dl
	CCACHE_DIR=/cache/ccache
else
	DL_DIR=/work/dl
	CCACHE_DIR=/work/ccache
fi
export BR2_DL_DIR="$DL_DIR"
export BR2_CCACHE_DIR="$CCACHE_DIR" BR_CACHE_DIR="$CCACHE_DIR" CCACHE_DIR="$CCACHE_DIR"
mkdir -p "$DL_DIR" "$CCACHE_DIR"
if [ "$DL_DIR" != "/work/dl" ]; then
	for d in /work/dl "/work/buildroot-$BUILDROOT_VERSION/dl"; do
		[ -d "$d" ] && cp -an "$d/." "$DL_DIR/" 2>/dev/null || true
	done
fi
(
	flock 9
	if [ ! -d "$BUILDROOT" ]; then
		tarball=$DL_DIR/buildroot-$BUILDROOT_VERSION.tar.xz
		[ -f "$tarball" ] || wget -q -O "$tarball" "https://buildroot.org/downloads/buildroot-$BUILDROOT_VERSION.tar.xz"
		tar -C /work -xf "$tarball"
	fi
) 9>"/work/.buildroot.lock"

# ── The Buildroot config ────────────────────────────────────────────────
mkdir -p "$OUTPUT"
make -C "$BUILDROOT" O="$OUTPUT" BR2_EXTERNAL="$X" BR2_DL_DIR="$DL_DIR" \
	defconfig BR2_DEFCONFIG="$X/common/common.config"
extra_frags="$X/board/$BOARD/$BOARD.config"
[ "$LEAF" != 1 ] || extra_frags="$extra_frags $X/common/leaf.config"
[ "$PORTMASTER" != 1 ] || extra_frags="$extra_frags $X/common/portmaster.config"
# shellcheck disable=SC2086
CONFIG_=BR2_ "$BUILDROOT/support/kconfig/merge_config.sh" -m -O "$OUTPUT" \
	"$OUTPUT/.config" $extra_frags
append_config_var() {
	var=$1 add=$2 file=$3
	if grep -q "^# $var is not set$" "$file"; then
		sed -i "s|^# $var is not set\$|$var=\"$add\"|" "$file"
	elif grep -q "^$var=\"\"$" "$file"; then
		sed -i "s|^$var=\"\"\$|$var=\"$add\"|" "$file"
	elif grep -q "^$var=\"[^\"]*\"$" "$file"; then
		cur=$(sed -n "s/^$var=\"\\(.*\\)\"\$/\\1/p" "$file")
		case " $cur " in
		*" $add "*) ;;
		*) sed -i "s|^\\($var=\"[^\"]*\\)\"\$|\\1 $add\"|" "$file" ;;
		esac
	else
		echo "$var=\"$add\"" >> "$file"
	fi
}
if [ "$LEAF" = 1 ]; then
	append_config_var BR2_ROOTFS_OVERLAY '$(BR2_EXTERNAL_XYLEM_PATH)/common/leaf-overlay' "$OUTPUT/.config"
	grep -q 'BR2_ROOTFS_OVERLAY=.*$(BR2_EXTERNAL_XYLEM_PATH)/common/leaf-overlay' "$OUTPUT/.config" ||
		die "failed to append common/leaf-overlay to BR2_ROOTFS_OVERLAY"
fi
if [ "$PORTMASTER" = 1 ]; then
	append_config_var BR2_LINUX_KERNEL_CONFIG_FRAGMENT_FILES '$(BR2_EXTERNAL_XYLEM_PATH)/common/linux/linux-portmaster.config' "$OUTPUT/.config"
	append_config_var BR2_PACKAGE_BUSYBOX_CONFIG_FRAGMENT_FILES '$(BR2_EXTERNAL_XYLEM_PATH)/common/busybox-portmaster.fragment' "$OUTPUT/.config"
	append_config_var BR2_GLOBAL_PATCH_DIR '$(BR2_EXTERNAL_XYLEM_PATH)/common/patches-portmaster' "$OUTPUT/.config"
	append_config_var BR2_STRIP_EXCLUDE_DIRS 'usr/lib32/mali' "$OUTPUT/.config"
fi
if [ -z "${XYLEM_INTERNAL_TOOLCHAIN:-}" ]; then
	gcc_ver=$(sed -n 's/^BR2_GCC_VERSION_\([0-9][0-9]*\)_X=y$/\1/p' "$X/common/common.config")
	hdr_ver=$(sed -n 's/^BR2_KERNEL_HEADERS_\([0-9][0-9]*_[0-9][0-9]*\)=y$/\1/p' "$X/common/common.config")
	[ -n "$gcc_ver" ] && [ "$(printf '%s\n' "$gcc_ver" | wc -l)" -eq 1 ] ||
		die "common.config must set a single BR2_GCC_VERSION_<N>_X=y"
	[ -n "$hdr_ver" ] && [ "$(printf '%s\n' "$hdr_ver" | wc -l)" -eq 1 ] ||
		die "common.config must set a single BR2_KERNEL_HEADERS_<M_N>=y"
	SDK_PATH=$(sh /src/scripts/toolchain.sh --ensure)
	cp "$X/common/toolchain-external.config" "$OUTPUT/.xylem-toolchain.config"
	cat >> "$OUTPUT/.xylem-toolchain.config" <<EOF
# BR2_GCC_VERSION_${gcc_ver}_X is not set
# BR2_KERNEL_HEADERS_${hdr_ver} is not set
BR2_TOOLCHAIN_EXTERNAL_GCC_${gcc_ver}=y
BR2_TOOLCHAIN_EXTERNAL_HEADERS_${hdr_ver}=y
BR2_TOOLCHAIN_EXTERNAL_PATH="${SDK_PATH}"
EOF
	if grep -qx 'BR2_PACKAGE_GLIBC_UTILS=y' "$OUTPUT/.config"; then
		printf 'BR2_XYLEM_GLIBC_UTILS=y\n' >> "$OUTPUT/.xylem-toolchain.config"
	fi
	CONFIG_=BR2_ "$BUILDROOT/support/kconfig/merge_config.sh" -m -O "$OUTPUT" \
		"$OUTPUT/.config" "$OUTPUT/.xylem-toolchain.config"
	FRAGMENTS="$FRAGMENTS $OUTPUT/.xylem-toolchain.config"
fi
make -C "$OUTPUT" olddefconfig
echo "$PORTMASTER" > "$OUTPUT/.xylem-portmaster"

# A fragment line in a final config: a setting exactly; an "is not set" as
# anything but set (an option whose dependency went is just absent)
has_line() {
	case $2 in
	"# "*) o=${2#\# }; o=${o%% *}; ! grep -q "^$o=" "$1" ;;
	*) grep -qxF -- "$2" "$1" ;;
	esac
}

# Every setting line in the fragments, exactly, in the final config, but for
# one a later fragment sets again (a board's over the common one)
later=" $FRAGMENTS "
for f in $FRAGMENTS; do
	later=" ${later#* "$f" }"
	grep -E '^(BR2_[A-Za-z0-9_]+=|# BR2_[A-Za-z0-9_]+ is not set$)' "$f" | while IFS= read -r line; do
		o=${line#\# }; o=${o%%[= ]*}
		# shellcheck disable=SC2086
		[ -n "${later# }" ] && grep -qE "^(# )?$o[= ]" $later && continue
		case "$LEAF:$line" in
		1:BR2_ROOTFS_OVERLAY=*) continue ;;
		esac
		case "$PORTMASTER:$line" in
		1:BR2_LINUX_KERNEL_CONFIG_FRAGMENT_FILES=* | 1:BR2_PACKAGE_BUSYBOX_CONFIG_FRAGMENT_FILES=* | 1:BR2_GLOBAL_PATCH_DIR=* | 1:BR2_STRIP_EXCLUDE_DIRS=*) continue ;;
		esac
		has_line "$OUTPUT/.config" "$line" || { echo "build: not in the final config: $line (${f#/src/})" >&2; echo x; }
	done
done > "$OUTPUT/.xylem-missing"
if [ -s "$OUTPUT/.xylem-missing" ]; then
	die "$(wc -l < "$OUTPUT/.xylem-missing") fragment line(s) dropped; stopping"
fi
if [ "$PORTMASTER" = 1 ]; then
	for check_pair in \
		'BR2_LINUX_KERNEL_CONFIG_FRAGMENT_FILES:$(BR2_EXTERNAL_XYLEM_PATH)/common/linux/linux-portmaster.config' \
		'BR2_PACKAGE_BUSYBOX_CONFIG_FRAGMENT_FILES:$(BR2_EXTERNAL_XYLEM_PATH)/common/busybox-portmaster.fragment' \
		'BR2_GLOBAL_PATCH_DIR:$(BR2_EXTERNAL_XYLEM_PATH)/common/patches-portmaster' \
		'BR2_STRIP_EXCLUDE_DIRS:usr/lib/mali' \
		'BR2_STRIP_EXCLUDE_DIRS:usr/lib32/mali'; do
		var=${check_pair%%:*} val=${check_pair#*:}
		cur=$(sed -n "s/^$var=\"\\(.*\\)\"\$/\\1/p" "$OUTPUT/.config")
		case " $cur " in
		*" $val "*) ;;
		*) die "$var dropped '$val' from final .config (got '$cur')" ;;
		esac
	done
fi
grep -qxF "BR2_XYLEM_BOARD=\"$BOARD\"" "$OUTPUT/.config" ||
	die "buildroot/board/$BOARD/$BOARD.config doesn't say BR2_XYLEM_BOARD=\"$BOARD\""

# ── What Buildroot wouldn't notice ──────────────────────────────────────
# A value from the final config, with the tree's path in place of its variable
setting() {
	sed -n "s/^$1=\"\\(.*\\)\"\$/\\1/p" "$OUTPUT/.config" |
		sed -e 's#$(BR2_EXTERNAL_XYLEM_PATH)#/src/buildroot#g'
}
# The files given (folders by what's in them), as one hash. None given (a
# setting that's empty) is the hash of nothing: find with no path would walk
# the current folder, all of /work.
hash_of() {
	[ $# -gt 0 ] || { printf '' | sha256sum | cut -d' ' -f1; return; }
	# shellcheck disable=SC2086
	find "$@" -type f 2> /dev/null | LC_ALL=C sort | xargs -r cat | sha256sum | cut -d' ' -f1
}
# changed NAME HASH: whether it differs from the last build's, which it
# then replaces. No record yet counts as changed only if `built` says the
# thing was built before (a first build has nothing to redo).
changed() {
	have=$(cat "$OUTPUT/.xylem-$1" 2> /dev/null || true)
	echo "$2" > "$OUTPUT/.xylem-$1"
	[ "$have" != "$2" ]
}
built() { ls -d "$OUTPUT"/build/"$1"-[0-9]* > /dev/null 2>&1; }

# Our own packages, built from the tree
for p in "$X"/package/*/; do
	n=$(basename "$p")
	grep -qE '_SITE_METHOD *= *local' "$p/$n.mk" 2> /dev/null && make -s -C "$OUTPUT" "$n-dirclean"
done

# The kernel: its patches (the pool's folder, and a board's own after it)
kpatches=$(setting BR2_LINUX_KERNEL_PATCH)
# shellcheck disable=SC2086
if changed linux-patches "$(hash_of $kpatches)" && built linux; then
	echo "build: the kernel's patches changed; unpacking and patching it again"
	make -C "$OUTPUT" linux-dirclean
	rm -f "$OUTPUT/.xylem-linux-config" "$OUTPUT/.xylem-linux-dts"
fi
# its config, and a board's fragments over it
. "$(dirname -- "$0")/jobs.sh"
kconf=$(setting BR2_LINUX_KERNEL_CUSTOM_CONFIG_FILE)
kfrags=$(setting BR2_LINUX_KERNEL_CONFIG_FRAGMENT_FILES)
# shellcheck disable=SC2086
if changed linux-config "$(cat "$kconf" $kfrags | sha256sum | cut -d' ' -f1)" && built linux; then
	echo "build: the kernel's config changed; configuring it again"
	make -C "$OUTPUT" -Otarget -j"$JOBS" -l"$LOAD" BR2_JLEVEL="$MAKE_JLEVEL" linux-reconfigure
fi

# and the board's device tree, which external.mk copies in before each build
if changed linux-dts "$(hash_of "$X/board/$BOARD/dts")" && built linux; then
	echo "build: the device tree changed; building the kernel again"
	make -C "$OUTPUT" -Otarget -j"$JOBS" -l"$LOAD" BR2_JLEVEL="$MAKE_JLEVEL" linux-rebuild
fi

# busybox's fragment
# shellcheck disable=SC2046
if changed busybox-fragment "$(hash_of $(setting BR2_PACKAGE_BUSYBOX_CONFIG_FRAGMENT_FILES))" && built busybox; then
	echo "build: busybox's fragment changed; building it again"
	make -C "$OUTPUT" busybox-dirclean
fi

# External toolchain glibc utilities (BR2_XYLEM_GLIBC_UTILS): keep
# per-package/toolchain-external-custom/target in sync if toggled in one
# build folder.
tc_target=$OUTPUT/per-package/toolchain-external-custom/target
[ -d "$tc_target" ] || tc_target=$OUTPUT/target
if built toolchain-external-custom; then
	if grep -qx 'BR2_XYLEM_GLIBC_UTILS=y' "$OUTPUT/.config"; then
		if [ ! -e "$tc_target/usr/bin/getconf" ] || [ ! -e "$tc_target/usr/bin/ldd" ] || [ ! -e "$tc_target/sbin/ldconfig" ]; then
			echo "build: glibc utils enabled; reinstalling external toolchain"
			make -C "$OUTPUT" toolchain-external-custom-reinstall
		fi
	elif [ -e "$tc_target/usr/bin/getconf" ] || [ -e "$tc_target/usr/bin/ldd" ] || [ -e "$tc_target/sbin/ldconfig" ]; then
		echo "build: glibc utils disabled; reinstalling external toolchain"
		rm -f "$tc_target/usr/bin/getconf" "$tc_target/usr/bin/ldd" "$tc_target/sbin/ldconfig"
		make -C "$OUTPUT" toolchain-external-custom-reinstall
	fi
fi

# Patches on Buildroot's own packages (common/patches and patches-portmaster)
patch_dirs=$(setting BR2_GLOBAL_PATCH_DIR)
patch_pkgs=$(
	for d in "$X/common/patches" "$X/common/patches-portmaster"; do
		[ -d "$d" ] || continue
		for p in "$d"/*/; do
			[ -d "$p" ] && basename "$p"
		done
	done | LC_ALL=C sort -u
)
for n in $patch_pkgs; do
	dirs=
	for d in $patch_dirs; do
		[ -d "$d/$n" ] && dirs="$dirs $d/$n"
	done
	# shellcheck disable=SC2086
	if changed "patches-$n" "$(hash_of $dirs)" && built "$n"; then
		echo "build: $n's patches changed; building it again"
		make -s -C "$OUTPUT" "$n-dirclean"
	fi
done

if grep -qx 'BR2_GCC_ENABLE_OPENMP=y' "$OUTPUT/.config" && built host-gcc-final &&
	[ ! -e "$OUTPUT/target/usr/lib/libgomp.so.1" ] && [ ! -e "$OUTPUT/target/lib/libgomp.so.1" ]; then
	if ls "$OUTPUT"/host/*/lib*/libgomp.so.1 > /dev/null 2>&1; then
		echo "build: OpenMP enabled; reinstalling gcc-final for libgomp"
		make -C "$OUTPUT" gcc-final-dirclean
	else
		echo "build: OpenMP enabled; rebuilding host-gcc-final and gcc-final for libgomp"
		make -C "$OUTPUT" host-gcc-final-dirclean gcc-final-dirclean
	fi
fi

if built util-linux && {
	{ grep -qx 'BR2_PACKAGE_UTIL_LINUX_SCHEDUTILS=y' "$OUTPUT/.config" && [ ! -e "$OUTPUT/target/usr/bin/taskset" ]; } ||
	{ grep -qx 'BR2_PACKAGE_UTIL_LINUX_ZRAMCTL=y' "$OUTPUT/.config" && [ ! -e "$OUTPUT/target/sbin/zramctl" ] && [ ! -e "$OUTPUT/target/usr/sbin/zramctl" ]; }
}; then
	echo "build: util-linux sub-options enabled; rebuilding util-linux"
	make -C "$OUTPUT" util-linux-dirclean
fi

if grep -qx 'BR2_PACKAGE_GLIBC_UTILS=y' "$OUTPUT/.config" && built glibc &&
	{ [ ! -e "$OUTPUT/target/usr/bin/getconf" ] || [ ! -e "$OUTPUT/target/usr/bin/ldd" ]; }; then
	echo "build: glibc utils enabled; reinstalling glibc"
	make -C "$OUTPUT" glibc-reinstall
fi

export XYLEM_LIB32="$LIB32"
if [ "$LIB32" = 1 ] && [ "${1:-all}" != toolchain ]; then
	if [ -z "${XYLEM_LIB32_TAR:-}" ]; then
		LIB32_TAR=$(sh /src/scripts/build-lib32.sh --ensure)
	else
		LIB32_TAR=$XYLEM_LIB32_TAR
		[ -f "$LIB32_TAR" ] || die "missing XYLEM_LIB32_TAR at $LIB32_TAR"
	fi
	export XYLEM_LIB32_TAR="$LIB32_TAR"
fi

# The boot script, which host-uboot-tools makes from the board's boot.cmd.
# Its build step makes the script and its install step only copies it, so
# the package is built again: installing again would copy the old one back.
if changed boot-cmd "$(hash_of "$(setting BR2_PACKAGE_HOST_UBOOT_TOOLS_BOOT_SCRIPT_SOURCE)")" && built host-uboot-tools; then
	echo "build: boot.cmd changed; making the boot script again"
	make -C "$OUTPUT" host-uboot-tools-rebuild
fi

# What the card image is, for the Makefile's copy-out to name it by: written
# only by a build that made the image, from the root that went into it (a
# development root has the SSH key, a release has none: post-build.sh). An
# image a build didn't make again keeps no stamp, and copy-out refuses it.
# legal-info preserves the existing variant stamp so make update and make
# copy-out still work afterward.
legal_info_only=0
[ $# -eq 1 ] && [ "$1" = legal-info ] && legal_info_only=1
variant=$OUTPUT/images/xylem-variant
if [ "$legal_info_only" -eq 0 ]; then
	rm -f "$variant"
fi
touch "$OUTPUT/.xylem-build-start"
full_build=0
if [ $# -eq 0 ]; then
	full_build=1
else
	case " $* " in
	*" all "* | *" world "*) full_build=1 ;;
	esac
fi
if [ "$full_build" -eq 1 ] && [ -d "$OUTPUT/per-package" ] && [ -d "$OUTPUT/target" ]; then
	rm -rf "$OUTPUT/target"
fi
if [ "$legal_info_only" -eq 1 ]; then
	make -C "$OUTPUT" -j1 BR2_DL_DIR="$DL_DIR" BR2_CCACHE_DIR="$CCACHE_DIR" "$@"
else
	make -C "$OUTPUT" -Otarget -j"$JOBS" -l"$LOAD" \
		BR2_JLEVEL="$MAKE_JLEVEL" NINJA_OPTS="-j$NINJA_JOBS -l$LOAD" BR2_CCACHE_DIR="$CCACHE_DIR" "$@"
fi
# A board's kernel fragments, checked as the Buildroot ones are
if [ -n "$kfrags" ] && built linux; then
	kdotconfig=$(ls -d "$OUTPUT"/build/linux-[0-9]*/.config | head -1)
	for f in $kfrags; do
		grep -E '^(CONFIG_[A-Za-z0-9_]+=|# CONFIG_[A-Za-z0-9_]+ is not set$)' "$f" | while IFS= read -r line; do
			has_line "$kdotconfig" "$line" || { echo "build: not in the kernel's config: $line (${f#/src/})" >&2; echo x; }
		done
	done > "$OUTPUT/.xylem-kmissing"
	[ ! -s "$OUTPUT/.xylem-kmissing" ] ||
		die "$(wc -l < "$OUTPUT/.xylem-kmissing") kernel fragment line(s) dropped; stopping"
fi
if [ "$full_build" -eq 1 ] && [ -d "$OUTPUT/target" ]; then
	python3 -I /src/scripts/check-needed.py "$OUTPUT/target"
fi
if [ "$OUTPUT/images/sdcard.img" -nt "$OUTPUT/.xylem-build-start" ]; then
	if [ -e "$OUTPUT/target/root/.ssh/authorized_keys" ]; then
		echo dev > "$variant"
	elif ls "$OUTPUT/target/usr/share/xylem/leaf-bundle/"*.zip > /dev/null 2>&1; then
		echo release-leaf > "$variant"
	else
		echo release > "$variant"
	fi
fi
