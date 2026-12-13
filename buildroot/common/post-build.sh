#!/bin/sh
# What every board's root gets once Buildroot has filled it, on every build.
#
# A release, the default, has no SSH key and no dropbear at boot: the setup
# file on the card's LEAF drive brings a key and turns SSH on
# (/usr/sbin/xylem-setup, xylem-ssh), so nobody logs in who hasn't put a key
# there, which is what an image for someone else wants.
# `make DEV=1` (XYLEM_DEV) makes a development image: your key from
# local/authorized_keys and dropbear started by rcS. local/ is gitignored, so
# the key never lands in the repository. The root is the same otherwise, but
# for where dropbear keeps its host keys.
#
# Both come from one build folder, so each step here undoes the other
# variant's: Buildroot never takes a file out of the root by itself.
set -eu

version=${XYLEM_VERSION:-}
name=${XYLEM_NAME:-}
commit=${XYLEM_COMMIT:-unknown}

if [ -n "${XYLEM_DEV:-}" ]; then
	: "${version:=dev}"
	[ "$version" = dev ] || {
		echo "post-build: DEV=1 cannot set VERSION=$version (a development image always has VERSION_ID=dev)" >&2
		exit 1
	}
	[ -z "$name" ] || [ "$name" = dev ] || {
		echo "post-build: DEV=1 cannot set NAME=$name" >&2
		exit 1
	}
	name=dev
else
	case $version in
	"" | .* | *. | *..* | *[!0123456789.]*)
		echo "post-build: release requires VERSION=X.Y (digits and dots, got '$version'); run make DEV=1 for a development image" >&2
		exit 1
		;;
	esac
	case $commit in
	"" | unknown | unknown-*)
		echo "post-build: refusing a release build with unknown git commit ($commit); run from a git checkout or use make DEV=1" >&2
		exit 1
		;;
	*-dirty)
		echo "post-build: refusing a release build from a dirty tree ($commit); commit or stash changes, or run make DEV=1" >&2
		exit 1
		;;
	esac
	if [ -z "${commit#"${commit%%[![:space:]]*}"}" ]; then
		echo "post-build: refusing a release build with blank git commit; run from a git checkout or use make DEV=1" >&2
		exit 1
	fi
	: "${name:=$version}"
	nl='
'
	cr=$(printf '\r')
	case $name in
	*\"* | *\'* | *\\* | *\$* | *\`* | *"$nl"* | *"$cr"*)
		echo "post-build: NAME must be a single line without quotes or shell metacharacters" >&2
		exit 1
		;;
	esac
	if [ -z "${name#"${name%%[![:space:]]*}"}" ]; then
		echo "post-build: NAME cannot be blank" >&2
		exit 1
	fi
fi

KEYS=$BR2_EXTERNAL_XYLEM_PATH/../local/authorized_keys
INITD=$TARGET_DIR/etc/init.d

leaf_enabled=
if grep -qx 'BR2_XYLEM_LEAF=y' "$BR2_CONFIG"; then
	leaf_enabled=1
fi
if [ -n "${XYLEM_LEAF_ZIP:-}" ]; then
	[ -z "${XYLEM_DEV:-}" ] || { echo "post-build: LEAF_ZIP cannot be set with DEV=1" >&2; exit 1; }
	[ -n "$leaf_enabled" ] || { echo "post-build: LEAF_ZIP cannot be set when Leaf is disabled (LEAF=0)" >&2; exit 1; }
fi

if [ -n "${XYLEM_DEV:-}" ]; then
	# Without a key the image boots with no way to log in: root has no
	# password and dropbear turns down an empty one
	[ -s "$KEYS" ] || { echo "post-build: DEV=1 needs local/authorized_keys: copy your SSH public key there" >&2; exit 1; }
	install -d -m 700 "$TARGET_DIR/root/.ssh"
	install -m 600 "$KEYS" "$TARGET_DIR/root/.ssh/authorized_keys"
	# dropbear's script back under the name rcS runs, if a release build
	# here moved it aside
	[ -f "$INITD/S50dropbear" ] || mv "$INITD/dropbear" "$INITD/S50dropbear"
	# Host keys in RAM, made again every boot, as Buildroot has them: rcS
	# starts dropbear before /data/xylem/ssh can be counted on
	ln -sfn /var/run/dropbear "$TARGET_DIR/etc/dropbear"
