#!/bin/sh
"$1" -v 2>&1 | sed 's:/cache/toolchain/[^/]*/:/TOOLCHAIN/:g; s:/work/toolchain/[^/]*/:/TOOLCHAIN/:g'
case $0 in
*/*) SCRIPT_DIR=${0%/*} ;;
*) SCRIPT_DIR=. ;;
esac
PATCH_DIR=$SCRIPT_DIR/../buildroot/common/patches
if [ -d "$PATCH_DIR" ]; then
	found=0
	for d in "$PATCH_DIR"/binutils* "$PATCH_DIR"/gcc* "$PATCH_DIR"/glibc* "$PATCH_DIR"/linux-headers* "$PATCH_DIR"/gmp* "$PATCH_DIR"/mpfr* "$PATCH_DIR"/mpc* "$PATCH_DIR"/isl* "$PATCH_DIR"/zlib* "$PATCH_DIR"/zstd* "$PATCH_DIR"/m4* "$PATCH_DIR"/bison* "$PATCH_DIR"/flex* "$PATCH_DIR"/pkgconf* "$PATCH_DIR"/patchelf* "$PATCH_DIR"/ccache*; do
		[ -e "$d" ] && { found=1; break; }
	done
	if [ "$found" -eq 1 ]; then
		(
			cd "$PATCH_DIR" || exit 0
			for d in binutils* gcc* glibc* linux-headers* gmp* mpfr* mpc* isl* zlib* zstd* m4* bison* flex* pkgconf* patchelf* ccache*; do
				[ -e "$d" ] || continue
				find "$d" -type f
			done | LC_ALL=C sort | while IFS= read -r f; do
				printf 'PATCH=%s %s\n' "$f" "$(sha256sum "$f" | cut -d' ' -f1)"
			done
		)
	fi
fi
