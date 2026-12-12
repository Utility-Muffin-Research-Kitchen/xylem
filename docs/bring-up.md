# Bring-up

The order to a booting card, riskiest unknowns first. Reference: plastron's
Pixel 2 route (kernel.org + ROCKNIX patches, bootloader from source, genimage
card). plastron is read-only.

## What the unit told us (2026-11-14)

Probed over SSH on stock; full notes in `local/stock/probe/FINDINGS.md`.

- Boots straight from the card. No eMMC, no SPI flash. The card carries the
  whole chain: Rockchip DDR init (v1.25), SPL (v1.14), U-Boot (from the
  `evb_rk3568` config), BL31 (v1.46) and OP-TEE (v2.16).
- `storagemedia=sd`, root is `mmcblk1`; the boot slot is `sdmmc0`
  (`fe2b0000.mmc`), the second slot is `sdmmc1` (`fe2c0000`).
- RK3568, 4x Cortex-A55 to 1992 MHz, 1 GB RAM.
- Two DSI panels, 1024x768@60, one per VOP2 port (vp0/vp1); two backlights.
- ROCKNIX supports the board as `rk3568-anbernic-rg-ds-plus.dts`. Stock's own
  board is `rockchip,rk3568-deep-lp3-v10` (a Deeplay ODM tree) on
  `panel-simple-dsi`; the stock DTB is saved for comparison.

## Night one: boot our kernel to a shell

Target: a card that boots a mainline kernel and a minimal Buildroot rootfs, and
gives a shell over the USB cable (NCM gadget, like plastron), so no UART or
working panel is needed to prove it's alive. The display comes next.

1. **Bootloader.** Fastest, lowest-risk first: reuse Rockchip's prebuilt loader
   from rkbin (the same DDR init + miniloader the stock card uses), plus U-Boot
   built for `evb_rk3568` (mainline RK3568 support is solid). Swap to the
   plastron-style from-source U-Boot + TF-A later. idbloader at sector 64,
   `u-boot.itb` at 8 MiB.
2. **Kernel.** kernel.org 7.1.2 with ROCKNIX's RK3566-family patches, cut to
   what the RG DS Plus needs, and the `rk3568-anbernic-rg-ds-plus` DTB. Config
   from ROCKNIX's RK3566 one. First boot only needs: the SoC, MMC/SD, USB
   gadget, and a console; the panels can wait.
3. **Rootfs.** A minimal Buildroot (busybox init, dropbear, the NCM gadget
   script and dev key from `local/authorized_keys`), ext4 or squashfs.
4. **Card.** genimage: loader, a FAT boot partition (Image, DTB, boot.scr),
   the rootfs, then exFAT games later. Write from sector 0 to a card in
   `sdmmc0`.
5. **Boot it.** Card in, reset. Reach it over the cable; capture `dmesg`.

The first Buildroot build is long (it builds the toolchain). After that it only
rebuilds what changed.

## First boot (2026-11-15)

It boots to a shell over the cable: `ssh root@10.60.0.1`, with the Mac's cable
in the **DC/USB** port. That's the device-side port (`usb2phy0`, the `fcc00000`
DWC3); the port marked OTG is host-only (`usb2phy1`, the unit supplies VBUS).
Found blind, with no UART: the LEDs as boot-stage markers (top: green
GPIO0_C4, red GPIO3_B6; bottom: amber GPIO0_C5) and the boot ROM's maskrom
mode over USB (`2207:350a` on DC/USB with no card in), which can run a DDR
init and an SPL sent from the Mac.

- **SPL is Rockchip's** `rk356x_spl_v1.14` (the same bytes stock ships), after
  rkbin's DDR init v1.26 (mainline's since 2026-11-17, "Before U-Boot: mainline
  SPL" below). Mainline SPL hangs on this board before it loads
  `u-boot.itb`. U-Boot proper (mainline, `evb-rk3568`) and BL31 v1.46 follow.
- **U-Boot power-cycles the card** in its preboot, through GPIO0_A5 (the
  active-low SD power switch, unknown to the EVB device tree). Without it,
  U-Boot couldn't read the card it had booted from.
- **U-Boot loads `boot.scr` directly** (mmc1, then mmc0) instead of
  `bootflow scan`, with `BOOTDELAY=-2`.
- **No firmware user-helper fallback** in the kernel. The built-in aw88166 amp
  asked for its firmware before root was mounted, and the kernel waited 60 s
  for a udev that isn't there.

## Boot time, first baseline (2026-11-15)

Measured on the unit: U-Boot's bootstage stamps (passed to Linux in the device
tree, `/proc/device-tree/bootstage/`) and the generic counter against
`/proc/uptime`. Warm reboot and reset agree. The boot ROM, DDR init and SPL
run before the counter starts and aren't in these numbers yet.

| stage | time |
|---|---|
| U-Boot to relocation (`board_init_f`; 0.41 s of it driver model) | 0.81 s |
| U-Boot `board_init_r` to `main_loop` (0.24 s of it Ethernet probing) | 0.29 s |
| preboot (0.25 s card power cycle), `boot.scr`, load the 26.9 MB Image and DTB | 2.91 s |
| kernel start to init (root mounted at 1.12 s) | 1.12 s |
| rcS, NCM gadget included | 0.33 s |
| **U-Boot start to SSH-able** | **about 5.5 s** |

