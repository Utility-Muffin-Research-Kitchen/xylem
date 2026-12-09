# Third-party notices

xylem's own files (its Buildroot tree, scripts, patches and the boot screen)
are licensed under the GNU General Public License, version 3 or later; see
`LICENSE`. Patches to the kernel, U-Boot and other programs are under the
licenses of the code they change.

An image xylem builds carries a great deal that isn't xylem's: the Linux
kernel, the boot loader, Buildroot's system and the libraries on top of it,
and closed parts from Rockchip. They keep their own licenses. This file says
what they are and where they come from, and credits the projects xylem builds
on, ROCKNIX above all, even where no license asks for it. Buildroot's
`make legal-info` writes the full package list of a build, with versions,
licenses and sources (`legal-info/manifest.csv` in the build's output).

In an image, this file is at `/usr/share/licenses/xylem/THIRD-PARTY.md`.

It is begun, not finished: it covers what the tree carries today. Each part
that comes in later brings its line in the same commit.

## Every board

- **Buildroot** 2026.02.3 (GPL-2.0-or-later), https://buildroot.org: builds
  the system, its compiler and every package in it.
- **The packages in an image**, from glibc and BusyBox up, each under its
  own license; `legal-info` has them, with their versions and sources.
- **libstdc++**, GCC 15.2.0's C++ library (GPL-3.0-or-later with the GCC
  Runtime Library Exception), https://gcc.gnu.org: in every image, for the
  programs built with the toolchain's C++.
- **Linux** 7.1.2 (GPL-2.0), https://kernel.org, with the patches in
  `buildroot/common/linux/patches`. The first is **ROCKNIX's** generic DSI
  panel driver (https://rocknix.org; release 20260901, commit `1ebff24`), as
  plastron carries it. Three are mainline's, taken back to 7.1.2 with their
  authors and sign-offs: two fixes to the USB gadget's NCM function (`0024`,
  `0025`) and Rockchip's IOMMU fix (`0027`, by Simon Xue). The GPU node for
  Arm's Mali driver (`0023`) follows ROCKNIX's RK3566 patch for it, by Danil
  Zagoskin. The rest are xylem's, each saying what it changes and why. The
  kernel's config starts from ROCKNIX's
  (`buildroot/common/linux/linux.config.rocknix`).
- **U-Boot** v2025.10 (GPL-2.0-or-later), https://u-boot.org, with the
  patches in `buildroot/common/u-boot`. Some follow **plastron's**
  (Eric Reinsmidt's TortOS distro, https://github.com/ericreinsmidt/plastron);
  each of those says so.
- **Rockchip's rkbin**, https://github.com/rockchip-linux/rkbin, at commit
  `3e288fe814e059dd06833495f845cab04ac20a5c`, under the license that
  repository carries: closed binaries, fetched at build time and checked by
  SHA-256 (`scripts/build-bootloader.sh`), never committed as they are. The
  boot loader built from them is committed, in each board's `bootloader/`.

## The RG DS Plus

- **Its device tree** (`buildroot/board/rgdsplus/dts`) is ROCKNIX's
  `rk3568-anbernic-rg-ds-plus.dts` and `rk3568-anbernic-rg-ds.dtsi`
  (GPL-2.0-or-later or MIT), with xylem's changes.
- **Its boot loader** (`buildroot/board/rgdsplus/bootloader`): `idbloader.img`
  holds rkbin's DDR init `rk3568_ddr_1056MHz_v1.26.bin` and U-Boot's SPL;
  `u-boot.itb` holds U-Boot and rkbin's `rk3568_bl31_v1.46.elf`. rkbin's
  `rk356x_spl_v1.14.bin` is fetched too, for recovery over USB; it is in no
  image.
