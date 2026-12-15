#!/bin/sh
# Build or locate the bare, library-free prebuilt aarch64 Buildroot toolchain
# in /cache/toolchain so clean rebuilds skip compiling binutils, GCC 15.2, and
# glibc 2.42.
#
#   toolchain.sh
#   toolchain.sh --ensure     (prints SDK path on stdout)
#   toolchain.sh --print-key  (prints SDK cache key on stdout)
set -eu

ENSURE=0
PRINT_KEY=0
case "${1:-}" in
--ensure)
	ENSURE=1
	shift
	;;
--print-key)
	PRINT_KEY=1
	shift
	;;
esac
[ $# -eq 0 ] || { echo "usage: toolchain.sh [--ensure|--print-key]" >&2; exit 2; }

BUILDROOT_VERSION=$(sed -n 's/^BUILDROOT_VERSION=//p' /src/scripts/build.sh)
BUILDROOT=/work/buildroot-$BUILDROOT_VERSION
COMMON_CONFIG=/src/buildroot/common/common.config
PATCH_DIR=/src/buildroot/common/patches
DOCKERFILE=/src/docker/Dockerfile
HOST_ARCH=$(uname -m)
. "$(dirname -- "$0")/jobs.sh"

if [ -d /cache ] && [ -w /cache ]; then
	DL_DIR=/cache/dl
	TC_ROOT=/cache/toolchain
else
	DL_DIR=/work/dl
	TC_ROOT=/work/toolchain
fi
export BR2_DL_DIR="$DL_DIR"
mkdir -p /work "$DL_DIR" "$TC_ROOT"

if [ "$DL_DIR" != "/work/dl" ]; then
	for d in /work/dl "/work/buildroot-$BUILDROOT_VERSION/dl"; do
		[ -d "$d" ] && cp -an "$d/." "$DL_DIR/" 2>/dev/null || true
	done
fi

ensure_buildroot() {
	if [ ! -d "$BUILDROOT" ]; then
		tarball=$DL_DIR/buildroot-$BUILDROOT_VERSION.tar.xz
		[ -f "$tarball" ] || wget -q -O "$tarball" "https://buildroot.org/downloads/buildroot-$BUILDROOT_VERSION.tar.xz"
		tar -C /work -xf "$tarball"
	fi
}

recipe() {
	base_cfg=$(grep -E '^(BR2_aarch64|BR2_cortex_[^=]+|BR2_ARM_FPU_[^=]+|BR2_TOOLCHAIN_BUILDROOT_GLIBC|BR2_TOOLCHAIN_BUILDROOT_CXX|BR2_GCC_VERSION_[0-9]+_X|BR2_KERNEL_HEADERS_[0-9]+_[0-9]+|BR2_PER_PACKAGE_DIRECTORIES)=y$' "$COMMON_CONFIG")
	printf '%s\n' "$base_cfg" | grep -q '^BR2_GCC_VERSION_' || { echo "toolchain: missing BR2_GCC_VERSION_<N>_X=y in $COMMON_CONFIG" >&2; exit 1; }
	printf '%s\n' "$base_cfg" | grep -q '^BR2_KERNEL_HEADERS_' || { echo "toolchain: missing BR2_KERNEL_HEADERS_<M_N>=y in $COMMON_CONFIG" >&2; exit 1; }
	printf '%s\n' "$base_cfg"
	cat <<EOF
BR2_GCC_ENABLE_OPENMP=y
BR2_PACKAGE_GLIBC_UTILS=y
BR2_GLOBAL_PATCH_DIR="$PATCH_DIR"
BR2_INIT_NONE=y
BR2_SYSTEM_BIN_SH_NONE=y
# BR2_PACKAGE_BUSYBOX is not set
# BR2_TARGET_ROOTFS_TAR is not set
EOF
}

toolchain_patches() {
	[ -d "$PATCH_DIR" ] || return 0
	(
		cd "$PATCH_DIR"
		for d in binutils* gcc* glibc* linux-headers* gmp* mpfr* mpc* isl* zlib* zstd* m4* bison* flex* pkgconf* patchelf* ccache*; do
			[ -e "$d" ] || continue
			find "$d" -type f
		done | LC_ALL=C sort | while IFS= read -r f; do
			printf 'PATCH=%s %s\n' "$f" "$(sha256sum "$f" | cut -d' ' -f1)"
		done
	)
}

builder_identity() {
	[ -z "${XYLEM_BUILDER_ID:-}" ] || printf 'BUILDER_ID=%s\n' "$XYLEM_BUILDER_ID"
	[ ! -f "$DOCKERFILE" ] || printf 'DOCKERFILE=%s\n' "$(sha256sum "$DOCKERFILE" | cut -d' ' -f1)"
}

hash=$({
	echo "BUILDROOT_VERSION=$BUILDROOT_VERSION"
	echo "TOOLCHAIN_LEGAL_INFO=1"
	builder_identity
	recipe
	toolchain_patches
} | sha256sum | cut -c1-12)
key="$HOST_ARCH-aarch64-$hash"
dest="$TC_ROOT/$key"
if [ "$PRINT_KEY" -eq 1 ]; then
	echo "$key"
	exit 0
fi

if [ ! -f "$dest/.ready" ]; then
	(
		flock 9
		if [ -f "$dest/.ready" ]; then
			exit 0
		fi
		ensure_buildroot >&2
		echo "toolchain: building bare aarch64 SDK ($key)..." >&2
		out="/work/output-sdk-aarch64"
		rm -rf "$out" "$dest" "$TC_ROOT/.tmp-$key-"*
		mkdir -p "$out"
		recipe > "$out/sdk.defconfig"
		make -C "$BUILDROOT" O="$out" BR2_DL_DIR="$DL_DIR" \
			BR2_DEFCONFIG="$out/sdk.defconfig" defconfig >&2
		make -C "$out" -Otarget -j"$JOBS" -l"$LOAD" \
			BR2_JLEVEL="$MAKE_JLEVEL" NINJA_OPTS="-j$NINJA_JOBS -l$LOAD" prepare-sdk >&2
		for f in usr/bin/getconf usr/bin/ldd sbin/ldconfig; do
			[ -e "$out/target/$f" ] || { echo "toolchain: missing $out/target/$f" >&2; exit 1; }
		done
		make -C "$out" -j1 BR2_DL_DIR="$DL_DIR" legal-info >&2
		tmp="$TC_ROOT/.tmp-$key-$$"
		cp -a "$out/host" "$tmp"
		mkdir -p "$tmp/share"
		tar -C "$out/target" --owner=0 --group=0 --numeric-owner \
			-cf "$tmp/share/xylem-glibc-utils.tar" \
			usr/bin/getconf usr/bin/ldd sbin/ldconfig
		tar -C "$out/legal-info" --owner=0 --group=0 --numeric-owner \
			-cf "$tmp/share/xylem-toolchain-legal-info.tar" .
		mv "$tmp" "$dest"
		(cd "$dest" && ./relocate-sdk.sh) >&2
		touch "$dest/.ready"
		rm -rf "$out"
		echo "toolchain: ready at $dest" >&2
	) 9>"$TC_ROOT/.lock"
fi

[ -f "$dest/.ready" ] || { echo "toolchain: failed to prepare $dest" >&2; exit 1; }
if [ "$ENSURE" -eq 1 ]; then
	echo "$dest"
fi