else
	rm -rf "$TARGET_DIR/root/.ssh"
	# Kept, under a name rcS doesn't run: xylem-ssh starts dropbear once the
	# setup file has turned SSH on
	[ ! -f "$INITD/S50dropbear" ] || mv -f "$INITD/S50dropbear" "$INITD/dropbear"
	# Host keys on the data partition, where xylem-ssh makes them, so the
	# unit keeps its key from one boot to the next
	ln -sfn /data/xylem/ssh "$TARGET_DIR/etc/dropbear"
fi

# rcS runs only what xylem needs: the USB gadget (S10usbgadget, which also
# brings up loopback) and, in a development image, dropbear. Packages install
# these others; each was measured at 10-30 ms of boot, and none earns it here:
#   S01seedrng   urandom-scripts: the kernel seeds its own RNG (5.18 and later)
#   S01syslogd   busybox: dmesg and pstore cover logging
#   S02klogd     busybox: likewise
#   S02sysctl    busybox: no sysctl.conf settings
#   S11modules   init scripts: nothing loads a module at boot; xylem-radio and
#                xylem-gpu load their own when asked
#   S40network   ifupdown-scripts: only loopback, now in S10usbgadget
#   S50crond     busybox: nothing to schedule
#   S10udevd     eudev: xylem-weston starts it, so a boot to SSH doesn't
#                wait on udev
for script in S01seedrng S01syslogd S02klogd S02sysctl S10udevd S11modules S40network S50crond; do
	rm -f "$INITD/$script"
done

# Mount points for /etc/init.d/storage: the data partition, the games
# partition and the second card. The root stays read-only, so they can't be
# made at boot, and empty folders don't survive git.
install -d -m 755 "$TARGET_DIR/data" "$TARGET_DIR/mnt/sdcard" "$TARGET_DIR/roms"

# The radios (xylem-radio): nothing of Bluetooth starts at boot by itself,
# and BlueZ's state (its pairings) lives on the data partition
if [ -x "$TARGET_DIR/usr/sbin/xylem-radio" ]; then
	rm -f "$TARGET_DIR/etc/init.d/S30dbus-daemon" "$TARGET_DIR/etc/init.d/S30dbus" \
		"$TARGET_DIR/etc/init.d/S40bluetoothd"
	mkdir -p "$TARGET_DIR/var/lib"
	[ -L "$TARGET_DIR/var/lib/bluetooth" ] || rm -rf "$TARGET_DIR/var/lib/bluetooth"
	ln -sfn /data/xylem/bluetooth "$TARGET_DIR/var/lib/bluetooth"
fi

# fsck.fat where a frontend's card repair looks for it, as on stock firmware;
# dosfstools installs it in /sbin
if [ -x "$TARGET_DIR/sbin/fsck.fat" ]; then
	mkdir -p "$TARGET_DIR/usr/sbin"
	ln -sf ../../sbin/fsck.fat "$TARGET_DIR/usr/sbin/fsck.fat"
fi

# Finder leaves .DS_Store files in the overlay folders on a Mac
find "$TARGET_DIR" -name .DS_Store -delete

# The board file, which the board's overlay brings: what common scripts and a
# frontend read instead of testing a board's name. It has to be there, and to
# name the board this build is for.
board=$(sed -n 's/^BR2_XYLEM_BOARD="\(.*\)"$/\1/p' "$BR2_CONFIG")
grep -qx "XYLEM_BOARD=$board" "$TARGET_DIR/etc/xylem/board" 2> /dev/null || {
	echo "post-build: board/$board's overlay needs etc/xylem/board saying XYLEM_BOARD=$board" >&2
	exit 1
}

# The Leaf layer (BR2_XYLEM_LEAF): init entries, optional bundled Leaf zip,
# and clean removal when LEAF=0 toggles in the same build folder
inittab=$TARGET_DIR/etc/inittab
if [ -n "$leaf_enabled" ]; then
	awk '
		$0 == "::respawn:/etc/init.d/leaf run" || $0 == "::shutdown:/etc/init.d/leaf shutdown" { next }
		{
			if (!shut && /^::shutdown:/) {
				print "::shutdown:/etc/init.d/leaf shutdown"
				shut = 1
			}
			print
			if (!respawn && $0 == "::once:/usr/sbin/xylem-setup boot") {
				print "::respawn:/etc/init.d/leaf run"
				respawn = 1
			}
		}
		END { if (!respawn || !shut) exit 1 }
	' "$inittab" > "$inittab.new" && mv "$inittab.new" "$inittab" || {
		echo "post-build: couldn't add Leaf entries to etc/inittab" >&2
		rm -f "$inittab.new"
		exit 1
	}
