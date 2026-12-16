#!/bin/sh
# Runs inside the build container (Makefile's lib32 target, or auto-run by
# scripts/build.sh when LIB32=1). Builds or locates the 32-bit library root
# cached by input hash in /cache/lib32/lib32-<hash>.tar, for
# buildroot/common/post-build.sh to unpack:
#
#   usr/lib32/...                        every shared library
#   usr/lib32/mali/                      the 32-bit Mali blob, its hook and
#                                        wrappers (libmali-xylem), and
#                                        usr/lib32's EGL, GLES and GBM names
#                                        pointing there
#   lib/ld-linux-armhf.so.3              the loader's path in every 32-bit
#                                        program (a link into usr/lib32)
#   usr/bin/box86                        the armhf x86 emulator
#
# Usage:
#   build-lib32.sh [make targets...]
#   build-lib32.sh --ensure             (prints cached lib32.tar path on stdout)
#   build-lib32.sh --ensure-legal-info  (prints cached lib32-legal-info.tar path)
#   build-lib32.sh --print-key          (prints lib32 cache key on stdout)
#
# LIB32_REBUILD=1 (or XYLEM_LIB32_REBUILD=1) and CCACHE_RECACHE=1 bypass any
# cached /cache/lib32/lib32-<hash>.tar, rebuild /work/output-lib32 fresh, and
# atomically refresh both cache tarballs (so versioned releases recompile
# every shipped binary and populate /work/output-lib32 for legal-info).
set -eu

ENSURE=0
ENSURE_LEGAL=0
PRINT_KEY=0
case "${1:-}" in
--ensure)
	ENSURE=1
	shift
	;;
--ensure-legal-info)
	ENSURE_LEGAL=1
	shift
	;;
--print-key)
	PRINT_KEY=1
	shift
	;;
