# Setting up an RG DS Plus for xylem

From a new unit to a shell on xylem, for whoever joins the work. Written
2026-11-15, after the first unit booted; see `bring-up.md` for how it got
here and what's still open.

## What you need

- The RG DS Plus, and its stock SD card.
- A second microSD card for xylem, 4 GB or more. The image is about 1.4 GB
  (boot, root and data); the first boot keeps 1 GiB after it for a second
  root and makes the rest of the card a games partition (Eric's is 128 GB).
- A USB-C cable that carries data (some only charge), and a card reader.
- A Mac or a Linux machine with Docker (Docker Desktop on a Mac). Everything
  builds in a container; nothing else to install.
- Access to the private repository, Utility-Muffin-Research-Kitchen/xylem.

## 1. Keep the stock card

The RG DS Plus has no internal storage: the card is the whole system, and the
stock card is the only copy of stock. Image it before anything else, and boot
xylem from a different card.

On a Mac, with the stock card in the reader:

```sh
diskutil list external physical     # find the card, say /dev/disk4
diskutil unmountDisk /dev/disk4
sudo dd if=/dev/rdisk4 of=rg-ds-plus-stock.img bs=4m status=progress
```

Keep the image under `local/` in the repository (it's ignored by git) or
anywhere else safe. Writing it back to a card later restores stock.

## 2. Get the repository and add your SSH key

```sh
git clone git@github.com:Utility-Muffin-Research-Kitchen/xylem.git ~/Developer/UMRK/xylem
cd ~/Developer/UMRK/xylem
mkdir -p local
cp ~/.ssh/id_ed25519.pub local/authorized_keys
```

`local/authorized_keys` is how you log in: a development build (`make DEV=1`)
installs it for root, who has no password. It never goes into git.

## 3. Build the card image

```sh
make DEV=1
```

The first build takes a while: it builds the cross-compiler first. The result
is `out/xylem-rgdsplus-dev.img`. Logs go to the terminal; `make shell` gives
you a shell in the build container.

`DEV=1` makes a development image: your key in it, and dropbear started at
boot. `make VERSION=0.2` (with optional `NAME=beta2`, from a clean working
tree) builds a release, `out/xylem-rgdsplus.img`, with no key and no SSH, and
stops if either is left in the root or if `VERSION` is missing. Until the
card's setup file can turn SSH on, nobody can log in to a release.
`BOARD=name` builds another board's image; the RG DS Plus is the default and
the only one so far.

**After a pull, `make DEV=1` is usually enough.** Buildroot builds each part once
and doesn't notice when its inputs in the repository change, so the build
script looks for itself: it rebuilds the kernel when its patches, config or
device tree changed, busybox when its fragment did, the boot script when
`boot.cmd` did, and the boot screen every time. Two things it can't see: a
Buildroot option turned on or off for a package that is already built, and a
file taken out of an overlay, which stays in the root. After either, or when a
build behaves oddly, run `make rebuild` (with the same `DEV`, `VERSION` and
`BOARD`). It keeps the downloads and builds everything else again from the
repository, the cross-compiler included, so it takes about as long as the first
build.

The bootloader is already in the repository
(`buildroot/board/rgdsplus/bootloader/`), so the build uses it as is.
`make bootloader` rebuilds it from source (U-Boot plus Rockchip's DDR init,
SPL and BL31 from rkbin, all pinned).

## 4. Write the card

Find the card again every time: disk numbers change.

```sh
diskutil list external physical     # the xylem card, say /dev/disk4
diskutil unmountDisk /dev/disk4
sudo dd if=out/xylem-rgdsplus-dev.img of=/dev/rdisk4 bs=4m status=progress
diskutil eject /dev/disk4
```

On Linux, the same with `/dev/sdX` (check with `lsblk` first).

## 5. Boot it

- **The card** goes in the slot the stock card came in. The unit has two SD
  slots; the boot slot is the one wired to `sdmmc0`, which stock boots from.
- **The cable** goes in the port marked **DC/USB**, not the one marked OTG.
  DC/USB is the one that talks to a computer; the OTG port is host-only.
- **Power on** by holding the power button for half a second. After the first
  boot a quick tap is enough: xylem sets the power chip to switch on after
  100 ms instead of 500, and the setting stays while the battery is connected.
  Hold it for about 6 s to force it off.

The top LED goes amber as soon as the bootloader runs, then green when the
screens light. Both screens show the xylem boot screen, with how long the boot
took: the picture (about 0.49 s from the bootloader's start) and SSH up
(about 0.61 s). An LED that stays amber means the boot never got to the
picture. The bottom LED is lit while the battery charges.

On a new card, the first boot also makes the games partition: after SSH is up,
it adds an exFAT partition, labelled LEAF, over the rest of the card and
mounts it at `/mnt/sdcard` (`/etc/init.d/storage`; what it did goes to the
kernel log and to `xylem.log` on that partition). Every boot after that checks
it and mounts it, and writes nothing. On a computer, Windows shows only that
partition; a Mac shows BOOT too.

## 6. Log in

The unit shows up on the computer as a USB network adapter and hands out an
address by DHCP.

```sh
ssh root@10.60.0.1
```

The unit is 10.60.0.1; the computer gets 10.60.0.2. If it doesn't answer
after a reboot on a build from before 2026-11-23, unplug the cable and plug
it back in: see known issues.

`reboot` and `poweroff` work over SSH.

## 7. After a change: push it, and measure it

Once a unit runs a development image, a new build goes to it over the cable
instead of through the card reader:

```sh
make DEV=1
scripts/push.sh rgdsplus 10.60.0.1
```

It sends the files that differ, takes out what the new build no longer has,
and boots a new kernel once on trial: if that boot doesn't come up, a press of
reset boots the old kernel again. `--plan` shows what it would send without
sending it. It won't replace what keeps the unit reachable (busybox, libc,
the boot screen, dropbear, the cable network) unless told to with `--allow`,
and it won't push a release. The top of `scripts/push.sh` has the rest.

What a change costs at boot, as medians over ten reboots:

```sh
scripts/boots.sh -l before 10.60.0.1
```

Run it before and after, and put both tables in the PR.

## Known issues

- **The USB link after a warm reboot** sometimes didn't come up: the screen
  showed the boot finished, but the computer never saw the unit. Fixed on
  2026-11-23 (`linux/0019`; `bring-up.md` has the cause). On an older build,
  unplug the cable and plug it back in.
- **Windows didn't take the cable** ("USB device not recognized") on a build
  from before 2026-12-07; Linux and macOS did. Fixed: the gadget has a serial
  number now (`bring-up.md` has the cause).
- **Boot to shell and the screens so far.** No Wi-Fi, Bluetooth, audio out,
  GPU acceleration or Leaf yet.

## If something goes wrong

- **A kernel panic** reboots the unit after a second. Log in and read
  `/sys/fs/pstore/console-ramoops-0`: it holds the previous boot's kernel
  log, the panic included.
- **No card, or a card that doesn't boot:** with the cable in DC/USB and no
  card in, a reset puts the chip in Rockchip's maskrom mode, which shows up on
  the computer as USB device `2207:350a`. Useful for low-level debugging, not
  needed day to day.
- **Back to stock:** write the image from step 1 back to a card with `dd`.