else
	awk '$0 != "::respawn:/etc/init.d/leaf run" && $0 != "::shutdown:/etc/init.d/leaf shutdown"' \
		"$inittab" > "$inittab.new" && mv "$inittab.new" "$inittab"
	rm -f "$TARGET_DIR/etc/init.d/leaf" \
		"$TARGET_DIR/etc/xylem/takes-boot" \
		"$TARGET_DIR/etc/xylem/takes-power-button" \
		"$TARGET_DIR/etc/xylem/weston-restart" \
		"$TARGET_DIR/usr/sbin/leaf-install" \
		"$TARGET_DIR/usr/sbin/leaf-storage-repair"
fi

BUNDLE=$TARGET_DIR/usr/share/xylem/leaf-bundle
rm -rf "$BUNDLE"
if [ -n "${XYLEM_LEAF_ZIP:-}" ]; then
	case $XYLEM_LEAF_ZIP in
	/*) zip=$XYLEM_LEAF_ZIP ;;
	*) zip=$BR2_EXTERNAL_XYLEM_PATH/../$XYLEM_LEAF_ZIP ;;
	esac
	case ${zip##*/} in
	[Ll]eaf*-xylem-"$board".zip | [Ll]eaf*-xylem-"$board"[!a-z0-9]*.zip) ;;
	*) echo "post-build: LEAF_ZIP isn't a Leaf zip for this board ($board): $XYLEM_LEAF_ZIP" >&2; exit 1 ;;
	esac
	[ -f "$zip" ] || { echo "post-build: no LEAF_ZIP at $XYLEM_LEAF_ZIP" >&2; exit 1; }
	for_board=$(unzip -p "$zip" ".system/leaf/platforms/$board/launcher/xylem-release" 2> /dev/null | sed -n 's/^platform=//p' | head -n 1)
	[ "$for_board" = "$board" ] || {
		echo "post-build: LEAF_ZIP holds no Leaf for this board ($board): $XYLEM_LEAF_ZIP" >&2
		exit 1
	}
	mkdir -p "$BUNDLE"
	cp "$zip" "$BUNDLE/"
	echo "post-build: the image carries ${zip##*/}"
fi

