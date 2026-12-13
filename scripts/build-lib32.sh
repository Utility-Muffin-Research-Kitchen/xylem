#!/bin/sh
# Runs inside the build container (Makefile's lib32 target, or auto-run by
# scripts/build.sh when LIB32=1). Builds the 32-bit library root from
# buildroot/common/lib32.config into /work/output-lib32 and packs it as
# images/lib32.tar, for buildroot/common/post-build.sh to unpack:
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
# The loader looks in /lib and /usr/lib first (64-bit there: passed over) and
# then in /usr/lib32 (buildroot/external.mk), so programs need no
# LD_LIBRARY_PATH.
set -eu

X=/src/buildroot
BUILDROOT_VERSION=$(sed -n 's/^BUILDROOT_VERSION=//p' /src/scripts/build.sh)
BUILDROOT=/work/buildroot-$BUILDROOT_VERSION
OUTPUT=/work/output-lib32
CONFIG=$X/common/lib32.config
PATCH_DIR=$X/common/patches-portmaster

[ -f "$CONFIG" ] || { echo "build-lib32: $CONFIG is missing" >&2; exit 1; }

mkdir -p /work/dl
if [ ! -d "$BUILDROOT" ]; then
	tarball=/work/dl/buildroot-$BUILDROOT_VERSION.tar.xz
	[ -f "$tarball" ] || wget -q -O "$tarball" "https://buildroot.org/downloads/buildroot-$BUILDROOT_VERSION.tar.xz"
	tar -C /work -xf "$tarball"
fi

mkdir -p "$OUTPUT"
cp "$CONFIG" "$OUTPUT/.config"
make -C "$BUILDROOT" O="$OUTPUT" BR2_EXTERNAL="$X" BR2_DL_DIR=/work/dl olddefconfig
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
make -s -C "$OUTPUT" libmali-xylem-dirclean
make -C "$OUTPUT" "$@"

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
tar -C "$R" --owner=0 --group=0 --numeric-owner -cf "$OUTPUT/images/lib32.tar" .
lib32_hash=$(find "$X/common/lib32.config" "$X/common/patches-portmaster/sdl2" "$X/package/libmali-xylem" "$X/package/box86-xylem" /src/scripts/build-lib32.sh -type f 2>/dev/null | LC_ALL=C sort | xargs -r cat | sha256sum | cut -d' ' -f1)
echo "$lib32_hash" > "$OUTPUT/images/.xylem-lib32-hash"
echo "build-lib32: $(du -sk "$R" | cut -f1) KB in $(find "$R" -type f | wc -l) files"
