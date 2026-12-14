# xylem

A minimal Linux for the Anbernic RG DS Plus, built to boot fast from the SD
card and run [Leaf](https://github.com/Utility-Muffin-Research-Kitchen/Jawaka).
The Miniloong Pocket 1 (MLP1) will follow onto the same distro, in place of
riding on stock LoongOS.

The RG DS Plus has no eMMC and no SPI flash: the card is the whole system, and
the only boot source. xylem is as little as it takes to boot fast and run
Leaf's launcher. Xylem is the tissue that carries water up to the leaves.

Working name.

## Status

It boots. On the RG DS Plus, xylem comes up to a shell over the USB cable and
shows its boot screen on both panels: from the bootloader's start, the
picture is up in about 0.42 s and SSH in about 0.54 s, and the picture is
drawn about 0.9 s after the power button is pressed. No Wi-Fi, audio or
Leaf yet. `docs/setup.md` gets a unit running it; `docs/bring-up.md` has how
it got here, with measurements, and what's open.

The hardware: a Rockchip RK3568 (four Cortex-A55), 1 GB RAM, two 1024x768 DSI
panels, one Goodix touch, Realtek RTL8821CS Wi-Fi. It boots straight from the
card, DDR init and all, with no flash to fall back to.

## Approach

A Buildroot external tree, built in Docker, laid out like Eric's TortOS distro
[plastron](https://github.com/ericreinsmidt/plastron): a board directory per
device, a kernel from kernel.org with ROCKNIX's patches and device tree, a
bootloader built from source, and a card image from `genimage`. plastron is
reference only; no xylem work happens in it.

It is one distro for the Rockchip RK356x family of handhelds. What every
board shares is in `buildroot/common`; a board's folder holds only what is its
own, and `make BOARD=name DEV=1` (or `make BOARD=name VERSION=X.Y`) builds its
image. The RG DS Plus is the first board and the default.

ROCKNIX already supports the RG DS Plus (`rk3568-anbernic-rg-ds-plus.dts`, ALSA
UCM, input and audio configs), so its kernel patches, config and device tree
are the starting point.

## Layout

```
buildroot/              a Buildroot external tree (BR2_EXTERNAL)
  common/               every RK356x board: the kernel's patches and config,
                        U-Boot's patches, the common overlay and config
                        fragment, post-build.sh
  board/rgdsplus/       the RG DS Plus: its config fragment, device tree,
                        bootloader, U-Boot series, card layout and overlay
  package/              xylem's own packages (the boot screen)
scripts/                the build, the bootloader's build, and what talks to
                        a unit over the cable (boot times, soaks, the trail)
docs/                   bring-up notes and the plan
local/                  per-person, never pushed (keys, drafts, the stock image)
THIRD-PARTY.md          what in an image isn't xylem's, and where it is from
```

## License

xylem's own files are free software under the GNU General Public License,
version 3 or any later version ([LICENSE](LICENSE)). The kernel and U-Boot
patches, the device trees and the boot loaders keep their own licenses.
