# xylem

A minimal Linux for the Anbernic RG DS Plus, built to boot fast from the SD
card and run [Leaf](https://github.com/Utility-Muffin-Research-Kitchen/Jawaka).
The Miniloong Pocket 1 (MLP1) will follow onto the same distro, in place of
riding on stock LoongOS.

The RG DS Plus has no eMMC and no SPI flash: the card is the whole system, and
the only boot source. xylem is as little as it takes to boot fast and run
Leaf's launcher. Xylem is the tissue that carries water up to the leaves.

Working name; private while it's brought up.

## Status

It boots. On the RG DS Plus, xylem comes up to a shell over the USB cable and
shows its boot screen on both panels: from the bootloader's start, the
picture is up in about 0.49 s and SSH in about 0.61 s, and the picture is
drawn about 0.96 s after the power button is pressed. No Wi-Fi, audio or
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

ROCKNIX already supports the RG DS Plus (`rk3568-anbernic-rg-ds-plus.dts`, ALSA
UCM, input and audio configs), so its kernel patches, config and device tree
are the starting point.

## Layout

```
buildroot/              a Buildroot external tree (BR2_EXTERNAL)
  board/rgdsplus/       the RG DS Plus: kernel config, patches, device tree,
                        bootloader, card layout, rootfs overlay
docs/                   bring-up notes and the plan
local/                  per-person, never pushed (keys, drafts, the stock image)
```

## License

xylem's own files are free software under the GNU General Public License,
version 3 or any later version ([LICENSE](LICENSE)). The kernel and U-Boot
patches, the device trees and the boot loaders keep their own licenses.
