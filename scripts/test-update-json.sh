#!/bin/sh
# Tests xylem-update.json (scripts/update-json.py) on small update files that
# scripts/update-pack.sh makes: both boards in one manifest, sizes and hashes
# as the files have them, the manifest's hash as the updater reckons it
# (xylem-update: the SHA-256 of the manifest member), and what is refused or
# left out, and that CHANNEL has no default. No build and no Docker.
#
#   scripts/test-update-json.sh
set -u
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d) || exit 1
trap 'rm -rf "${T:?}"' EXIT
# On a Mac its tar would add ._ members, which no real update file has
export COPYFILE_DISABLE=1
pass=0 fail=0
check() {
	if eval "$2"; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1"; fi
}

printf root > "$T/root"
printf kernel > "$T/kernel"
printf dtb > "$T/dtb"
# The U-Boot script header update-pack.sh looks for: 27 05 19 56, type 6
{ printf '\047\005\031\126'; head -c 26 /dev/zero; printf '\006'; head -c 33 /dev/zero; } > "$T/scr"

# One folder a case, as out/ is one release's
O=
new_out() { O=$T/$1; mkdir "$O"; }
pack() { # pack BOARD CHAIN VERSION BUILD NAME
	sh scripts/update-pack.sh "$O/xylem-$1-$2-$3.xup" "$T/root" "$T/kernel" "$T/dtb" "$T/scr" "$@" > /dev/null
}
run() { python3 -I scripts/update-json.py "$O" "$@" > "$T/log" 2>&1; }
# j EXPRESSION: true of the manifest, d
j() { python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); sys.exit(not eval(sys.argv[2]))' "$O/xylem-update.json" "$1"; }
M=xylem-mlp1-mainline-0.2.xup

echo "== 1. one board"
new_out one
pack mlp1 mainline 0.2 a1b2c3d "beta 2"
check "written" 'run $M stable'
check "the release" 'j "[d[k] for k in (\"schema\", \"product\", \"version\", \"build\", \"name\", \"channel\")] == [1, \"xylem\", \"0.2\", \"a1b2c3d\", \"beta 2\", \"stable\"]"'
check "one target" 'j "list(d[\"targets\"]) == [\"mlp1\"] and list(d[\"targets\"][\"mlp1\"]) == [\"mainline\"]"'
A='d["targets"]["mlp1"]["mainline"]["artifact"]'
check "kind and name" 'j "$A[\"kind\"] == \"xylem_xup\" and $A[\"name\"] == \"$M\""'
check "size" 'j "$A[\"size\"] == $(wc -c < "$O/$M")"'
check "the file's SHA-256" 'j "$A[\"sha256\"] == \"$(sha256sum < "$O/$M" | cut -c1-64)\""'
check "the manifest's SHA-256, the updater's ID" \
	'j "$A[\"manifest_sha256\"] == \"$(tar -xOf "$O/$M" manifest | sha256sum | cut -c1-64)\""'
check "no min_leaf_version unless one is set" 'j "\"min_leaf_version\" not in d[\"targets\"][\"mlp1\"][\"mainline\"]"'

echo "== 2. the second board, and a second chain"
pack rgdsplus mainline 0.2 a1b2c3d "beta 2"
pack mlp1 rkuboot 0.2 a1b2c3d "beta 2"
echo 1.0.0-beta.2 > "$T/min-leaf"
touch "$O/._$M"
check "written" 'run xylem-rgdsplus-mainline-0.2.xup beta "$T/min-leaf"'
check "every target" 'j "sorted((b, c) for b in d[\"targets\"] for c in d[\"targets\"][b]) == [(\"mlp1\", \"mainline\"), (\"mlp1\", \"rkuboot\"), (\"rgdsplus\", \"mainline\")]"'
check "each names its own file" 'j "all(t[\"artifact\"][\"name\"] == \"xylem-%s-%s-0.2.xup\" % (b, c) for b in d[\"targets\"] for c, t in d[\"targets\"][b].items())"'
check "the channel" 'j "d[\"channel\"] == \"beta\""'
check "min_leaf_version on each" 'j "all(t[\"min_leaf_version\"] == \"1.0.0-beta.2\" for b in d[\"targets\"].values() for t in b.values())"'

echo "== 3. another release's file is left out"
pack rgdsplus mainline 0.2 fffffff "beta 2"
check "written" 'run $M stable'
check "another build's isn't in it" 'j "list(d[\"targets\"]) == [\"mlp1\"]"'
check "and is named" 'grep -q "xylem-rgdsplus-mainline-0.2.xup is another release" "$T/log"'

echo "== 4. no name"
new_out unnamed
pack mlp1 mainline 0.2 a1b2c3d ""
check "written" 'run $M stable'
check "no name field" 'j "\"name\" not in d"'

echo "== 5. refused, with no manifest written"
refused() { # refused WHAT PATTERN ARGS...
	what=$1
	pat=$2
	shift 2
	rm -f "${O:?}/xylem-update.json"
	if ! run "$@" && [ ! -e "$O/xylem-update.json" ] && grep -q -- "$pat" "$T/log"; then
		pass=$((pass + 1)); echo "ok   $what"
	else
		fail=$((fail + 1)); echo "FAIL $what"
	fi
}
new_out bad
pack mlp1 mainline 0.2 a1b2c3d ""
refused "a channel that isn't one" "CHANNEL=nightly: stable or beta" "$M" nightly
echo 1.0 > "$T/bad-leaf"
refused "a bad min-leaf-version" "holds '1\.0', not one Leaf version" "$M" stable "$T/bad-leaf"
mv "$O/$M" "$O/xylem-rgdsplus-mainline-0.2.xup"
refused "a file named for another board" "its manifest is for mlp1 mainline 0\.2" xylem-rgdsplus-mainline-0.2.xup stable
echo junk > "$O/xylem-rgdsplus-mainline-0.2.xup"
refused "a file that isn't an update" "not an update file" xylem-rgdsplus-mainline-0.2.xup stable

echo "== 6. make update's CHANNEL has no default"
channel() { make -s channel "$@" > "$T/log" 2>&1; }
check "none: stops" '! channel && grep -q "CHANNEL=stable or CHANNEL=beta" "$T/log"'
check "empty: stops" '! channel CHANNEL='
check "another one: stops" '! channel CHANNEL=nightly'
check "two: stops" '! channel "CHANNEL=stable beta"'
check "stable" 'channel CHANNEL=stable'
check "beta" 'channel CHANNEL=beta'
check "update asks first" 'grep -q "^update: channel " Makefile'

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