esac
if [ "$PRINT_KEY" -eq 1 ] && [ $# -ne 0 ]; then
	echo "usage: build-lib32.sh [--ensure|--ensure-legal-info|--print-key|make targets...]" >&2
	exit 2
fi
if { [ "$ENSURE" -eq 1 ] || [ "$ENSURE_LEGAL" -eq 1 ]; } && [ $# -ne 0 ]; then
	echo "usage: build-lib32.sh [--ensure|--ensure-legal-info|--print-key|make targets...]" >&2
	exit 2
fi

X=/src/buildroot
BUILDROOT_VERSION=$(sed -n 's/^BUILDROOT_VERSION=//p' /src/scripts/build.sh)
BUILDROOT=/work/buildroot-$BUILDROOT_VERSION
OUTPUT=/work/output-lib32
CONFIG=$X/common/lib32.config
PATCH_DIR=$X/common/patches-portmaster
DOCKERFILE=/src/docker/Dockerfile
REBUILD=${XYLEM_LIB32_REBUILD:-${LIB32_REBUILD:-0}}
FRESH=0
if [ "$REBUILD" = 1 ] || [ "${CCACHE_RECACHE:-0}" = 1 ]; then
	FRESH=1
fi

[ -f "$CONFIG" ] || { echo "build-lib32: $CONFIG is missing" >&2; exit 1; }

. "$(dirname -- "$0")/jobs.sh"

if [ -d /cache ] && [ -w /cache ]; then
	DL_DIR=/cache/dl
	CCACHE_DIR=/cache/ccache
	LIB32_CACHE=/cache/lib32
else
	DL_DIR=/work/dl
	CCACHE_DIR=/work/ccache
	LIB32_CACHE=/work/lib32-cache
fi
export BR2_DL_DIR="$DL_DIR"
export BR2_CCACHE_DIR="$CCACHE_DIR" BR_CACHE_DIR="$CCACHE_DIR" CCACHE_DIR="$CCACHE_DIR"
mkdir -p /work "$DL_DIR" "$CCACHE_DIR" "$LIB32_CACHE"

if [ "$DL_DIR" != "/work/dl" ]; then
	for d in /work/dl "/work/buildroot-$BUILDROOT_VERSION/dl"; do
		[ -d "$d" ] && cp -an "$d/." "$DL_DIR/" 2>/dev/null || true
	done
fi

lib32_hash=$({
	[ -z "${XYLEM_BUILDER_ID:-}" ] || printf 'BUILDER_ID=%s\n' "$XYLEM_BUILDER_ID"
	[ ! -f "$DOCKERFILE" ] || printf 'DOCKERFILE=%s\n' "$(sha256sum "$DOCKERFILE" | cut -d' ' -f1)"
	echo "BUILDROOT_VERSION=$BUILDROOT_VERSION"
	find "$CONFIG" "$PATCH_DIR" "$X/package/libmali-xylem" \
		"$X/package/box86-xylem" "$X/package/mesa3d-xylem" \
		"$X/external.mk" /src/scripts/build-lib32.sh \
		-type f 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do
		printf 'FILE=%s %s\n' "$f" "$(sha256sum "$f" | cut -d' ' -f1)"
	done
} | sha256sum | cut -c1-12)

key="lib32-$lib32_hash"
cached_tar="$LIB32_CACHE/$key.tar"
cached_legal_tar="$LIB32_CACHE/$key-legal-info.tar"

if [ "$PRINT_KEY" -eq 1 ]; then
	echo "$key"
	exit 0
fi

# Partial target invocation (e.g. `sdl2-dirclean`) always runs inside $OUTPUT
# without touching the content-addressed cache tarball.
if [ $# -eq 0 ] && [ "$FRESH" != 1 ]; then
	if [ "$ENSURE_LEGAL" -eq 1 ] && [ -s "$cached_legal_tar" ]; then
		echo "$cached_legal_tar"
		exit 0
	fi
	if [ "$ENSURE_LEGAL" -eq 0 ] && [ -s "$cached_tar" ]; then
		if [ "$ENSURE" -eq 1 ]; then
			echo "$cached_tar"
		else
			echo "build-lib32: cache hit at $cached_tar" >&2
		fi
		exit 0
	fi
fi

build_lib32() {
	(
		flock 9
		if [ ! -d "$BUILDROOT" ]; then
			tarball=$DL_DIR/buildroot-$BUILDROOT_VERSION.tar.xz
			[ -f "$tarball" ] || wget -q -O "$tarball" "https://buildroot.org/downloads/buildroot-$BUILDROOT_VERSION.tar.xz"
			tar -C /work -xf "$tarball"
		fi
	) 9>"/work/.buildroot.lock"

	if [ $# -eq 0 ] && [ "$FRESH" = 1 ]; then
		rm -rf "$OUTPUT"
	fi

	mkdir -p "$OUTPUT"
	cp "$CONFIG" "$OUTPUT/.config"
	make -C "$BUILDROOT" O="$OUTPUT" BR2_EXTERNAL="$X" BR2_DL_DIR="$DL_DIR" olddefconfig
	grep -E '^(BR2_[A-Za-z0-9_]+=|# BR2_[A-Za-z0-9_]+ is not set$)' "$CONFIG" | while IFS= read -r line; do
		case $line in
		"# "*) o=${line#\# }; o=${o%% *}; ! grep -q "^$o=" "$OUTPUT/.config" ;;
		*) grep -qxF -- "$line" "$OUTPUT/.config" ;;
		esac || { echo "build-lib32: not in the final config: $line" >&2; echo x; }
	done > "$OUTPUT/.xylem-missing"
	[ ! -s "$OUTPUT/.xylem-missing" ] || { echo "build-lib32: config line(s) dropped; stopping" >&2; exit 1; }

	# Patches on Buildroot's own packages, as in build.sh
	for n in sdl2; do
		want=$(find "$PATCH_DIR/$n" -maxdepth 1 -type f -name '*.patch' 2> /dev/null | LC_ALL=C sort | xargs -r cat | sha256sum | cut -d' ' -f1)
		if [ "$want" != "$(cat "$OUTPUT/.xylem-patches-$n" 2> /dev/null || true)" ] && ls -d "$OUTPUT"/build/"$n"-[0-9]* > /dev/null 2>&1; then
			make -s -C "$OUTPUT" "$n-dirclean"
		fi
		echo "$want" > "$OUTPUT/.xylem-patches-$n"
	done
	if [ $# -eq 0 ]; then
		make -s -C "$OUTPUT" libmali-xylem-dirclean
		if [ -d "$OUTPUT/per-package" ] && [ -d "$OUTPUT/target" ]; then
			rm -rf "$OUTPUT/target"
		fi
	fi
	make -C "$OUTPUT" -Otarget -j"$JOBS" -l"$LOAD" \
		BR2_JLEVEL="$MAKE_JLEVEL" NINJA_OPTS="-j$NINJA_JOBS -l$LOAD" \
		BR2_CCACHE_DIR="$CCACHE_DIR" "$@"
	[ $# -eq 0 ] || return 0

	T=$OUTPUT/target
	R=$OUTPUT/lib32-root
	PATCHELF=$OUTPUT/host/bin/patchelf
	READELF=$(echo "$OUTPUT"/host/bin/arm-*-readelf | cut -d' ' -f1)
	rm -rf "${OUTPUT:?}/lib32-root"
	mkdir -p "$R/usr/lib32" "$R/lib"
	cp -a "$T"/lib/*.so* "$R/usr/lib32/"
	cp -a "$T"/usr/lib/*.so* "$R/usr/lib32/"
	for d in alsa-lib pulseaudio; do
		for from in "$T/usr/lib/$d" "$T/usr/lib32/$d"; do
			[ -d "$from" ] || continue
			mkdir -p "$R/usr/lib32/$d"
			find "$from" -maxdepth 1 -name '*.so' -exec cp -a {} "$R/usr/lib32/$d/" \;
		done
	done
	rm -f "$R"/usr/lib32/*-gdb.py

	# The blob under the names programs load; Mesa stays out (with mali_kbase
	# loaded it finds no GPU)
	if [ -d "$T/usr/lib32/mali" ]; then
		cp -a "$T/usr/lib32/mali" "$R/usr/lib32/"
		# Keep the pinned vendor file intact instead of letting Buildroot's
		# RPATH pass rewrite its ELF notes again.
		mali=$(make -s --no-print-directory -C "$OUTPUT" printvars VARS='LIBMALI_XYLEM_DIR LIBMALI_XYLEM_SOURCE')
		mali_dir=$(printf '%s\n' "$mali" | sed -n 's/^LIBMALI_XYLEM_DIR=//p')
		mali_name=$(printf '%s\n' "$mali" | sed -n 's/^LIBMALI_XYLEM_SOURCE=//p')
		[ -n "$mali_dir" ] && [ -n "$mali_name" ]
		install -m 0755 "$mali_dir/$mali_name" "$R/usr/lib32/mali/libmali.so.1"
		rm -f "$R"/usr/lib32/libgallium-* "$R"/usr/lib32/libEGL.so* "$R"/usr/lib32/libGLES*.so* "$R"/usr/lib32/libgbm.so*
		for l in libEGL.so.1 libGLESv1_CM.so.1 libGLESv2.so.2 libgbm.so.1; do
			[ -e "$R/usr/lib32/mali/$l" ] || continue
			ln -s "mali/$l" "$R/usr/lib32/$l"
			ln -s "$l" "$R/usr/lib32/${l%.so.*}.so"
		done
		ln -sf mali/libmali.so.1 "$R/usr/lib32/libmali.so.1"
	fi

	# Folders named inside the libraries: their own, not the 64-bit ones
	for f in $(find "$R/usr/lib32" -type f -name '*.so*'); do
		[ "$f" != "$R/usr/lib32/mali/libmali.so.1" ] || continue
		rp=$("$READELF" -d "$f" 2> /dev/null | sed -n 's/.*R\(UN\)\?PATH.*\[\(.*\)\]/\2/p')
		case "$rp" in
		/usr/lib/*) "$PATCHELF" --set-rpath "$(echo "$rp" | sed 's#/usr/lib/#/usr/lib32/#g')" "$f" ;;
		esac
	done

	# The path in every 32-bit program
	ln -s ../usr/lib32/ld-linux-armhf.so.3 "$R/lib/ld-linux-armhf.so.3"
	box86=$R/usr/bin/box86
	install -D -m 0755 "$T/usr/bin/box86" "$box86"
	install -D -m 0644 "$T/usr/share/licenses/box86/LICENSE" "$R/usr/share/licenses/box86/LICENSE"
	sections=$("$READELF" -SW "$box86")
	if printf '%s\n' "$sections" | grep -q ' \.symtab '; then
		"${READELF%-readelf}-strip" "$box86"
	fi
	headers=$("$READELF" -lW "$box86")
	if ! printf '%s\n' "$headers" | grep -Fq '[Requesting program interpreter: /lib/ld-linux-armhf.so.3]' ||
		[ ! -f "$R/lib/ld-linux-armhf.so.3" ]; then
		echo "build-lib32: box86 must use the packaged /lib/ld-linux-armhf.so.3" >&2
		exit 1
	fi
	dynamic=$("$READELF" -dW "$box86")
	for lib in $(printf '%s\n' "$dynamic" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p'); do
		[ -f "$R/usr/lib32/$lib" ] || { echo "build-lib32: box86 needs missing library $lib" >&2; exit 1; }
	done

	mkdir -p "$OUTPUT/images"
	tmp_tar="$LIB32_CACHE/.tmp-$key-$$.tar"
	rm -f "$tmp_tar"
	tar -C "$R" --owner=0 --group=0 --numeric-owner -cf "$tmp_tar" .
	mv -f "$tmp_tar" "$cached_tar"
	cp -f "$cached_tar" "$OUTPUT/images/lib32.tar"
	echo "$lib32_hash" > "$OUTPUT/images/.xylem-lib32-hash"
	if [ $# -eq 0 ]; then
		make -C "$OUTPUT" -j1 \
			BR2_DL_DIR="$DL_DIR" BR2_CCACHE_DIR="$CCACHE_DIR" legal-info
		tmp_legal="$LIB32_CACHE/.tmp-$key-legal-$$.tar"
		rm -f "$tmp_legal"
		tar -C "$OUTPUT/legal-info" --owner=0 --group=0 --numeric-owner -cf "$tmp_legal" .
		mv -f "$tmp_legal" "$cached_legal_tar"
		cp -f "$cached_legal_tar" "$OUTPUT/images/lib32-legal-info.tar"
	fi
	echo "build-lib32: $(du -sk "$R" | cut -f1) KB in $(find "$R" -type f | wc -l) files ($cached_tar)"
}

if [ $# -eq 0 ]; then
	(
		flock 9
		if [ "$FRESH" != 1 ] && [ -s "$cached_tar" ] && { [ "$ENSURE_LEGAL" -eq 0 ] || [ -s "$cached_legal_tar" ]; }; then
			exit 0
		fi
		echo "build-lib32: building 32-bit root ($key)..." >&2
		build_lib32 >&2
	) 9>"$LIB32_CACHE/.lock"
	[ -s "$cached_tar" ] || { echo "build-lib32: failed to prepare $cached_tar" >&2; exit 1; }
	if [ "$ENSURE_LEGAL" -eq 1 ]; then
		[ -s "$cached_legal_tar" ] || { echo "build-lib32: failed to prepare $cached_legal_tar" >&2; exit 1; }
		echo "$cached_legal_tar"
	elif [ "$ENSURE" -eq 1 ]; then
		echo "$cached_tar"
	fi
else
	build_lib32 "$@"
fi