# What this image is, in /etc/xylem/version (read by /usr/sbin/xylem-update)
# and in place of Buildroot's own os-release: xylem, its version
# (make VERSION=), its name (make NAME=, defaulting to VERSION), the commit
# it was built from and the board. Both come from the same values so
# os-release and /etc/xylem/version never disagree.
mkdir -p "$TARGET_DIR/etc/xylem"
{
	echo "version $version"
	echo "build $commit"
	[ -z "$name" ] || echo "name $name"
} > "$TARGET_DIR/etc/xylem/version"
if grep -qx 'BR2_TOOLCHAIN_EXTERNAL=y' "$BR2_CONFIG"; then
	tc_path=$(sed -n 's/^BR2_TOOLCHAIN_EXTERNAL_PATH="\(.*\)"$/\1/p' "$BR2_CONFIG")
	toolchain_sdk=${tc_path##*/}
	: "${toolchain_sdk:=external}"
else
	toolchain_sdk=internal
fi
rm -f "$TARGET_DIR/etc/os-release"
cat > "$TARGET_DIR/usr/lib/os-release" <<EOT
NAME="xylem"
ID=xylem
ID_LIKE=buildroot
VERSION="$name ($commit)"
VERSION_ID=$version
BUILD_ID=$commit
PRETTY_NAME="xylem $name"
VARIANT_ID=$board
XYLEM_TOOLCHAIN_SDK=$toolchain_sdk
EOT
[ -z "$leaf_enabled" ] || echo 'OS_NAME="Leaf"' >> "$TARGET_DIR/usr/lib/os-release"
ln -s ../usr/lib/os-release "$TARGET_DIR/etc/os-release"

# The system's EGL, GLES and GBM are the Mali blob's wrappers
# (package/libmali-xylem), and no Mesa driver is in the root: checked, or
# the build stops
if [ -d "$TARGET_DIR/usr/lib/mali" ]; then
	for f in libEGL.so.1 libGLESv2.so.2 libGLESv1_CM.so.1 libgbm.so.1; do
		[ -f "$TARGET_DIR/usr/lib/$f" ] && [ ! -L "$TARGET_DIR/usr/lib/$f" ] ||
			{ echo "post-build: usr/lib/$f isn't the Mali blob's wrapper" >&2; exit 1; }
	done
	[ ! -e "$TARGET_DIR/usr/lib/dri" ] && [ ! -e "$TARGET_DIR/usr/lib/gbm" ] ||
		{ echo "post-build: a Mesa driver in the root (usr/lib/dri or usr/lib/gbm)" >&2; exit 1; }
fi

# The 32-bit library root (scripts/build-lib32.sh, LIB32=1): remove any stale
# 32-bit files first so toggling LIB32=0 / LIB32=1 in one output folder stays clean.
rm -rf "$TARGET_DIR/usr/lib32" "$TARGET_DIR/lib/ld-linux-armhf.so.3" \
	"$TARGET_DIR/usr/bin/box86" "$TARGET_DIR/usr/share/licenses/box86"
if [ "${XYLEM_LIB32:-}" = 1 ]; then
	lib32_tar=${XYLEM_LIB32_TAR:-/work/output-lib32/images/lib32.tar}
	[ -f "$lib32_tar" ] || { echo "post-build: missing 32-bit library root at $lib32_tar" >&2; exit 1; }
	tar -C "$TARGET_DIR" -xf "$lib32_tar"
	[ -f "$TARGET_DIR/usr/lib32/mali/libmali.so.1" ] && [ ! -L "$TARGET_DIR/usr/lib32/mali/libmali.so.1" ] ||
		{ echo "post-build: usr/lib32/mali/libmali.so.1 missing or a symlink" >&2; exit 1; }
	[ -f "$TARGET_DIR/usr/lib32/mali/libmali-hook.so.1" ] ||
		{ echo "post-build: usr/lib32/mali/libmali-hook.so.1 missing" >&2; exit 1; }
	for f in libEGL.so.1 libGLESv2.so.2 libGLESv1_CM.so.1 libgbm.so.1; do
		[ -f "$TARGET_DIR/usr/lib32/mali/$f" ] && [ -e "$TARGET_DIR/usr/lib32/$f" ] ||
			{ echo "post-build: usr/lib32/$f isn't the 32-bit Mali blob's wrapper" >&2; exit 1; }
	done
	[ -e "$TARGET_DIR/lib/ld-linux-armhf.so.3" ] && [ -x "$TARGET_DIR/usr/bin/box86" ] ||
		{ echo "post-build: 32-bit loader or box86 missing after unpacking $lib32_tar" >&2; exit 1; }
	[ ! -e "$TARGET_DIR/usr/lib32/dri" ] && [ ! -e "$TARGET_DIR/usr/lib32/gbm" ] &&
		! ls "$TARGET_DIR"/usr/lib32/libgallium-* > /dev/null 2>&1 ||
		{ echo "post-build: a 32-bit Mesa driver in the root (usr/lib32)" >&2; exit 1; }
fi

if grep -qx 'BR2_PACKAGE_PORTMASTER_FLOOR_XYLEM=y' "$BR2_CONFIG"; then
	[ -x "$TARGET_DIR/bin/bash" ] || { echo "post-build: bin/bash missing from PortMaster floor" >&2; exit 1; }
	[ "$(readlink "$TARGET_DIR/bin/sh" 2> /dev/null || true)" = busybox ] ||
		{ echo "post-build: bin/sh must stay BusyBox on PortMaster floor" >&2; exit 1; }
	for f in usr/bin/pm-floor usr/bin/systemctl usr/bin/retroarch usr/gnu/bin/tar usr/gnu/bin/stat usr/bin/taskset usr/bin/getconf usr/bin/ldd; do
		[ -x "$TARGET_DIR/$f" ] || { echo "post-build: $f missing or not executable on PortMaster floor" >&2; exit 1; }
	done
	for f in pgrep pkill; do
		[ -x "$TARGET_DIR/usr/bin/$f" ] || [ -x "$TARGET_DIR/bin/$f" ] ||
			{ echo "post-build: $f missing or not executable on PortMaster floor" >&2; exit 1; }
	done
	[ -x "$TARGET_DIR/sbin/zramctl" ] || [ -x "$TARGET_DIR/usr/sbin/zramctl" ] ||
		{ echo "post-build: zramctl missing or not executable on PortMaster floor" >&2; exit 1; }
	[ -f "$TARGET_DIR/usr/share/portmaster-floor/env" ] ||
		{ echo "post-build: usr/share/portmaster-floor/env missing on PortMaster floor" >&2; exit 1; }
fi

# What in the image isn't xylem's, and where it comes from
install -D -m 0644 "$BR2_EXTERNAL_XYLEM_PATH/../THIRD-PARTY.md" \
	"$TARGET_DIR/usr/share/licenses/xylem/THIRD-PARTY.md"

# libstdc++ comes with a helper for a debugger on the build machine. Nothing
# on the unit reads it.
rm -f "$TARGET_DIR"/usr/lib/libstdc++.so.*-gdb.py

# The external glibc toolchain sysroot carries obsolete libnsl.so.1; drop it
# while keeping usr/bin/ldd intact.
rm -f "$TARGET_DIR/lib/libnsl.so.1"

# tzdata installs each zone twice: posix/ (which the top-level names link to)
# and right/, the leap-second variants, which nothing here reads. 1.5 MB.
rm -rf "$TARGET_DIR/usr/share/zoneinfo/right"

# A development image lists what this build puts in the root, one path per
# line: scripts/push.sh takes out of a running unit what a newer build no
# longer has, and replaces the list with the new build's. A release isn't
# pushed to, and has no list. Written last among the root's files, to a
# place outside the root first, so it doesn't list itself half-made.
if [ -n "${XYLEM_DEV:-}" ]; then
	(
		cd "$TARGET_DIR"
		find . \( -type f -o -type l \) | sed 's#^\./##' |
			grep -v -E '^(dev|proc|sys|run|tmp)/|^etc/xylem/files$|^THIS_IS_NOT_YOUR_ROOT_FILESYSTEM$' |
			LC_ALL=C sort
	) > "$BUILD_DIR/.xylem-files"
	install -m 0644 "$BUILD_DIR/.xylem-files" "$TARGET_DIR/etc/xylem/files"
else
	rm -f "$TARGET_DIR/etc/xylem/files"
fi

# A release is checked, or the build stops: no key anywhere in the root, and
# nothing that starts SSH at boot
if [ -z "${XYLEM_DEV:-}" ]; then
	bad=
	for f in $(cd "$TARGET_DIR" && find . \( -name 'authorized_keys*' -o -name 'id_*' -path '*/.ssh/*' \)); do
		echo "post-build: an SSH key in a release's root: ${f#./}" >&2
		bad=1
	done
	if [ -e "$INITD/S50dropbear" ]; then
		echo "post-build: a release's rcS would start dropbear (etc/init.d/S50dropbear)" >&2
		bad=1
	fi
	# The way in a release has: the setup file, the SSH switch, the debug
	# report, the updater, and init running the setup file and the updater
	for f in usr/sbin/xylem-setup usr/sbin/xylem-ssh usr/sbin/xylem-report usr/sbin/xylem-update; do
		[ -x "$TARGET_DIR/$f" ] || { echo "post-build: not in a release's root, or not executable: $f" >&2; bad=1; }
	done
	grep -qx '::once:/usr/sbin/xylem-setup boot' "$TARGET_DIR/etc/inittab" ||
		{ echo "post-build: a release's inittab doesn't run xylem-setup" >&2; bad=1; }
	grep -qx '::sysinit:/usr/sbin/xylem-update boot' "$TARGET_DIR/etc/inittab" ||
		{ echo "post-build: a release's inittab doesn't run xylem-update" >&2; bad=1; }
	if [ -n "$leaf_enabled" ]; then
		for f in etc/init.d/leaf usr/sbin/leaf-install usr/sbin/leaf-storage-repair \
			etc/xylem/takes-boot etc/xylem/weston-restart; do
			[ -x "$TARGET_DIR/$f" ] || { echo "post-build: not in a release's root, or not executable: $f" >&2; bad=1; }
		done
		[ -e "$TARGET_DIR/etc/xylem/takes-power-button" ] ||
			{ echo "post-build: not in a release's root: etc/xylem/takes-power-button" >&2; bad=1; }
		grep -qx '::respawn:/etc/init.d/leaf run' "$TARGET_DIR/etc/inittab" ||
			{ echo "post-build: a release's inittab doesn't run leaf" >&2; bad=1; }
		grep -qx '::shutdown:/etc/init.d/leaf shutdown' "$TARGET_DIR/etc/inittab" ||
			{ echo "post-build: a release's inittab doesn't stop leaf at shutdown" >&2; bad=1; }
	fi
	# The root stays read-only in use: nothing in init's table may remount it
	if grep -v '^#' "$TARGET_DIR/etc/inittab" | grep -q 'remount,rw'; then
		echo "post-build: etc/inittab would remount the root read-write" >&2
		bad=1
	fi
	[ -z "$bad" ] || { echo "post-build: not a release; stopping (make DEV=1 for a development image)" >&2; exit 1; }
fi
