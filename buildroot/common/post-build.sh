#!/bin/sh
# Install the developer's SSH public key, if local/authorized_keys exists.
# local/ is gitignored, so the key never lands in the repository. Without a key
# nobody can log in over SSH (root has no password and dropbear turns down an
# empty one), which is what a release wants.
set -eu
KEYS=$BR2_EXTERNAL_XYLEM_PATH/../local/authorized_keys

if [ -f "$KEYS" ]; then
	install -d -m 700 "$TARGET_DIR/root/.ssh"
	install -m 600 "$KEYS" "$TARGET_DIR/root/.ssh/authorized_keys"
fi

# dropbear over the cable needs a login; root has none. Allow root login and,
# for night-one bring-up only, let it in with no password so a shell is
# reachable even before a key is installed. Tighten this before any release.
if [ -f "$TARGET_DIR/etc/ssh/sshd_config" ]; then :; fi

# rcS runs only what xylem needs: the USB gadget (S10usbgadget, which also
# brings up loopback) and dropbear. Packages install these others; each was
# measured at 10-30 ms of boot, and none earns it here:
#   S01seedrng   urandom-scripts: the kernel seeds its own RNG (5.18 and later)
#   S01syslogd   busybox: dmesg and pstore cover logging
#   S02klogd     busybox: likewise
#   S02sysctl    busybox: no sysctl.conf settings
#   S11modules   init scripts: the kernel has no modules
#   S40network   ifupdown-scripts: only loopback, now in S10usbgadget
#   S50crond     busybox: nothing to schedule
for script in S01seedrng S01syslogd S02klogd S02sysctl S11modules S40network S50crond; do
	rm -f "$TARGET_DIR/etc/init.d/$script"
done

# Finder leaves .DS_Store files in the overlay folders on a Mac
find "$TARGET_DIR" -name .DS_Store -delete
