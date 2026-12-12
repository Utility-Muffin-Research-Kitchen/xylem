# xylem Agent Instructions

xylem is Leaf's own Linux distro for the Rockchip RK356x family of handhelds:
the Anbernic RG DS Plus first, the MLP1 next. A Buildroot external tree, built
in Docker, that boots from the SD card. What every board shares lives in
`buildroot/common`; a board's folder (`buildroot/board/BOARD`) holds only what
is its own, and common scripts read what differs from `/etc/xylem/board`,
never from a board's name.

## The one rule above the rest: speed first

xylem exists to come up fast. Keep it minimal. Every choice, every package,
every line in the kernel config and the boot path is weighed against boot time
first. When in doubt, leave it out: the smallest thing that boots and runs Leaf
wins over the more capable thing that costs milliseconds at boot. This is the
driving force of all xylem work.

## Working rules

- A UMRK repo. It sits in the workspace with the others (`~/Developer/UMRK/`).
- Eric and Helaas both work here. Changes go through PRs to a protected `main`.
- Either of us may push a branch and open a PR. Merging needs the other's
  review: agreed between the two of us, not enforced by a rule on GitHub.
- `local/` and `attic/` are git-ignored. `local/` is each person's own space
  (SSH keys, drafts, scratch, the stock card image); the build reads only
  `local/authorized_keys` from it. `attic/` holds retired things.
- Shared plans live in `umrk-workspace/plans/xylem/`, not here. Drafts stay in
  `local/`.

## plastron is reference only

Eric's TortOS distro
[plastron](https://github.com/ericreinsmidt/plastron) (`~/Developer/plastron`)
shows how this work was done before: the Buildroot external tree, the Rockchip
bootloader packing, the kernel-from-source route, the card layout, the USB-NCM
link, the updater. Read it for reference. Never write to it, switch its branch,
or add a worktree of it for xylem.

## The first board: the RG DS Plus

Rockchip RK3568 (4x Cortex-A55, Mali-G52), 1 GB RAM. Two 1024x768 MIPI DSI
panels, one Goodix touch, one analog stick, RTL8821CS Wi-Fi/BT. No eMMC, no SPI
flash: the card boots the whole chain (DDR init, SPL, U-Boot, OP-TEE, kernel).
ROCKNIX supports it under `rk3568-anbernic-rg-ds-plus.dts`.
