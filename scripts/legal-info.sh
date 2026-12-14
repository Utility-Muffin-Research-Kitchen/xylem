#!/bin/sh
# Collect Buildroot legal-info for BOARD (and the 32-bit library root when
# LIB32=1) inside /work/legal-info-stage-BOARD (and /work/legal-info-stage-lib32)
# for Makefile's legal-info target to copy to out/.
#
# When built with the cached external toolchain, merges the SDK's saved
# legal-info (glibc, gcc-final, linux-headers, host toolchain tools) into the
# board's manifest and drops the synthetic toolchain-external-custom row.
#
#   legal-info.sh BOARD
set -eu

BOARD=${1:?usage: legal-info.sh BOARD}
OUTPUT=${XYLEM_OUTPUT:-/work/output-$BOARD}
STAGE=/work/legal-info-stage-$BOARD
LIB32_STAGE=/work/legal-info-stage-lib32
SDK_STAGE=

cleanup() {
	[ -z "$SDK_STAGE" ] || rm -rf "$SDK_STAGE"
}
trap cleanup EXIT

XYLEM_JOBS=1 sh /src/scripts/build.sh "$BOARD" legal-info

[ -d "$OUTPUT/legal-info" ] || {
	echo "legal-info: missing $OUTPUT/legal-info" >&2
	exit 1
}

rm -rf "$STAGE" "$LIB32_STAGE"
cp -a "$OUTPUT/legal-info" "$STAGE"

if grep -qx 'BR2_TOOLCHAIN_EXTERNAL=y' "$OUTPUT/.config" 2>/dev/null; then
	SDK_PATH=$(sh /src/scripts/toolchain.sh --ensure)
	SDK_TAR=$SDK_PATH/share/xylem-toolchain-legal-info.tar
	[ -f "$SDK_TAR" ] || {
		echo "legal-info: missing $SDK_TAR (rebuild toolchain cache)" >&2
		exit 1
	}
	SDK_STAGE=/work/legal-info-sdk-$$
	rm -rf "$SDK_STAGE"
	mkdir -p "$SDK_STAGE"
	tar -C "$SDK_STAGE" -xf "$SDK_TAR"

	python3 - "$STAGE" "$SDK_STAGE" <<'PYEOF'
import csv
import os
import shutil
import sys

stage_dir, sdk_dir = sys.argv[1], sys.argv[2]

def merge_manifest(filename, drop_pkgs=()):
    board_path = os.path.join(stage_dir, filename)
    sdk_path = os.path.join(sdk_dir, filename)
    if not os.path.exists(board_path) or not os.path.exists(sdk_path):
        return
    with open(board_path, newline="", encoding="utf-8") as f:
        board_rows = list(csv.reader(f))
    with open(sdk_path, newline="", encoding="utf-8") as f:
        sdk_rows = list(csv.reader(f))
    if not board_rows or not sdk_rows:
        return
    header = board_rows[0]
    merged = [r for r in board_rows[1:] if r and r[0] not in drop_pkgs]
    seen = {r[0] for r in merged}
    for r in sdk_rows[1:]:
        if r and r[0] not in drop_pkgs and r[0] not in seen:
            merged.append(r)
            seen.add(r[0])
    with open(board_path, "w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f, quoting=csv.QUOTE_ALL, lineterminator="\n")
        writer.writerow(header)
        writer.writerows(merged)

merge_manifest("manifest.csv", drop_pkgs=("toolchain-external-custom",))
merge_manifest("host-manifest.csv")

for sub in ("licenses", "host-licenses", "sources", "host-sources"):
    src_sub = os.path.join(sdk_dir, sub)
    dst_sub = os.path.join(stage_dir, sub)
    if not os.path.isdir(src_sub):
        continue
    os.makedirs(dst_sub, exist_ok=True)
    for entry in os.listdir(src_sub):
        if entry.startswith("toolchain-external-custom"):
            continue
        s = os.path.join(src_sub, entry)
        d = os.path.join(dst_sub, entry)
        if os.path.exists(d):
            continue
        if os.path.isdir(s):
            shutil.copytree(s, d, symlinks=True)
        else:
            shutil.copy2(s, d)
PYEOF
fi

if [ "${XYLEM_LIB32:-0}" = 1 ]; then
	LIB32_LEGAL_TAR=$(sh /src/scripts/build-lib32.sh --ensure-legal-info)
	mkdir -p "$LIB32_STAGE"
	tar -C "$LIB32_STAGE" -xf "$LIB32_LEGAL_TAR"
fi
