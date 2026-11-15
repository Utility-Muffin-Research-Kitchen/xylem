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
  once per reset; with no card at power-on it halts, so a card slotted in later
  needs a reset. Hold-to-power-on is the rk817's ONKEY, set in hardware.
- OP-TEE: stock ships BL32. Whether xylem needs it for night-one boot is open;
  mainline U-Boot can boot without a loaded OP-TEE, so leave it out first.
