#!/bin/sh
# Build or locate the bare, library-free prebuilt aarch64 Buildroot toolchain
# in /cache/toolchain so clean rebuilds skip compiling binutils, GCC 15.2, and
# glibc 2.42.
#
#   toolchain.sh
#   toolchain.sh --ensure   (prints SDK path on stdout)
set -eu

ENSURE=0
if [ "${1:-}" = "--ensure" ]; then
	ENSURE=1
	shift
fi
[ $# -eq 0 ] || { echo "usage: toolchain.sh [--ensure]" >&2; exit 2; }

BUILDROOT_VERSION=$(sed -n 's/^BUILDROOT_VERSION=//p' /src/scripts/build.sh)
BUILDROOT=/work/buildroot-$BUILDROOT_VERSION
HOST_ARCH=$(uname -m)
JOBS=${XYLEM_JOBS:-$(nproc)}
LOAD=${XYLEM_LOAD:-$JOBS}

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
	cat <<'EOF'
BR2_aarch64=y
BR2_cortex_a55=y
BR2_ARM_FPU_FP_ARMV8=y
BR2_TOOLCHAIN_BUILDROOT_GLIBC=y
BR2_TOOLCHAIN_BUILDROOT_CXX=y
BR2_GCC_VERSION_15_X=y
BR2_KERNEL_HEADERS_6_19=y
BR2_PER_PACKAGE_DIRECTORIES=y
BR2_INIT_NONE=y
BR2_SYSTEM_BIN_SH_NONE=y
# BR2_PACKAGE_BUSYBOX is not set
# BR2_TARGET_ROOTFS_TAR is not set
EOF
}

hash=$({ echo "BUILDROOT_VERSION=$BUILDROOT_VERSION"; recipe; } | sha256sum | cut -c1-12)
key="$HOST_ARCH-aarch64-$hash"
dest="$TC_ROOT/$key"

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
			BR2_JLEVEL="$JOBS" NINJA_OPTS="-j$JOBS -l$LOAD" prepare-sdk >&2
		tmp="$TC_ROOT/.tmp-$key-$$"
		cp -a "$out/host" "$tmp"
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