Where the time goes first: the kernel load (2.6 s; a much smaller kernel, and
U-Boot's SD speed), then U-Boot's own init (no networking, a trimmed device
tree) and a shorter card power cycle.

## Panels (2026-11-15)

Both DSI panels light with ROCKNIX's `rocknix,generic-dsi` driver
(`patches/linux/0001`, plastron's copy), 1024x768 each on VOP2 vp0/vp1; fbcon
mirrors the console onto both. Two fixes for boot time:

- **Panel waits:** the driver reads `wait=` as hex, so ROCKNIX's `wait=255`
  after sleep-out and display-on waited 597 ms. Stock waits 255 ms (0xff), so
  the DTS now says `wait=ff`.
- **First mode-set off the bind path** (`patches/linux/0002`, plastron's):
  before it, the panels' power-up held every later probe, the SD card included.

- **No fbcon.** Its console takeover powered both panels up under the console
  lock, and init waited for that lock when it opened `/dev/console`. Without
  it, the work item sets the mode and the panels come up beside the boot,
  black until something draws. The VT layer stays: PortMaster's CFW guide
  wants `/dev/tty0` and `/dev/tty1` writable, not a console on screen.

| | ROCKNIX as is | waits fixed, async mode-set | and no fbcon | no panels |
|---|---|---|---|---|
| SD card detected | 4.07 s | 1.05 s | 1.14 s | 1.09 s |
| init | 4.12 s | 2.15 s | 1.18 s | 1.12 s |
| rcS done, gadget up | 4.43 s | 2.46 s | 1.47 s | 1.45 s |

Boot to boot, these move by about 0.1 s.

## rcS (2026-11-15)

rcS runs two scripts: `S10usbgadget` (the NCM gadget and loopback) and
`S50dropbear`. `post-build.sh` removes the rest that packages install, each
10-30 ms (seedrng, syslogd, klogd, sysctl, modules, ifupdown's network,
crond), and the bring-up boot-log scripts are gone (pstore and SSH replace
them). The gadget goes first so the computer's enumeration, about half a
second the device can't shorten, overlaps the rest of the boot.

| | before | slim |
|---|---|---|
| rcS (init's mounts done at 1.34 s) | 0.41 s | 0.10 s |
| gadget bound | 1.60 s | 1.40 s |
| the Mac has configured it | 2.15 s | 1.96 s |

## Crash logs without a screen or UART (2026-11-15)

pstore/ramoops keeps the console log in 1 MiB of RAM at 0x30000000 (reserved
in the board DTS, ECC on), and inittab mounts it at `/sys/fs/pstore`. After a
reset, `console-ramoops-0` is the previous boot's console, a panic included:
tested with `echo c > /proc/sysrq-trigger` and the reset button, and the whole
panic and call trace came back with no ECC errors. ramoops' separate crash
record (`dmesg-ramoops-*`) didn't survive that reset ("uncorrectable error in
header"); the console record covers it.

## Trimming U-Boot and the kernel (2026-11-15)

Following plastron's boot-time log (`docs/boot-time.md` there), most of whose
tricks carry over.

**U-Boot** (`common/u-boot/`, since the common layer; then
`board/rgdsplus/u-boot/`): plastron's patches for the caches on
from the start of `board_init_f` (gated on the RK3568 here) and for bootstage
marks through U-Boot's init, and `rgdsplus.config`, the board's changes to the
EVB defconfig with a reason each: no networking, USB, display, SPI flash or
OP-TEE. U-Boot start to `main_loop` went from 1.107 s to 0.101 s (driver model
before relocation 0.41 s to 12.5 ms; no 0.24 s of Ethernet probing).

**Kernel**: `linux.config` is now made by `scripts/kernel-config.sh` from
ROCKNIX's config and `common/linux/linux-xylem.config` (then
`board/rgdsplus/linux-rgdsplus.config`), plastron's
method: every ROCKNIX module off, then our changes, each with a reason. What
stays was found by listing every driver with a device bound on the running
unit; PortMaster's CFW compatibility guide sets the rest of the floor
(squashfs with all its compressors, loop, uinput, tmpfs, swap and zram, ALSA,
exFAT, `/dev/tty0` and `tty1`). First trim: 1,673 options built in to 1,265,
and the Image from 26.9 MB to 16.4 MB. No serial console any more.

| From U-Boot's start | first baseline | now |
|---|---|---|
| U-Boot's own init, to `main_loop` | 1.107 s | 0.101 s |
| preboot, `boot.scr`, loading the kernel and DTB | 2.91 s | 2.08 s |
| kernel to init | 1.12 s | 0.94 s |
| rcS, gadget up | 0.33 s | about 0.1 s |
| **U-Boot start to SSH-able** | **about 5.5 s** | **about 3.2 s** |

**U-Boot's SD clock was half what it asked for.** The controller halves its
input clock before its own divider; Linux's dw_mmc-rockchip asks the clock
for double (`RK3288_CLKGEN_DIV`), U-Boot's driver didn't, so the card ran SD
high speed at 25 MHz. Found with two development patches that put the card's
mode and the kernel's load time on the kernel command line
(`xylem.mmc=2,50000000,4`, `xylem.kload=`); fixed in
`u-boot/0006-rockchip-dw-mmc-double-clock.patch`. The kernel load went from
1,362 ms to 685 ms (24 MB/s).

**The card power cycle** in U-Boot's preboot went from 200 ms off and 50 ms
to settle to 100 and 20: 20 warm reboots in a row, all fine (50 and 10 failed
one in five). Linux leaves the card in 1.8 V UHS mode with its supply always
on, which is why it's needed at all.

| From U-Boot's start | before the SD fix | now |
|---|---|---|
| kernel load | 1,362 ms | 685 ms |
| U-Boot start to kernel | 2.19 s | about 1.27 s |

Still to look at: a compressed kernel, now that reading is the cost; the next
kernel trim; whether Linux powering the card off at shutdown (the supply is
marked always-on in ROCKNIX's DTS) would let U-Boot skip the power cycle on
clean reboots; UHS in U-Boot, for several times the read speed; and about
0.43 s between U-Boot handing over and the kernel's clock starting (by the
generic counter), either the kernel's earliest setup or a different time base.

## Boot screen, and two more big wins (2026-11-15)

`package/xylem-splash` draws the boot screen: the name on both panels (fbdev
mirrors fb0 onto both) and how long the boot took, from U-Boot's start on the
ARM generic counter: picture, SSH up, and the U-Boot, kernel and init split.
inittab starts it right after /proc and /sys are mounted, and it forks, so
nothing waits for it. Patch 0002 logs "xylem: panels on" when the panels are
lit, which the splash reads for the picture time. The numbers also go to the
kernel log as "xylem-splash: ...".

Its first readout showed two things, both fixed:

- **The kernel zeroed all 1 GB of RAM at boot** (ROCKNIX's
  `INIT_ON_FREE_DEFAULT_ON`, logged as "mem auto-init ... heap free:on"),
  before its clock even started: the 0.47 s gap. `INIT_ON_ALLOC_DEFAULT_ON`
  went too: it zeroed every page handed out, all the time.
- **The panels were the slowest part of the boot.** Stock's 255 ms waits after
  sleep-out and display-on are now 120 ms and 20 ms (`wait=78`, `wait=14`),
  what MIPI panels typically need; both screens checked by eye. The panels
  are lit 0.89 s into the kernel instead of 1.72 s, before init starts.

| From U-Boot's start | first splash | now |
|---|---|---|
| kernel starts | 1.28 s | 1.29 s |
| init | 2.68 s | 2.37 s |
| **picture on both panels** | **3.42 s** | **2.37 s** |
| **SSH up** | **2.78 s** | **2.46 s** |

**The boot card, earlier.** The SD controller couldn't probe until 0.67 s
into the kernel: its supply, `vcc3v3_sd`, named the PMIC's `vccio_sd` as
`vin-supply`, so its probe had to wait, and Linux only retries waiting probes
at late_initcall, after every built-in driver. Without that `vin-supply` (it
can't be the card's real supply: `vccio_sd` drops to 1.8 V for UHS), with I2C0
at 400 kHz (the PMIC's regulators registered in 0.06 s instead of 0.14), and a
second kernel trim (Btrfs, XFS, the X.509 keyring, IPsec, tunnels, VLANs,
traffic classifiers; 14.2 MB, read in 591 ms), the controller probes at
0.47 s and init starts at 0.71 s instead of 0.93. Fewer SDR104 tuning phases
(`rockchip,desired-num-phases`) changed nothing: tuning still takes about
128 ms.

| From U-Boot's start | before | after |
|---|---|---|
| init | 2.37 s | 2.08 s |
| picture | 2.37 s | 2.20 s |
| SSH up | 2.46 s | 2.17 s |

**The panels are the picture's limit again**, about 0.3 s each, strictly one
after the other inside one mode-set (measured with log lines in the panel
driver's prepare, 2026-11-15): about 50 ms of DSI and display setup before
each, 50 ms of supplies, reset and fixed delays, 156 ms for the init sequence
(its 120 ms and 20 ms waits, and 16 ms of commands), and about 50 ms more per
panel in the commit. In parallel they would be lit before init starts.

The CPU runs at 1.99 GHz from the moment Linux's cpufreq driver takes over
(performance governor). Before that, it ran at 408 MHz: U-Boot sets the CPU
PLL to 816 MHz but leaves the core divider at 2 (read back by boot.cmd with
setexpr, passed on the command line as `xylem.apll=`). 816 MHz needs 850 mV
by the RK3568's operating points, the same as 408 and what vdd_cpu is at, so
boot.cmd sets the divider to 1. Init came about 0.05 s sooner.

**An LZ4-compressed kernel** (`post-image.sh` makes it; it goes on the card
as `/Image`, and booti recognizes LZ4 itself) reads in 301 ms instead of
590 ms, but U-Boot unpacks it at only about 60 MB/s, at 408 MHz and at
816 MHz alike, even built with `-O2 -fbuiltin` (`u-boot/0008`; it was 37 MB/s
before that). The copy right after it runs at 1.5 GB/s, so caches and memory
are fine; the cause is still open. As it stands it's within the boot-to-boot
spread of the plain kernel (`u-boot/0007` has bootstage marks around it).

| From U-Boot's start, plain kernel, CPU at 816 MHz | |
|---|---|
| kernel starts | about 1.19 s |
| init | about 2.01 s |
| SSH up | about 2.10 s |
| picture | about 2.11 s |

## SDR104 in U-Boot (2026-11-16)

U-Boot read the kernel at SD high speed, 50 MHz at 3.3 V; Linux runs the same
card at SDR104, 150 MHz at 1.8 V. U-Boot's dw_mmc driver had no UHS at all,
so `u-boot/0009-rockchip-dw-mmc-uhs-sdr104.patch` adds it after Linux's
dw_mmc and dw_mmc-rockchip:

- **The switch to 1.8 V.** CMD11 goes out with the controller's VOLT_SWITCH
  bit and the low-power clock stop off, the clock really stops while the
  supply changes (the driver ignored that request), and UHS_REG gets its
  1.8 V bit. The supply is the PMIC's LDO5 (`vccio_sd`), which the EVB
  device tree U-Boot runs on already names, and the pins' IO domain (vccio3,
  in the PMU GRF) follows it. The supply used to be switched off and on at
  every bus change; now it's set only when the voltage changes.
- **Tuning.** The sampling phase is the CRU's `SDMMC0_CON1`, the register
  Linux's clock driver writes. 36 phases, skipping past bad ones, the middle
  of the longest good run, with the data timeout cut to about 1 ms while
  tuning. A failed DMA read used to wait a second for the DMA and then
  report success; it now stops at once and reports the error.
- The drive phase is 180 degrees in SDR104, as in Linux.

Linux finds the card already at 1.8 V (no power cycle between U-Boot and the
kernel) and takes it as it is (`mmc_sd_card_using_v18`): SDR104 again,
tuned to 204 degrees where U-Boot picked 210. The tuning window and time go on
the command line as `xylem.tune=` (development): `5-0/36@210,3992` is phases
5 round to 0 good out of 36, 210 degrees, in 4 ms.

| From U-Boot's start | before | SDR104 |
|---|---|---|
| kernel load | 589 ms | 201 ms |
| kernel starts | 1.16 s | 0.76 s |
| init | 2.01 s | 1.57 s |
| SSH up | 2.10 s | 1.67 s |
| picture | 2.11 s | 1.70 s |

20 warm reboots in a row, all back (`local/xsoak 20`): SDR104 every time,
kernel load 201 to 202 ms, the kernel starting at 0.71 to 0.75 s. And the USB
link came up by itself on all 20, where the day before about one warm reboot
in five lost it (by chance that's about one run in a hundred). Not proven
related; a guess is the card's IO supply, which U-Boot had switched off and
on at every bus change and no longer does.

With reads this fast the LZ4 kernel loses (about 0.1 s to read, but about
0.24 s to unpack at U-Boot's 60 MB/s), so fresh cards carry the plain kernel
again; post-image.sh still makes `Image.lz4` for when U-Boot's LZ4 is fixed.

## Root mounted 0.12 s sooner (2026-11-16)

Linux's own tuning of the card took 129 ms where U-Boot's takes 4 ms. Timed
phase by phase (a development log in the build tree): 82 phases tried, one
of them 126 ms, the other 81 in 3 ms between them. That phase got a CRC
error on the command's response, after which dw_mmc lets the data phase
finish rather than send a stop mid-tuning (that confuses the controller,
says its comment), and with no data coming it waits out the data timeout:
150 ms asked, about 112 ms after TMOUT's 24-bit cap at 150 MHz. Hence fewer
phases changing nothing. `patches/linux/0003` caps the data timeout at 1 ms
while tuning, as U-Boot does, through dw_mmc-rockchip's `set_data_timeout`
hook: tuning takes 16 ms.

That alone didn't move the root mount: the card's partitions were there at
0.53 s and root still mounted at 0.66. Linux mounts root only when every
probe is done, and the Wi-Fi's SDIO controller powers its card up inside its
probe, with the power sequence's `post-power-on-delay-ms = <200>`.
`patches/linux/0004` gives dw_mmc hosts with a power sequence
`MMC_CAP2_NO_PRESCAN_POWERUP`, so the rescan work powers the card up, same
sequence and delay, while the boot goes on. The Wi-Fi chip (RTL8821CS,
SDIO 024c:c821) still enumerates, at 0.70 s.

| From U-Boot's start | before | after |
|---|---|---|
| root mounted (kernel time) | 0.663 s | 0.543 s |
| init | 1.57 s | 1.42 s |
| SSH up | 1.67 s | 1.52 s |
| picture | 1.70 s | 1.67 s |

20 warm reboots in a row, all back: init 0.54 to 0.56 s after the kernel
starts, and the USB link up by itself every time.

The picture is the panels' again: about 0.3 s each, one after the other.

## Both panels at once (2026-11-16)

The first mode-set took 0.6 s, fb0 at 0.24 s to "panels on" at 0.84 s,
because DRM's commit tail pre-enables one encoder's bridge chain after the
other, and the panel's prepare is in that chain (supplies, reset, the init
sequence with its 120 ms sleep-out wait). `patches/linux/0005` gives
Rockchip's DRM its own commit tail: the stock `commit_tail_rpm` with each
chain's pre-enable run at the same time and waited for together. The chains
share nothing unlocked (each its own DSI host, PHY, reset line and panel).
The work runs in an exclusive async domain: the root mount waits on
`async_synchronize_full()`, which leaves exclusive domains out, so it never
waits for the panels.

| From U-Boot's start | panels in turn | together |
|---|---|---|
| panels on (kernel time) | 0.84 s | 0.56 to 0.57 s |
| picture | 1.67 s | 1.43 to 1.47 s |

Both screens checked by eye on two boots. The panels are now on a few ms
after init starts, so the picture follows init by about 10 ms: what limits
it now is the kernel's way to init, and U-Boot before it.

## U-Boot: 0.71 s to 0.37 s (2026-11-16)

`u-boot/0010` adds `xmark <name>`, a bootstage mark from a script, and
`u-boot/0011` marks the steps of the card's init (both development); the
boot command and boot.cmd call xmark between their steps. From U-Boot's
main loop (0.10 s) to the kernel, 0.60 s went on:

| step | time |
|---|---|
| card power cycle (preboot) | 120 ms |
| `mmc dev`: the card's init, ACMD41 polled 59 to 76 times | 117 to 160 ms |
| `mmc dev`: after the card was ready | 125 ms |
| boot.scr, PMIC write, try checks | 20 ms |
| kernel | 204 ms |
| device tree, booti | 16 ms |

**Partition devices, 117 ms.** After the card is up, U-Boot's block layer
binds a device per partition, asking `part_get_info()` for each of 128
partition numbers, and for GPT each call reads and checks the header and the
whole entry table again. Only the EFI loader uses them: `u-boot/0012` makes
them only with the EFI loader, which is off now, with bootstd (the boot
command boots with booti). u-boot.itb went from 957 to 799 KB.

**The card's power pin, 240 ms or more.** U-Boot couldn't bring up a card
that was already running, from the ROM on a cold boot or from Linux on a
reboot: ACMD41 answered busy for 1,000 polls (1.8 s). That's why the power
cycle was in preboot, since the first boot. The pin that switches the card's
power, GPIO0_A5, was still the SD controller's power-enable function in
U-Boot; Linux drives it as a GPIO. Taken as a GPIO and held on in preboot
(output low first, then the pin to GPIO, so the power never blinks), the card
is ready at the first ACMD41, cold or warm: most likely its power had been
glitching as U-Boot set up the controller. A card Linux left at 1.8 V is
taken as it is: `u-boot/0013` does what Linux's `mmc_sd_card_using_v18()`
does, since a card at 3.3 V reports no SDR50, SDR104 or DDR50. No power
cycle and no slow wake from power-on: the card's init is 15 to 25 ms. The
power cycle stays as a fallback: if nothing boots from the card as found,
the boot command cycles the card and tries again (`xylem.cycled=1`).

Two things tried on the way that didn't help: the 80 initialization clocks
with CMD0 that Linux's dw_mmc sends (still 76 polls after a power cycle), and
leaving out the power cycle without holding the pin (the 1.8 s busy, then
the fallback, cold boot and warm).

| From U-Boot's start | before | after |
|---|---|---|
| kernel starts | 0.71 to 0.75 s | 0.36 to 0.37 s |
| init | 1.40 to 1.45 s | 1.03 to 1.09 s |
| picture | 1.41 to 1.47 s | 1.04 to 1.10 s |
| SSH up | 1.51 to 1.55 s | 1.15 to 1.20 s |

Measured on a warm reboot and a cold power-on, then 20 warm reboots in a
row: all back, none needing the fallback (the kernel starting at 0.363 to
0.374 s), the USB link up by itself every time.

## Under a second (2026-11-16)

Where the time went from U-Boot's jump to the picture, measured with the
generic counter at points in `start_kernel()` and `initcall_debug` (both
development, in the build tree only):

| stretch | time |
|---|---|
| U-Boot's jump to `start_kernel()` (head.S, early page tables) | 66 ms |
| `start_kernel()` to the kernel's clock (setup_arch 21 ms, mm_core_init 13 ms) | 53 ms |
| kernel's clock to `Run /sbin/init` | 551 ms |
| `Run /sbin/init` to the splash running | 54 ms |

Before the root mount, `initcall_debug` showed:

- **ramoops, 63 ms.** With 1 MiB and ecc-size 16, checking the ECC over the
  last boot's log. Now 256 KiB (a 64 KiB console record, as big as the
  kernel's log buffer, and three 64 KiB panic records), no ECC: nothing
  measurable. A warm reset leaves RAM as it was.
- **The Goodix touch controller, about 90 ms.** Its probe sleeps through a
  reset sequence, and the I2C drivers probe one after the other ahead of the
  root mount. `driver_async_probe=Goodix-TS` on the command line probes it in
  the background; it's done at 0.34 s, before the root mount anyway. The I2C
  drivers' init went from 147 ms to 54.
- **debugfs, 31 ms** in `clk_debug_init` alone, an entry per clock. Off; the
  kernel is 0.2 MB smaller too.
- **Deferred probes, 21 to 24 ms**: the IO domains, keys, cpufreq and the
  sound card. Left for the audio work.

**The splash first.** It ran after the /proc and /sys mounts, each an exec of
busybox: 54 ms from `Run /sbin/init` to the splash. It now runs first and
reads U-Boot's stamp from /proc in its background half: about 34 ms.

**The panels again**, now the limit, timed step by step (both in parallel):

| step | time |
|---|---|
| DSI host setup (`dw_mipi_dsi_mode_set`, 34 ms of it waiting two frames) | 55 ms |
| panel supplies, enable, reset and their delays | 47 ms |
| init sequence (the 120 ms sleep-out wait, 20 ms display-on wait) | 156 ms |
| display-on and sleep-out again, then the enable delay | 16 ms |
| enable, planes, first vblank | 28 ms |
| a second commit and vblank before "panels on" | 16 ms |

The power-up doesn't need the DSI host: `patches/linux/0006` starts it at
probe, on a work item, and prepare waits for it. It's done at 0.19 to 0.20 s,
while the DSI hosts are still setting up, and the init sequences start at
0.204 s instead of 0.260. Both screens checked by eye.

| From U-Boot's start | before | after |
|---|---|---|
| init | 1.03 to 1.09 s | about 0.92 s |
| picture | 1.04 to 1.10 s | about 0.95 s |
| SSH up | 1.15 to 1.20 s | about 1.04 s |

**The sleep-out wait.** The init sequence waited 120 ms after sleep-out
before display-on. 5 ms is the MIPI minimum before the next command, and
both panels come up clean with it (checked by eye): "panels on" at 0.30 s
into the kernel instead of 0.44, before init starts. The picture now waits on
init, not on the panels: it comes about 10 ms after the splash starts. 20
warm reboots in a row, all back: picture 0.898 to 0.928 s, SSH up 1.005 to
1.041 s.

| From U-Boot's start | before | panels at probe | and 5 ms sleep-out |
|---|---|---|---|
| init | 1.03 to 1.09 s | about 0.89 to 0.93 s | about 0.89 to 0.93 s |
| picture | 1.04 to 1.10 s | about 0.92 to 0.95 s | about 0.90 to 0.94 s |
| SSH up | 1.15 to 1.20 s | about 1.01 to 1.04 s | about 1.01 to 1.04 s |

**The LZ4 kernel, after all.** U-Boot unpacked LZ4 at about 60 MB/s because
arm64 U-Boot builds with `-mstrict-align` (for code that runs before the
MMU), which turns LZ4's unaligned 8-byte copies into byte loops. Built
without it (`u-boot/0008`; by booti the MMU and caches are on): 14 MB in
about 60 ms, about 234 MB/s. booti then copied the unpacked kernel back over
the compressed one (7.6 ms); `u-boot/0014` runs it where it was unpacked, at
kernel_comp_addr_r, which is 2 MB-aligned. Fresh cards carry the LZ4 kernel
as /Image again.

| From U-Boot's start | plain kernel | LZ4 |
|---|---|---|
| kernel read | 204 ms | 104 ms (7.1 MB) |
| unpack and move | 0 | 61 ms |
| kernel starts | 0.36 to 0.37 s | 0.325 s |
| picture | 0.90 to 0.93 s | 0.872 s |
| SSH up | 1.01 to 1.04 s | 0.986 s |

20 warm reboots in a row on it, all back: the kernel starting at 0.325 to
0.337 s, the picture at 0.861 to 0.893 s, SSH up at 0.965 to 0.998 s.

**U-Boot before the kernel, 0.33 s to 0.28 s.** More bootstage marks
(`u-boot/0010`, through board_init_r) showed where U-Boot's 80 to 100 ms
before its main loop went, and the rest came from what's left in the boot
script:

| what | cost | now |
|---|---|---|
| zeroing the 32 MB malloc area (`SYS_MALLOC_CLEAR_ON_INIT`) | 21 ms | off |
| always-on and boot-on regulators probed at bind, setting the EVB's values on this board's PMIC over I2C (`u-boot/0015`) | 28 ms | probed when used |
| the IO-domain driver, reading all nine supplies | 3 ms | off |
| the EVB's "download key", read on SARADC channel 1 | 7 ms | ADC off |
| the PMIC write for the power button (boot.cmd) | 12 ms | Linux does it |

Turning off the live device tree (`OF_LIVE`) made things worse: driver model
searched the flat tree, and the kernel started 77 ms later. It stays.

U-Boot's main loop now starts at 49.5 ms. 20 warm reboots in a row, all
back, none needing the fallback: the kernel starting at 0.267 to 0.281 s,
the picture at 0.814 to 0.846 s, SSH up at 0.923 to 0.957 s.

**The kernel's "66 ms before start_kernel()" was U-Boot.** With the counter
written to the PMU GRF's spare OS registers 4 to 7 at the last steps before
the jump (`u-boot/0016`, development) and read back with devmem, the kernel
reached `start_kernel()` 3 ms after U-Boot's jump. Before the jump, after
its start_kernel stamp, U-Boot spent 72 ms in `bootstage_fdt_add_report()`,
adding its timing records to the kernel's device tree: 58 records at about
1.2 ms each. libfdt puts `/bootstage` near the start of the tree, so every
node and property shifts the rest of the tree along, and U-Boot's memmove
copied overlapping data to a higher address byte by byte. `u-boot/0017`
copies it backwards by words where the ends line up (bytes first until the
source end is aligned): 22 ms, and it's safe before the MMU too. `nokaslr`
changed nothing, so KASLR stays. The splash's KERNEL figure is U-Boot's
stamp, which comes before this step: the win shows from init on.

| From U-Boot's start | before | after |
|---|---|---|
| init | 0.82 to 0.86 s | 0.756 to 0.783 s |
| picture | 0.81 to 0.85 s | 0.765 to 0.792 s |
| SSH up | 0.92 to 0.96 s | 0.874 to 0.900 s |

(20 warm reboots in a row, all back, none needing the fallback.)

**The splash as init.** From init to the splash running took 34 ms: busybox
init starting (dynamically linked, from a cold page cache), then forking and
execing the splash. The kernel now starts the splash itself
(`init=/usr/bin/xylem-splash` in boot.cmd); it draws, forks its background
half, and becomes busybox's init in the same process (PID 1), so inittab
runs as before, minus the splash. The splash started 25 ms sooner. Linking
it statically was slower (12 ms over 10 boots): the static binary reads more
of itself from the card than the dynamic one spends loading glibc.

**The first picture straight into the framebuffer.** The splash drew into a
3 MB image (allocated, so 768 page faults, filled, then copied), 17 ms from
its start to the picture. Now the first picture is one row of background
copied to every framebuffer row, then just the text's pixels, writes only:
11 ms. Updates to the readout still go through the image, so they don't
flicker. Both screens checked by eye.

**Deferred struct pages** (`DEFERRED_STRUCT_PAGE_INIT`): a few ms, U-Boot's
kernel stamp to init 492 ms against 496 over 10 and 20 boots.

| From U-Boot's start | before | after |
|---|---|---|
| picture | 0.765 to 0.792 s | 0.739 to 0.767 s |
| SSH up | 0.874 to 0.900 s | 0.858 to 0.895 s |

(20 warm reboots in a row, all back, none needing the fallback.)

Still on the table: the 22 ms that's left of U-Boot's timing records (fewer
once the development marks go); the 11 ms of the splash's first picture,
most of it filling 3 MB of background; the kernel's 53 ms in
`start_kernel()` before its clock starts; U-Boot's 49.5 ms before its main
loop (pre-relocation driver model 14 ms, the console 7 ms, the live tree
8 ms); and the repeated display-on and the DSI host's two-frame wait, which
no longer hold the picture back.

## From the button, not from U-Boot (2026-11-16)

Videos of cold power-ons, with the button's clicks in the audio, put U-Boot's
start about 0.60 s after the press, with the boot screen reading 0.73 to
0.77 s: the picture about 1.31 to 1.36 s after the press. That's the PMIC's
100 ms of button hold, then its power-up, the boot ROM, DDR training, the
SPL reading u-boot.itb off the card, and BL31, none of which the counter
sees (it restarts before U-Boot). The press is the first, quieter click;
the louder second one is the release. (The first reading here took the
release for the press and said 0.35 s and 1.11 to 1.14 s; that was wrong.)

Measured with `local/xbench` (10 or 20 warm reboots, the boot screen's
readout):

- **The boot screen showed late.** Rockchip's DRM framebuffer has a
  `dirty` callback, so fbdev hands userspace a shadow buffer with deferred
  I/O: each page's first write trapped, and the drawing reached the real
  framebuffer only after `fbdefio.delay` (50 ms), then a commit and a
  vblank. The readout's PICTURE was when the splash finished drawing, not
  when the screens showed it. `patches/linux/0009` drops `dirty` (it's for
  self-refreshing panels; these are DSI panels in video mode), so fbdev maps
  the framebuffer and what's drawn shows at the next scan. This doesn't move
  the readout; it moves the real picture, by 50 ms or more.
- **U-Boot's timing records**, 22 ms: `u-boot/0018` writes them as one
  property, `/bootstage/records` ("name=us;" each), instead of a node and two
  properties per record: 1.45 ms. The splash and `local/xtime` read it.
- **A smaller U-Boot for the SPL to read**: unused commands, their help,
  the other decompressors, SPI, ext4 and the eMMC driver out
  (`rgdsplus.config`). U-Boot 506 to 366 KB, u-boot.itb 790 to 650 KB. Before
  U-Boot, so not on the readout either. `fatwrite` (test kernels) checked.
- **A black boot screen background** (it was 0x0f1512, very nearly black):
  the framebuffer starts zeroed, so the first picture only draws the text.
  About 2 ms. Drawing straight into the uncached framebuffer, pixel by
  pixel, took 5.5 ms; now the text is drawn into ordinary memory and only
  its rows and columns are copied. The time from the splash starting to the
  picture stayed about 10 ms, though, so the rest is probably the splash and
  libc being paged in from the card.
- Tried and left: `loglevel=4` (4 ms, but it would cut the crash log that
  reaches pstore through the console), turning off the speaker card (no
  measurable change, kept off since it only failed; see the board DTS).

U-Boot's last 10 ms before the jump, marked step by step (`u-boot/0019`,
development): 2.5 ms in `fdt_chosen` (the KASLR seed from the hardware RNG
among it), 2.5 ms in `arch_fixup_fdt`, 4 ms in the steps before.

| From U-Boot's start | before | after |
|---|---|---|
| picture (readout) | 752.9 ms | 727.1 ms (707 to 741) |
| SSH up | 873.2 ms | 845.6 ms (825 to 859) |

(20 warm reboots in a row, all back, none needing the fallback.) The real
picture, click to screen, wants another video.

## The LEDs (2026-11-16)

The bring-up markers are gone (U-Boot's preboot and boot command, boot.cmd,
S10usbgadget, and the SPL patch that was never on the card). The top LED is
green (GPIO0_C4) and red (GPIO3_B6), amber together; the bottom one is amber
only (GPIO0_C5), the charging LED, and the boot leaves it alone.

- **Amber: starting.** U-Boot's preboot lights the top LED amber about 50 ms
  after power-on (each pin's level, then its direction, then the pin to GPIO,
  so it doesn't flicker): the press registered. Since 2026-11-17 the SPL
  does it first, about 0.4 s after a cold press (see the next section);
  preboot sets it again.
- **Green: running.** The kernel keeps it amber: green's default-state is on,
  red's is now keep in the board DTS. The boot screen turns red off once it
  has drawn, as soon as /sys is mounted.
- An LED that stays amber means the boot never got to the picture.

Checked by eye: amber at once, no blink at the kernel's handover, green with
the picture. Plans for later (green when Leaf is ready, red for trouble) are
in umrk-workspace's plans/xylem/leds.md.

A kernel panic reboots after a second now (`panic=1`; it hung with
`panic=0`, which kept the markers at the stage it died in). ramoops keeps its
log for the next boot.

**The charging LED.** The bottom LED now follows the charger: lit while the
battery charges, off when it's full or unplugged (`linux,default-trigger =
"rk817-battery-charging"`). It only works while the unit runs, since the LED
hangs off the SoC. At first it ran backwards, on when unplugged and off when
plugged in: the RK817 charger driver announced a plug or unplug
(`power_supply_changed`) before its status had moved, and re-read the status
every 8 s without announcing anything, so the trigger always saw the
previous state. `patches/linux/0008` reads the charger before announcing a
plug-in, looks every 500 ms for 5 s after a plug or unplug, and announces
whenever the reported status changes: the LED follows within about a second.
Checked by eye, unplugging and plugging several times.

## Before U-Boot: mainline SPL (2026-11-17)

U-Boot started about 0.60 s after the press, 0.1 s of it the PMIC's button
hold. U-Boot's counter can't see any of it: BL31 restarts the counter just
before U-Boot. So, three ways in:

- **The Mac's USB log** (`local/xpre`): after a warm reset (`sysrq b`), the
  time from the link dropping to the gadget coming back, less the unit's own
  time from the counter's start to its gadget. What's left is the time before
  U-Boot's counter, plus however long the Mac takes to notice the gadget
  (a constant, not known). Six resets give the same number within about a
  millisecond. It sees a known change: the old 790 KB u-boot.itb read 13 ms
  slower than the 650 KB one.
- **Marks from the SPL**, once it was ours (development patches
  `u-boot/0022`, `0023`, read with `local/xspl`): the counter in the PMU
  GRF's spare OS registers 4 to 7 and in RAM at the end of the ramoops area,
  which a warm reset leaves alone. The counter is running when the SPL starts,
  started by the DDR init or the boot ROM.
- **Timer5**, which the SPL starts and BL31 leaves alone, read by the boot
  script (`xylem.t5=`): BL31 restarts the counter 9 ms after the SPL jumps to
  it.

With Rockchip's SPL the time before the counter was 465 ms. Its hash check of
u-boot.itb's images was 10 ms (the image without hashes: 455 ms). Mainline SPL
had hung here on night one; the cause was the card's power pin again.
GPIO0_A5 switches the card's power, active low, and the SD controller's init
drives it high when it's left as the controller's power-enable function: the
SPL cut its own card's power. `u-boot/0020` makes it a GPIO held low before
the SPL touches the card (U-Boot's preboot has done the same since the
card-reading fix), and lights the top LED amber while it's there. With it,
mainline SPL boots the card: **308 ms**. It's 91 KB against Rockchip's 257,
for a boot ROM that reads the card at about 3.6 MB/s (padding the SPL by
64 KB moved its start by 18.6 ms), it reads u-boot.itb at 50 MHz where
Rockchip's ran 25, and it checks no hashes.

Then, in the SPL:

- **The caches on from its start** (`u-boot/0021`, as `0002` does for U-Boot
  proper): its driver model setup ran uncached, 13 ms. Setup 16.0 to 3.4 ms.
- **Shorter fixed waits in the card's init** (`u-boot/0024`): 2 ms after a
  power-off that doesn't cut this card's power, 1 ms before CMD0 and 2 ms
  after (now 1 ms after, as Linux does). The card init runs twice per boot,
  in the SPL and in U-Boot: 15.1 to 11.2 ms and 28 to 24 ms.

Now, from the counter's start (a warm reset):

| Step | Time |
|---|---|
| boot ROM reading the SPL, then the DDR init, up to the SPL's start | 88 ms |
| SPL setup | 3.4 ms |
| card init | 11.1 ms |
| reading u-boot.itb (650 KB at 50 MHz, about 17 MB/s) | 37.3 ms |
| to the jump to BL31 | 2 ms |
| BL31, to the counter's restart | 9 ms |

and about 140 ms before the counter starts, Mac's notice included. In all,
about **290 ms** from the reset to U-Boot (`local/xpre`), against 465.

A cold boot on video (60 fps, before the SPL's caches and shorter waits): the
top LED went amber 0.385 s after the click, U-Boot started about **0.47 s**
after it (0.60 before), and the picture was up **1.21 s** after it (1.31 to
1.36 before). The readout after U-Boot didn't move (picture 724 ms, SSH
843 ms; 12 and 8 warm reboots, no fallbacks).

Tried and left:

- **The DDR init's settings** (rkbin's ddrbin format, read by hand: the
  board's LPDDR3 is trained at 324, 528, 780 and then 1056 MHz, for memory
  frequency scaling that xylem's kernel doesn't do). Zeroing the first three
  hung the unit before the SPL (LED dark); maskrom brought it back, with
  rkbin's DDR init and Rockchip's SPL sent over USB, which boot the card as
  it is. Its UART off: no measurable change (307.5 ms against 309). The stock
  DDR init stays.
- **Maskrom without taking the card out**, through the boot ROM's download
  flag (0xef08a53c in PMU GRF OS_REG0, then a reset): the ROM booted the card
  as usual.

**SDR104 in the SPL too.** With I2C, the RK8xx PMIC and regulators in the
SPL (`rgdsplus.config`; `u-boot/0025` puts the I2C bus, the PMIC and the
card's I/O supply, LDO5, in its device tree), the SPL switches a cold card to
1.8 V itself and reads u-boot.itb at 150 MHz. On its own it gained nothing:
the SPL grew 23 KB (6 ms more for the boot ROM), its card init went from 11
to 23 ms, and u-boot.itb read at only 33 MB/s (a few small reads). Marks
through the card init in the SPL (`u-boot/0026`, development) showed the
same costs as in U-Boot proper, so each fix counts twice:

- I2C0 at 400 kHz, as Linux runs it (the EVB tree leaves 100 kHz): the
  PMIC's setup 5.6 to 1.8 ms.
- No 100 us wait after every card command (`u-boot/0027`; Linux's dw_mmc
  has none): the 36 tuning commands 4 ms to 0.4 ms.
- The card's capabilities (the SCR and CMD6's status, 64 bytes on one data
  line) read at 25 MHz once the card is selected, not at 400 kHz
  (`u-boot/0028`): 2.6 ms to 0.07 ms.
- A smaller SPL: no hashing, partitions, eMMC HS200 or banner; 115 to
  112 KB. (The console stays: the drivers need the sprintf only it brings.)

Against the committed mainline SPL, measured the same way (warm resets;
`local/xpre` now times to the Mac's enumeration of the gadget, since macOS
stopped logging the later network-link line, so its numbers sit higher than
above):

| | SPL at 50 MHz | SDR104 SPL |
|---|---|---|
| reset to U-Boot (`local/xpre`) | 345.8 ms | 327.0 ms |
| U-Boot to `start_kernel` | 272 ms | 238 ms |
| picture (readout) | 724 ms | 688 ms |
| SSH up (readout) | 843 ms | 805 ms |

A cold boot works: the SPL's card init is 20 ms there (10 of it the clock
held off for the voltage switch), and U-Boot finds the card at 1.8 V. On
video (30 fps): the LED amber about 0.41 s after the click, U-Boot about
0.46 s, the picture about **1.17 s** after the click (1.21 s before).

Still open before U-Boot: the 88 to 94 ms before the SPL starts (the boot
ROM and the DDR init, not ours), and the ACMD41 retry and 400 kHz
identification commands in each card init (a few ms). Bigger: the SPL
loading the kernel itself, without U-Boot proper (about 0.1 s of U-Boot's
start-up and its second card init), at the cost of boot.scr and its safety
nets. That one is planned for release time, with U-Boot kept as the
fallback path: umrk-workspace's plans/xylem/fast-boot-path.md.

## The kernel: init 0.68 to 0.56 s (2026-11-17)

`initcall_debug`, then development marks through the display's first
mode-set, the root mount's waits and Linux's SD card init
(`local/dev-patches/linux-*-marks.patch`), found the time going to work done
one thing after another, to fixed sleeps, and to waits for things that had
already happened. In order, each measured over 5 to 10 clean warm reboots
(`local/xbench`, from U-Boot's start):

| | init | picture | SSH |
|---|---|---|---|
| before | 678 ms | 688 ms | 805 ms |
| every driver probes in the background | 632 | 642 | 760 |
| SD card's power-up waits and ACMD41 poll; no regulator debug | 624 | 634 | 756 |
| DSI host polls every 10 us | 604 | 614 | 733 |
| no two-frame wait before the panels' init | 601 | 611 | 729 |
| Goodix sets up after its probe returns | 584 | 594 | 713 |
| a 1 ms tick | 581 | 591 | 714 |
| no SDIO/eMMC tries; 1.8 V fixup and tuning timer | 558 | 569 | 688 |

A cold boot after all of it: init 0.557 s, picture 0.567 s, SSH 0.683 s.
With about 0.46 s from the press to U-Boot (the last cold video), that's
about 1.03 s from the press to the picture, to be checked on video.

- **`driver_async_probe=*`** (boot.cmd): every driver that allows it probes
  in the background, on all four cores. The I2C buses (the PMIC alone 55 ms,
  regulator by regulator) held up the SD card's driver, which comes after
  them in link order, and the sound card took 9 ms of the late probes. It
  started with Goodix alone.
- **The SD card in Linux** went from 70 ms at 375 kHz plus 16 ms of tuning
  to 25 ms plus 4. The card has power from before the boot ROM to after
  Linux, so its two 10 ms post-power-on waits are 1 ms (DTS). ACMD41 is
  polled from 1 ms, not 10: the card is busy at the first and ready at the
  second (`patches/linux/0010`). `no-sdio; no-mmc;` stop the rescan trying
  SDIO and eMMC commands on an SD slot first (DTS). The card is always found
  at 1.8 V from U-Boot, and Linux's fixup for that held the clock off 10 ms
  around a switch only the host makes: 1 ms (`0014`). And a tuning phase
  that gets no data waits out dw_mmc's software timer, the hardware timeout
  plus 10 ms of spare: 1 ms of spare while tuning (`0015`). Tuning in 36
  steps, not 90 (DTS), and a 100 us data timeout while tuning (`0003`;
  back to 1 ms on 2026-11-23, see below).
- **The display.** The DSI host polled its command status every 1 ms
  (`readl_poll_timeout`, a 250 to 1000 us sleep after the first look), and
  each of a panel's ~50 init commands takes tens of microseconds: every
  10 us (`0011`). It also waited two frames after enabling the D-PHY, before
  the panels' init, while not in video mode, so no frames came: 39 ms of the
  first picture (`0012`, both screens checked by eye). The readout times
  the drawing, not the screens: as the rest got faster the panels came on
  after init, up to 27 ms, before these two.
- **Goodix** (`0013`): the kernel waits for every probe, asynchronous ones
  too, before it mounts root, and the touch controller's reset sequence
  sleeps 70 ms or more. Probe now takes the GPIOs and supplies and returns;
  the reset and setup run on a work item. Touch registers a little after
  init starts.
- **A 1 ms tick** (`CONFIG_HZ_1000`, was 250): `msleep()` rounds up to whole
  ticks, plus one, so `msleep(5)` slept 8 to 12 ms. That was the root
  device poll (12 ms between the partitions and the mount), the panels'
  init waits and their power-up delays.
- **No regulator debug, no dynamic debug**: 112 debug lines at every boot.

Found on the way:

- **`sysrq b` makes ext4 replay its journal** at the next boot (40 to 60 ms),
  since root wasn't unmounted. `reboot` (and `local/xbench`) unmounts first,
  as a power-off does; the root mount is about 13 ms then.
- **Tried and left:** `noblock_validity,noinit_itable,no_prefetch_block_bitmaps`
  on the root mount (15 to 18 ms, no better).
- A cold boot's root mount took 22 ms, against about 13 warm: open.

## Under a second: the CPU clock (2026-11-17)

![The power button to the picture, step by step](press-to-picture.png)

Everything before Linux's cpufreq runs at the CPU clock the boot loader
sets: the SPL, U-Boot, unpacking the kernel, and the kernel's own boot up to
its late probes, where cpufreq-dt comes in. U-Boot's RK3568 clock driver set
816 MHz and its core divider to 2, so the SPL ran at 408 MHz until boot.cmd
undid the divider (the CPU clock registers, `0xfdd20108`). By the RK3568's
operating points (the board DTS) 816 MHz needs 850 mV, 1104 MHz 900 mV,
1416 MHz 1025 mV, 1608 MHz 1050 mV and 1800 to 1992 MHz 1150 mV; vdd_cpu
(a FAN53555-type regulator at I2C0 0x40, 712.5 mV plus 12.5 mV a step,
VSEL0 in use) comes up at 1000 mV. `u-boot/0029` sets 1104 MHz with the
divider at 1, from the SPL on, with no regulator change; boot.cmd's
divider write is gone.

From U-Boot's start, 10 clean warm reboots:

| | 816 MHz | 1104 MHz |
|---|---|---|
| U-Boot's main loop | 48.7 ms | 37.8 ms |
| unpacking the kernel | 58.2 ms | 43.8 ms |
| `start_kernel` | 233.9 ms | 205.2 ms |
| kernel to init | about 260 ms | about 230 ms |
| picture (readout) | 567.8 ms | 491.2 ms |
| SSH up | 688.1 ms | 611.6 ms |

20 reboots in a row, all back. **Cold boots on video: the picture under a
second after the press.** 20 runs at 30 fps (4K), measured by a script: the
press from the first, quieter click in the audio, the top LED's amber from
its color in a small crop, the picture from the first frame whose screens
match the final one (a correlation, so the camera's exposure doesn't fool
it), checked by hand on one run.

| From the press | Runs | Mean | Range |
|---|---|---|---|
| top LED amber (the SPL starts) | 19 | 0.415 s | 0.394 to 0.437 s |
| **the boot screen finishes drawing** | 19 | **0.961 s** | **0.942 to 0.986 s** |
| first frame showing the picture | 19 | 0.974 s | 0.954 to 0.992 s |
| the picture complete on both screens | 19 | 0.986 s | 0.973 to 1.006 s |
| from the LED's amber to the picture complete | 20 | 0.567 s | within a frame |

"Finishes drawing" is what the boot screen's PICTURE readout times, from the
press: the LED's amber in the video (the first lit frame, less half a
frame), plus 46.1 ms from the LED to U-Boot's start, plus that run's
readout (two decimals, off its screen). The 46.1 ms is from a cold boot's
own marks: the SPL lights the LED at 96.45 ms on its counter, jumps to BL31
at 136.28, and timer5 (100.70 ms after the SPL's start when U-Boot's clock
read 52.0 ms) puts U-Boot's zero at 142.59. The fastest 10 average 0.951 s.
The first video frame showing it comes about 13 ms later: the panels' next
scan-out and the camera's frame.

The script slipped on five runs, which were measured by hand: the LED crop
on the edge of the LED (amber found late), the backlights' first frame
taken for the picture (twice), and two quiet press clicks. One run's press
made no sound at all and is left out. The boot screen read picture 0.50 to
0.52 s and SSH 0.62 to 0.65 s on the cold boots.

| From the press (cold, 17 November) | Time |
|---|---|
| button hold (the PMIC's 100 ms) | 0.10 s |
| PMIC power-up, boot ROM, DDR training, SPL read | about 0.30 s |
| SPL (card, u-boot.itb), BL31 | about 0.04 s |
| U-Boot to the kernel | 0.21 s |
| kernel to init, the boot screen drawing | about 0.31 s |
| **the picture drawn** | **about 0.96 s** |

Under a second on every run, by 14 to 58 ms to the drawing. Complete on
both screens it averages 0.986 s, and 2 of 19 runs were a few ms over
(the bottom panel scanning out a frame after the top).

Headroom if it's wanted: 1416 MHz would need the SPL to raise vdd_cpu to
1025 mV first (VSEL0, 0x80 plus 25: one I2C write, at 400 kHz in the SPL
already), and 1800 MHz 1150 mV, what Linux runs at. The SPL now runs it at
1800 MHz (1992 MHz for a few days): see "The CPU at 1416, then 1800, then
1992 MHz" below.

## The root mount and the panels (2026-11-17, evening)

Development marks through the root mount, the panels' power-up and DRM's
commit (`local/dev-patches/linux-mount-path-marks.patch`,
`linux-panel-steps-marks.patch`, `linux-commit-tail-marks.patch`). From the
card's block driver done to root mounted took 17.1 ms:

- 5.4 ms in the rootwait loop, which sleeps 5 ms between looks for the root
  device (the card had turned up while it slept).
- 7.2 ms reading ext4's orphan file (the `orphan_file` feature, e2fsprogs'
  newer default): 55 blocks of 1 KiB, one read at a time, each waiting for
  the one before.
- 2.0 ms (more on some boots) writing the superblock, which a read-write mount
  does and waits for.

Each measured over 10 clean warm reboots, from U-Boot's start:

| | init | picture | SSH |
|---|---|---|---|
| before | 482.6 ms | 492.6 ms | 613.3 ms |
| the orphan file in one batch; root polled every ms | 478.5 | 488.4 | 609.2 |
| root mounted read-only | 470.3 | 481.7 | 600.9 |
| one mode-set, not two | 470.8 | 480.5 | 600.6 |

- **The orphan file** (`patches/linux/0016`): all its reads start under one
  plug before the loop that checks them; the file is in one piece, so they
  merge. 7.2 to 1.6 ms.
- **The root device poll** (`0017`): every 0.5 to 1 ms, not 5. 5.4 to 0.1 ms.
- **Root read-only** (`ro` in boot.cmd), and init remounts it read-write after
  rcS (a `::once:` entry in inittab, which init doesn't wait on): the
  superblock write leaves the path to the picture and to SSH. Nothing writes
  to root before then: dropbear's host key is already there, and `/var/run`,
  `/var/log` and `/tmp` are tmpfs. Root goes read-write about 0.38 s into the
  kernel.
- **One mode-set** (`0002`): the panels' work item did a second commit after
  fbdev's own, which lit both panels. It changed nothing, but waited out
  another frame (16 ms) before "panels on". It now runs only when no CRTC is
  active. With today's boot screen the picture is the drawing, 10 ms after
  init, so this shows only when the panels come last.

What the panels' first mode-set does now (one boot, kernel time): the
panels power up at probe (0.101 to 0.134 s, before fb0, off the path);
the commit starts at 0.149; 10.6 ms of DSI pre-enable; each panel's prepare
42 ms (the init sequence 27.8 ms, with its 5 and 20 ms waits, then the driver
sends display-on and sleep-out again and sleeps 10 ms more); 22.4 ms in
VOP2's plane commit; 16.4 ms waiting for vblank. Lit at 0.241.

Tried and left:

- **A static boot screen.** The boot screen is linked against glibc, and
  `exec` as init pulls ld.so and libc (1.8 MB between them) off a cold card,
  page by page: about 25 ms from "Run /usr/bin/xylem-splash" to its main().
  Built static, the picture came about 7 ms sooner (12 with the one
  mode-set), but SSH about 10 ms later: busybox's init then loads libc cold
  itself. Not decided.
- The partition scan takes about 4.5 ms from the card's arrival but 8.8 and
  16.6 ms on two boots in ten: the GPT is read one 4 KiB page at a time. An
  MBR partition table would be one read; that and a root made without
  `orphan_file` wait for a full card write.

## The CPU at 1416, then 1800, then 1992 MHz (2026-11-17, night)

The SPL raised the CPU to 1992 MHz, in three steps over the night, and went
back to 1800 MHz on 2026-11-20 (the end of this section).
First 1416 MHz. `u-boot/0030`: the SPL's board init (`spl_board_init`,
`CONFIG_SPL_BOARD_INIT`) writes 1025 mV to vdd_cpu's running voltage (a Silergy SYR827 at I2C0 0x40,
VSEL0 = 0x80 + 25), reads it back, waits 100 us for the ramp, then raises the
CPU from 1104 to 1416 MHz. If the write or the read-back fails, the CPU stays
at 1104 MHz, which vdd_cpu's power-on 1000 mV carries. U-Boot proper's clock
driver keeps 1416 MHz when it finds it and sets 1104 MHz otherwise, so it
never raises the clock without the voltage. Linux finds 1416 MHz at 1025 mV,
one of its operating points, until cpufreq takes over. A warm reboot finds
vdd_cpu where Linux left it (1150 mV at 1992 MHz) and sets 1025 mV the same.

10 clean warm reboots, from U-Boot's start:

| | 1104 MHz | 1416 MHz |
|---|---|---|
| U-Boot's main loop | 37.8 ms | 31.9 ms |
| `start_kernel` | 206.1 ms | 189.2 ms |
| init | 471.6 ms | 427.3 ms |
| picture (readout) | 481.6 ms | 437.1 ms |
| SSH up | 601.8 ms | 558.1 ms |

The 1104 MHz column is the 300-boot soak's means (U-Boot's main loop from
the earlier bench). About 44 ms off the picture and SSH: most of it in the
kernel's boot before cpufreq, the rest in U-Boot and the kernel's unpacking.
The SPL's own reads of u-boot.itb run after the raise too, so a cold boot
gains a little more before U-Boot's start, which the readout doesn't see.

Then 100 warm reboots in a row: all 100 reached Linux, none fell back
(picture 439.4 ms, SSH 559.9 ms over the 99 with a readout). Boot 100's USB
link never came up, for a reason that has nothing to do with the clock: the
cable port's USB PHY failed to probe ("failed to register extcon device",
-EEXIST). The extcon class is created by the first extcon device to
register, with no lock; with `driver_async_probe=*` both USB PHYs register
at once, and now and then both try to create it. Before async probing they
probed one after the other.

### 1992 and 1800 MHz: the core clock bits, measured

1992 MHz (1150 mV, BL31's PLL and divider settings) hung right after the
SPL lit the LED, twice, and so did 1800 MHz; each time the card went back to
1416 MHz in the reader. The same register steps done by hand from Linux
(`devmem`, the step number written to the boot flag's page first, which a
reset keeps) found the cause, at the cost of a reset each:

- From BL31's setup the steps reached 1800 MHz. From U-Boot's (a boot with
  `cpufreq.off=1`, so the clocks stay as U-Boot left them) they hung at
  step 7, powering the APLL down to relock it.
- A timed busy loop, with one bit changed at a time, shows what the bits do.
  U-Boot's driver has them wrong. The cores run from the APLL after its
  slow-mode switch, or from GPLL with clksel0 bit 6. clksel0 bit 7 (U-Boot's
  `CLK_CORE_PRE_SEL`) takes them from the APLL ahead of that switch, so
  powering the APLL down stops them. clksel2 (`sclk_core`) isn't the cores'
  clock at all but the cluster's shared clock: halving it cost about 5%.
  (So `u-boot/0029`'s "halved CPU" was this shared clock at half the rate;
  the cores ran at 816 MHz.) Moved onto the APLL undivided at 1992 MHz under
  Linux, it hung the CPU.
- CPU GRF 0x010 and 0x110, the core PVTPLL's ring length (U-Boot sets 0x2b):
  BL31 sets 0x53, 0x43, 0x3b and 0x33 at 900, 1025, 1100 and 1150 mV. Not
  the cause (Linux ran 3 s at 1992 MHz with 0x43), but set as BL31 does.

So the raise now parks the shared clock and then the cores on GPLL, sets the
dividers, relocks the APLL at 1800 MHz, and moves the cores back, with the
shared clock at half the APLL, as BL31 runs it at 1416 MHz. Tested by hand
from U-Boot's setup first (four cores flat out for 3 s), then in the SPL:

| | 1416 MHz | 1800 MHz |
|---|---|---|
| U-Boot's main loop | 31.9 ms | 27.6 ms |
| `start_kernel` | 189.2 ms | 181.2 ms |
| init | 427.3 ms | 410.2 ms |
| picture (readout) | 437.1 ms | 420.1 ms |
| SSH up | 558.1 ms | 541.1 ms |

Then 100 warm reboots in a row, all back, none fell back: picture 419.4 ms
(the slowest 442), SSH 539.9 ms. About 17 ms more than 1416 MHz, less than
the clock alone would give: the shared clock is at 900 MHz here, where the
1416 MHz SPL ran it at 1416.

Then 1992 MHz, the top of the operating points and what Linux runs this CPU
at, with the same park: the same 1150 mV and GRF setting, the PLL at 24 MHz
x 83 and the GIC, debug and peripheral clocks at 1/7, as BL31 sets them. By
hand from U-Boot's setup first, then in the SPL; the shared clock is at
996 MHz.

| | 1800 MHz | 1992 MHz |
|---|---|---|
| U-Boot's main loop | 27.6 ms | 25.9 ms |
| `start_kernel` | 181.2 ms | 176.0 ms |
| init | 410.2 ms | 396.4 ms |
| picture (readout) | 420.1 ms | 406.4 ms |
| SSH up | 541.1 ms | 529.4 ms |

Then 50 warm reboots in a row, all back, none fell back: picture 409.0 ms
(the slowest 434), SSH 531.2 ms. Cold boots (a power-off and the button,
vdd_cpu from its power-on 1000 mV) came up the same way: three at 1800 MHz
(picture 0.448 s on the last), two at 1992 MHz (0.433 s). The 1800 MHz
SPL had development LED marks for each step (which is how its hang showed
up inside the raise); they're gone, and 10 reboots without them read
picture 409.3 ms, SSH 531.6 ms.

### Back to 1800 MHz (2026-11-20)

A second RG DS Plus, a developer's, never booted the 1992 MHz SPL: the LED
stayed amber over several cold boots. Their bisect put it exactly at the
1992 MHz commit (66c0d39); the 1104 MHz SPL before it boots. Yet that chip
holds 1992 MHz under Linux. Stepped through 1416, 1608, 1800 and 1992 MHz
with four cores flat out for 20 s at each, it read the same clock settings
and vdd_cpu as this unit (1150 mV at 1800 and 1992 MHz). Only the CPU GRF
field differs, one step up at every voltage: 0x4b, 0x43 and 0x3b at 1025,
1100 and 1150 mV, against 0x43, 0x3b and 0x33 here. BL31 picks it per chip,
so the two chips are binned differently; the SPL writes 0x3b, what that chip
runs at 1150 mV anyway.

The 1800 MHz SPL boots it (picture 0.68 s there; its boots run slower than
this unit's for a reason not looked into yet). A 1992 MHz SPL that set
vdd_cpu's ramp to Linux's 4 mV/us and waited 1 ms instead of 200 us still
left it amber. On this unit that build booted as before, and showed the
SYR827 powering on at its fastest ramp, 64 mV/us (control register 0x80), so
a slow ramp was never the cause. Cause not found: with no serial console on
that unit, nothing says where it stops.

So the SPL raises the CPU to 1800 MHz again, the rate soaked here at 100 of
100 (picture 419.4 ms, about 10 ms behind 1992 MHz).

### Tuning blind: 0003 back to 1 ms (2026-11-23)

On Helaas's unit (a Netac card), Linux's tuning sweep mostly timed out: the
card takes about 370 us to send each tuning block, and `0003` had cut the
data timeout to 100 us. The few phases that got through picked the sample
phase, usually 40 (inside the good range) but sometimes 120, beside the bad
phases at 90 and 100. Reads there came back wrong: init (`xylem-splash`)
died of SIGSEGV and the unit reset, ext4 found checksum errors, and once the
root mount hung on amber. With the cap at 1 ms the sweep reads
`+++++++++c.+++++++++++++++++++++++++`, the good range is 110 to 80 degrees
(34 of 36), and Linux sets 280 on every boot, as U-Boot does. The sweep
takes 13.4 to 17.2 ms instead of 1.6 ms, while other drivers probe. His 100
warm reboots on it: no self-resets, no SD errors, init 0.477 s on average
against 0.489 s and never over 0.518 s (about one boot in five had been
about 110 ms late). On ours, 20 warm reboots at 1800 MHz: picture 423.1 ms,
SSH 544.0 ms, the same as before (423.1, 543.4). Our own logs had Linux at
about 40 on some boots and 205 on others, which fits the same blind tuning
(not checked phase by phase). `0018` logs every sweep in that form, one
character per phase (`dmesg | grep tuning`), and sweeps again, up to twice,
when the best run is under half the phases. Helaas's notes also cover the
SPL's read errors at SDR104 (branch `agent/warm-reboot-trail`).

## The USB link after a warm reboot (2026-11-15, fixed 2026-11-23)

After a warm reboot, about one boot in five (more in some runs), the USB
gadget never reaches the computer until the cable is replugged. Logged on the
unit: the controller runs with its pull-up on (DCTL run/stop set) but stays
"not attached" with the link in Suspend. A soft disconnect and reconnect
fixed it sometimes; restarting the dwc3 driver always did. Most likely the
USB 2 PHY keeps its state across the warm reset. Next: reset the OTG
controller and its PHY early in the boot (U-Boot's preboot, beside the card
power cycle, or Linux). Cold power-on hasn't shown it.

2026-11-16: not seen in more than a hundred warm reboots since U-Boot's SD
driver changed for SDR104 (above). Watching before calling it gone.

2026-11-23: back once in a few hundred warm reboots, and found. The boot
finished and the gadget was up at 0.29 s, then at 2.749 s dwc3 logged
`failed to enable ep0out` and the computer never saw the unit. The same
line, at 2.738 s, is in a log from 2026-11-17. About 2 s after it probes,
the USB 2 PHY's driver (`phy-rockchip-inno-usb2`) runs BC1.2 charger
detection on the OTG port, with the gadget already up. Its data contact
detection normally sees the host on its first 100 ms poll, and the port is
a standard downstream port. On a bad boot it saw nothing on all 6 polls, so
the driver took the port for a floating charger and powered the PHY off,
for good. A test kernel that forced that timeout lost USB on every boot,
with the PHY off at 2.7486 s, 0.3 ms before the real failure's line.

Nothing on the board reads the charger type (the RK817 charger doesn't use
the PHY's extcon), so `linux/0019` skips the detection: a port with VBUS is
a standard downstream port straight away. Tested: the port set at 2.08 s on
every boot, two cable replugs and a bounce on plug-in, the battery
charging, and 30 warm reboots with the picture at 423.7 ms, as before. Why
data contact detection missed the host on those boots isn't known; without
the detection it no longer matters. The 2026-11-15 cases (pull-up on, link
in Suspend, fixed by restarting dwc3) fit the same cause: a PHY powered off
under a running controller.

## Windows and the cable's empty serial string (2026-12-07)

Windows 11 never took the cable's gadget: "USB device not recognized",
Device Manager's "USB Composite Device" with Code 10, and the gadget on the
unit stuck at `addressed` (no SET_CONFIGURATION). Found on the MLP1 under
Green Genes, which runs this `S10usbgadget` with its own address; the DS
Plus's is the same apart from the address and names, on the same 7.1.2
kernel.

The device descriptor names a serial string (index 3) even though nothing
writes `strings/0x409/serialnumber`: configfs sets `iSerialNumber` from its
string table whether the string is empty or not (`configfs.c`). A module that
logged the gadget's control requests showed each of Windows' tries: the
device descriptor, the configuration, the BOS, the MS OS string, then string
3, answered with an empty string descriptor (`02 03`). Then nothing for
500 ms, a bus reset, and after four tries Windows gave the port up. Linux
and macOS take the empty string. Ruled out first, one at a time: the
composite class codes (EF/02/01), the MS OS descriptors, the mass storage
function beside NCM, NCM alone, and the PHY's L1 sleep signal (`ENBLSLPM`).

`S10usbgadget` now writes the serial `XYLEM-60`, the cable network's number,
as the MACs are (Green Genes' MLP1 and RG DS use their own numbers, 61 and
up, so units on one computer keep apart). With a serial, Windows went on at
once: the strings, SET_CONFIGURATION, the WINNCM compatible ID, NCM up,
DHCP, ping. Tested on the MLP1 with Windows 11 (25H2), Linux Mint 22.3 and
macOS; not yet on a DS Plus. One write in rcS before the gadget binds: no
boot time to measure.

## Open: a warm reboot that hung before Linux (2026-11-17)

One warm reboot in about 95 that evening never came back: no USB device on
the computer at all, the top LED dark or amber, and a power-off to recover.
pstore still held the boot before it, so this one never reached 38 ms of
kernel time (ramoops starts recording there, from the log's start): it hung
somewhere from the boot ROM and the DDR blob to the kernel's earliest setup.
Not the USB link above, where Linux ran. Amber would mean the SPL ran (it
lights it); dark, earlier.

After it, 300 warm reboots in a row (`local/xsoak2`) all came back, none
through the fallback script and none with U-Boot's card retry: so far 1 in
about 395.

2026-11-23, on the Green Genes unit (its own card, a Netac, at SDR104): 3
stuck in about 65 warm reboots, the top LED amber (so the SPL ran), pstore
holding the boot before each time. And two boots through `boot.good.scr`
whose boot before had cleared the mark: in between, a boot nobody saw got to
`booti` and reset by itself. Nothing says where any of them stopped, so
`u-boot/0031` adds a boot trail: each boot's steps, from the SPL's start to
the jump to the kernel, and what the SPL and U-Boot print, in the boot
flag's page, which a reset keeps. The next boot reports the two before it
in `/proc/device-tree/chosen/xylem,trail` ("good", or where it stopped),
and the log of a kernel that died before ramoops in `xylem,lastlog`. The
SPL giving up and the end of the boot command now light the top LED red
alone. `scripts/reboot-soak.sh` reboots over SSH and logs it all per boot.
The evidence, the hypotheses and the way to a fix are in umrk-workspace's
`plans/xylem/warm-reboot-hangs.md`.

On the unit the same evening, the trail found its first failure in its own
build: the SPL's read of atf-6 at SDR104 ends in a data CRC error
(RINTSTS 0xa4) every boot, at card sectors 17474 and 17476, which hold data
in the new u-boot.itb's layout and zeros in the old one. Linux reads them
fine at its phase (40 degrees; the SPL's is 280). And with no stop command
after a failed read, every read after it failed too, so the SPL gave up.
`u-boot/0032` stops the read and tries it again; its re-tune finds the same
phases and doesn't help. `u-boot/0033` steps down the bus mode from the
second failure on (SD high speed, 50 MHz), stops the DMA wait at a data
error, resets the FIFO and DMA after one, and flags each retry and
step-down in the trail. 100 warm reboots on it: none stuck, every boot
through the SPL's step-down, and 3 that reset by themselves, each a kernel
panic because `xylem-splash` (PID 1) died of SIGSEGV. `scripts/read-trail.sh`
reads the trail out of RAM over SSH, for a boot whose U-Boot didn't report
it.

2026-11-24: three warm reboots, each right after minutes of GPU load,
stopped red the same way: U-Boot's tuning sweep timed out on every phase
after 90, and nothing could reset the controller, since dw_mmc had no
reinit op. `u-boot/0034` adds one; after a failed tuning phase it waits up
to 2 ms for the data state machine and the card's DAT0 to go idle and
resets the controller only if one is still busy (a reset at once broke
cold boots). If the boot command finds
nothing to boot, it resets the SoC once (`xreset`). It also keeps the
SPL's first failed read in the trail. That showed why the SPL failed atf-6
on every boot, cold or warm: U-Boot's dw_mmc never set the card read
threshold (`CDTHRCTL`), so the controller stopped the card clock in the
middle of a block whenever its FIFO filled, which SDR104 doesn't allow. It
filled because the DMA into SRAM drained it slower than the card filled it.
`u-boot/0035` sets the threshold as Linux does. In Linux, `linux/0021`
fixes a race creating the extcon class under async probe, which failed the
USB 2 PHY's probe on one boot in about 200 (green, SSH up, no USB).
`linux/0020` (a guess that never fired) and `linux/0022` (a log of the OTG
state machine) are for one boot with the gadget up and no link, still
unexplained. On 0034, 0035 and `linux/0021`: 354 warm reboots (52 after 3
minutes of load, 302 idle) and 3 cold boots, none stuck, none reset by
themselves, no SPL retry or step-down where the flags were read, USB on
every boot. `reboot-soak.sh
-c` keeps what its command prints per boot in `<log>-pre.log` and notes a
boot whose SPL or U-Boot retried ("retried"), and `read-trail.sh` prints
the SPL's first failed read.

Eric's review of these (2026-11-30) changed three things. The trail no
longer marks every failed tuning phase: most of a sweep fails, so a marginal
card could have pushed the SPL's own marks out of the boot's 36. A sweep's
mark counts them instead (`tune11+34f1`: the window from phase 11, 34 long,
and 1 phase failed), and a controller reset leaves `T<phase>:` with RINTSTS
and STATUS, the sweep's first only, then `resets<n>` if there were more. The
2 ms wait itself is unchanged: it waits on both busy bits of STATUS, the
data state machine's (bit 10) and DAT0's (bit 9), and the comment now says
so. The reset after load had the state machine busy and DAT0 not (STATUS
0x9d06). And `linux/0020` looks again for VBUS only in the first 10 s after
boot, the warm reboot it's for. Unplugged on battery it leaves VBUS to the
bvalid interrupt, as upstream does, rather than waking the unit every 2 s,
and the kernel log says when it stopped looking (`xylem: no VBUS after ...
ms of looking`).

The boot loader with these changes was soaked on 2026-12-09, on Helaas's DS
Plus with a generic 58 GiB card: 100 idle warm reboots, then 40 after three
minutes of GPU, CPU and card load each (58 to 69 °C). All 140 came up on the
main script, none stuck and none reset by itself; under load the picture
came at a median 0.482 s and SSH at 0.635 s. Three cold boots followed (off
for 15, 215 and 27 s, then the power button): all on the main script, the
picture at 0.491 to 0.497 s, the cable up. The new marks read back as
written (`tune12+34f1` on every warm boot). One thing isn't as the notes
above have it: on this card the controller reset isn't a matter of load.
None of the 40 hot boots reset. The last three idle boots did, one after the
other, and so did the first cold boot, each with the same STATUS
(`T10:9d06`: the state machine busy, DAT0 not), and every one of them
booted. What brings the reset on isn't known.

The new `0020` then ran on both units. On Helaas's it ran in Green Genes'
kernel with only that patch changed, since that is what the card carries:

- 40 idle warm reboots with the cable in: the cable up on every boot
  (`otg b_peripheral` at 4.13 s) and nothing from the patch.
- A cold boot with the cable in: the same.
- A boot with the cable out: `no VBUS in b_idle, looking again until 10 s
  after boot` at 2.08 s, and once, at 10.28 s, `no VBUS after 8192 ms of
  looking, back to its interrupt`. Then nothing until the cable went in 22
  minutes later, when the interrupt brought the port up (`VBUS after 1318635
  ms without`, `b_peripheral` 2 s after it).
- The cable pulled and put back three times on the running unit: the port
  back each time, the patch silent.

Eric's unit ran the branch's own build on 2026-12-10, with the committed boot
loader, the kernel with `0018` to `0022` and a 126 GB card: 300 idle warm
reboots, all back. The trail's boot numbers run from 5 to 304 with no gap,
and no boot retried or stepped down, in the SPL or in U-Boot (in November
that unit stepped down on 9 of 101, 28 of 101 and 4 of 31). Every boot took
the main script at SDR104 with the same sweep (`tune0+36f0`); init came at
0.414 s on average and SSH at 0.547 s, at 40 to 45 °C. That run had no load
and no cold boots.

A load run followed overnight, on the same card and build (`3d5a92e`):
three minutes of load before each warm reboot (four CPU loops and direct
reads of the card), paused at 70 °C and picked up again at 66 °C. 172 warm
reboots, all back. The trail runs from 315 to 486 with no gap, no boot
retried or stepped down, in the SPL or in U-Boot, and every boot took the
main script at SDR104 (`mmc=9,150000000,4`). The SoC was at 64 to 72 °C at
each reboot. Linux logged no SD errors, before a reboot or after it; init
came at 0.413 s on average and SSH at 0.545 s. Before the temperature limit
went in, two boots rebooted at 86 and 79 °C, and both came back clean.

Heat narrows the tuning window, and that is the one thing it changed.
U-Boot's sweep found every phase good on all 300 idle boots (`0-35/36@180`);
warm, it found two to four bad ones on every boot: `6-3/36@230` on 163,
`7-2/36@230` on 8 and `5-2/36@220` once. Linux took phase 230 on all 172,
against 210 on 291 of the idle 300. Nothing failed because of it: the middle
of the good run is a long way from the bad phases. Cold boots are still not
covered on this unit; Helaas's had them.

It showed one thing the trail doesn't flag. The SPL's time to `boot.cmd`
(`xylem.t5`) came in two groups: 246 boots at 76.67 ms and 54 at about
87.7 ms, scattered through the run. On two of the slow boots the SPL's own
marks put all of the extra time in the card's `op_cond` step, 13.5 ms
against 2.26: the card answers busy to the first ACMD41, and the SPL waits
and asks again. The read of `u-boot.itb` took 14.03 ms either way. That is
about the +12 ms November's notes put down to the step-down, and whether
some of that was this isn't known. Under load the two groups were the same:
140 boots at 76.87 ms and 28 at 87.8 to 89.1 ms (19% slow, against 18%
idle), so the `op_cond` wait doesn't depend on temperature. Both runs also
had a few boots in neither group (80.0, 82.2, 82.8 and 94.0 ms warm; 77.8,
79.9, 82.6 and 93.6 ms idle), none flagged on the trail and without the
SPL's marks to say which step took the time.

Helaas's unit reads another number altogether. The twelve values kept from
it (November and December, warm and cold boots, two cards) run from `2ca221`
to `2eb627`, which is 122 to 128 ms at timer5's 24 MHz. Eric's raw values
are the same kind of count: `1c1307` on a fast boot (76.66 ms) and `201c71`
on a slow one (87.68 ms), against `2ca221` (121.88 ms) on Helaas's. So the
two units are counted the same way and the 45 ms between them is real. Why
Helaas's unit takes that long isn't known, and its soaks didn't keep
`xylem.t5` for every boot, so they can't say whether its card comes in two
groups as well.

## The power button (2026-11-15)

The RK817 powers on once the button has been held for 500 ms (its OTP
default, read as 0x06 on this unit) or 100 ms, set by bit 7 of
`PMIC_PWRON_KEY` (0xF7; RK817 datasheet; the RK809 ships at 100 ms). Linux's
RK817 driver sets that bit at probe (`patches/linux/0007`; until 2026-11-16
boot.cmd wrote 0x86, an I2C write costing 12 ms of U-Boot). It takes effect
from the next power-on. Checked: cleared to 0x06 by hand, it read 0x86 after
the next boot. Tested: powered off, USB unplugged, a quick tap
(about 0.2 s, too short for the old setting) turned it on, so the setting
lasts through a power-off while the battery stays connected. A 100 ms bump
could also turn it on, in a bag say; that's the trade.

## Safety nets for updating over SSH (2026-11-15)

- **A new kernel boots once as a test.** `/Image.try` (and `/try.dtb`) on the
  boot partition is booted once, after boot.scr writes `/tried`; confirmed, it
  becomes `/Image`, and if it never comes up, the next reset boots `/Image`.
- **A broken boot script falls back.** U-Boot runs `/boot.good.scr` when
  `/boot.scr` fails, and the command line says which ran (`xylem.script=main`
  or `good`). Tested with a script U-Boot's shell can't parse.
- **Keep boot.cmd's commands plain:** one-line ifs, no nesting, no apostrophe
  or pipe outside comments. Each of those, once, stopped the boot.
- **A boot that never finishes falls back** (2026-11-17). Until then, a
  script that booted a kernel that couldn't get going was a boot loop: a test
  script passed `rootflags=noatime` (a VFS flag, which ext4 refuses as a
  mount option), root didn't mount, the kernel panicked, `panic=1` rebooted,
  and U-Boot ran the same script again. The power button only rebooted it,
  and the card came out to fix `boot.scr` in the Mac's reader. Now boot.cmd
  writes a mark to a word of RAM (0x30040000, a 4 KiB page reserved in the
  device tree right after ramoops) just before `booti`, and
  `/etc/init.d/S99bootdone`, last in rcS, clears it once dropbear is up. A
  boot.scr that finds the mark still set clears it and boots nothing, so
  U-Boot runs `boot.good.scr`, and the command line says
  `xylem.last=unfinished`. Tested: the mark set by U-Boot reads back in
  Linux; left set, the next boot fell back; a forced panic
  (`echo c > /proc/sysrq-trigger`) with the mark set fell back, and the boot
  after that went through `boot.scr` again. 10 warm boots: picture 492.6 ms,
  SSH 613.3, the same as before (491.2, 611.6).
  - The first idea was a flag in a PMU GRF register, but those don't survive
    the reset: OS_REG1 (0 at boot, so free) read 0 again after a panic, and
    OS_REG8 to 11 change between boots. RAM does, as ramoops shows.
  - A hang still needs the button: a long press powers off, and RAM likely
    loses the mark. A watchdog would turn a hang into a reset that falls back.
  - When Leaf's launcher runs, the clear moves to its "up" moment, with the
    green LED.

## Then

- The two DSI panels (ROCKNIX's `rocknix,generic-dsi` driver), a splash, and
  the compositor.
- Panfrost, audio, Wi-Fi/BT, battery, buttons and the stick.
- Leaf on top.

## Power model (open decision)

Leaning the TortOS way: full power-off and a fast cold boot, no suspend. That's
how plastron runs the Pixel 2 and Brick: `powerkey` calls `poweroff`, and
`CONFIG_SUSPEND` is compiled out. If the cold boot is fast enough, sleep earns
nothing. The alternative is suspend-to-RAM for instant wake, which the lid
sensor would use but which needs the kernel, PMIC and launcher to cooperate.
To settle with Helaas; tracked in the shared decisions doc. Night one is
full power-off either way.

## Notes

- Power-on and reset are PMIC/boot-ROM behavior, not storage. The boot ROM runs
  once per reset; with no card it enters maskrom (USB `2207:350a` on the
  DC/USB port) and doesn't look at the card again, so a card slotted in later
  needs a reset. Hold-to-power-on is the rk817's ONKEY, set in hardware.
  Plugging in USB power also powers the unit on.
- OP-TEE: stock ships BL32. Whether xylem needs it for night-one boot is open;
  mainline U-Boot can boot without a loaded OP-TEE, so leave it out first.
