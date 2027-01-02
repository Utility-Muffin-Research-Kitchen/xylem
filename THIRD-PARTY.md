# Third-party notices

xylem's own files (its Buildroot tree, scripts, patches and the boot screen)
are licensed under the GNU General Public License, version 3 or later; see
`LICENSE`. Patches to the kernel, U-Boot and other programs are under the
licenses of the code they change.

An image xylem builds carries a great deal that isn't xylem's: the Linux
kernel, the boot loader, Buildroot's system and the libraries on top of it,
and closed parts from Rockchip. They keep their own licenses. This file says
what they are and where they come from, and credits the projects xylem builds
on, ROCKNIX above all, even where no license asks for it. `make BOARD=... legal-info`
writes the full package list of a build, with versions, licenses and sources,
into `out/legal-info-BOARD/` (including the toolchain packages when built with
the prebuilt SDK) and, when `LIB32=1`, `out/legal-info-lib32/`.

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
- **libgomp**, GCC 15.2.0's OpenMP runtime (`libgomp.so.1`, GPL-3.0-or-later
  with the GCC Runtime Library Exception), https://gcc.gnu.org: in the image
  when `PORTMASTER=1` (provided by the toolchain).
- **DejaVu fonts** 2.37 (Bitstream Vera, Arev, and Public Domain; Buildroot's
  `legal-info` reports `unknown`), https://dejavu-fonts.github.io: installed
  when `PORTMASTER=1`.
- **Linux** 7.1.2 (GPL-2.0), https://kernel.org, with the patches in
  `buildroot/common/linux/patches`. The first is **ROCKNIX's** generic DSI
  panel driver (https://rocknix.org; release 20260901, commit `1ebff24`), as
  plastron carries it. Five are mainline's, taken back to 7.1.2 with their
  authors and sign-offs: two fixes to the USB gadget's NCM function (`0024`,
  `0025`), Rockchip's IOMMU fix (`0027`, by Simon Xue) and two to FunctionFS
  (`0034`, by Tyler Baker; `0035`, by Neill Kapron). Seven more are on their
  way there, from linux-power-supply's `for-next` branch: Chris Morgan's fixes
  to the RK817 battery gauge (`0060` to `0066`). Two for the same gauge are
  adapted from Jacob Cook's, each saying what xylem changed: `0067` from
  ROCKNIX's (`next` at `f03ec13520`) and `0068` from **BananaLinux's**
  (https://github.com/Bananalinux/BananaLinux, `4323ca9`, its
  `5-mainline-rockchip-009`). One is **Rockchip's**, by
  Elaine Zhang, adapted to 7.1.2 (`0047`: which of its clock chips have a
  November 31st; https://github.com/rockchip-linux/kernel, commit
  `36d3e741d94d`). The GPU node for
  Arm's Mali driver (`0023`) follows ROCKNIX's RK3566 patch for it, by Danil
  Zagoskin. Two are **ROCKNIX's** for the AW88166 speaker amplifiers, by
  Noxwell (https://github.com/ROCKNIX/distribution, `next` at `0f4806b59b`,
  `projects/ROCKNIX/devices/RK3566/patches/linux/`, its `0027` and `0031`),
  the second adapted to 7.1.2 as its header says (`0029`, `0030`). Seven
  bring in the RK356x's own video decoder: Christian Hewitt's and Daniel
  Golle's series for it, version 6, which isn't merged upstream yet (`0038`
  to `0042`; https://patchwork.kernel.org/series/1218195/), and two fixes to
  its driver that are in the media tree and not in 7.1.y, by Alex Kazinsky
  (`0043`) and Igor Velkov (`0044`). Two make the other decoder, Hantro's,
  survive damaged films: Arun Iyengar's series, version 7, which isn't merged
  upstream yet (`0055`, `0056`;
  https://patchwork.linuxtv.org/project/linux-media/list/?series=35773).
  Two bring in the RK356x's video encoder:
  Daniel Golle's RKVENC driver and its binding (`0048`, `0049`), from an RFC
  series that isn't merged upstream
  (https://patchwork.linuxtv.org/project/linux-media/list/?series=33967), in
  the newer version that OpenWrt carries (https://github.com/openwrt/openwrt,
  commit `5dfb7451eb`). One is **BananaLinux's**, by Dmitry Rezvanov (`0053`,
  the RK3568's deep sleep settings for Rockchip's firmware;
  https://github.com/Bananalinux/BananaLinux, pull request 429, merge
  `1ac959b`), changed as its header says. The rest are xylem's, each saying
  what it changes and why; two values in `0050` follow Rockchip's MPP
  (https://github.com/rockchip-linux/mpp, Apache-2.0). The kernel's
  config starts from ROCKNIX's (`buildroot/common/linux/linux.config.rocknix`).
- **U-Boot** v2025.10 (GPL-2.0-or-later), https://u-boot.org, with the
  patches in `buildroot/common/u-boot`. Some follow **plastron's**
  (Eric Reinsmidt's TortOS distro, https://github.com/ericreinsmidt/plastron);
  each of those says so.
- **Weston** 14.0.2 (MIT), Buildroot's, with four patches in
  `buildroot/common/patches/weston`: xylem's overlay layer and home output for
  the kiosk shell, xylem's fix for an output turned off and straight on again,
  and Weston merge request 2314 by KeremSoke
  (https://gitlab.freedesktop.org/wayland/weston/-/merge_requests/2314),
  taken back to 14.0.2.
- **PulseAudio** 17.0 (LGPL-2.1-or-later), Buildroot's, with one patch of
  xylem's in `buildroot/common/patches/pulseaudio`: an option for no A2DP sink
  endpoints.
- **BusyBox** 1.37.0 (GPL-2.0-only), Buildroot's, with one patch of xylem's in
  `buildroot/common/patches/busybox`: init waits at shutdown only until the
  processes are gone.
- **Mesa** 25.0.7 (MIT and others): its EGL, GLES and GBM headers and link
  libraries, built and not in the image. The recipe is **plastron's**
  `mesa3d-px2`.
- **Arm's Mali kernel driver** (`mali_kbase`, GPL-2.0), **ROCKNIX's** copy
  (https://github.com/rocknix/mali_kbase at `422e192`), with ROCKNIX's
  patch for lowercase interrupt names and two of xylem's
  (`buildroot/package/mali-kbase-xylem`).
- **Arm's Mali userspace driver** for the G52
  (`libmali-bifrost-g52-g29p1.so`, and 32-bit `libmali-bifrost-g52-g29p1-gles.so`
  when `LIB32=1`), Rockchip's build from JeffyCN/mirrors
  (https://github.com/JeffyCN/mirrors, `4233031`), under Arm's Mali end user
  licence agreement, whose text is in the image
  (`/usr/share/licenses/libmali`). Closed: fetched at build time and checked
  by SHA-256, never committed here, in the image as `/usr/lib/mali` (and
  `/usr/lib32/mali`) and nowhere else, and not covered by xylem's license. With
  it, the hook from the same tree (GPL-2.0-or-later, plus `armhf-shader-cache.c`
  for 32-bit) and the wrapper libraries, built as **ROCKNIX** builds them.
- **Arm's Vulkan WSI layer** (MIT), freedesktop's `mesa/vulkan-wsi-layer` at
  `56e7a91`, with three patches of Green Genes'
  (`buildroot/package/vulkan-wsi-layer-xylem`).
- **Box86** (MIT), https://github.com/ptitSeb/box86 at commit `0579f8b`:
  32-bit x86 Linux emulator in `/usr/bin/box86` when `LIB32=1`
  (`buildroot/package/box86-xylem`), licence in
  `/usr/share/licenses/box86/LICENSE`.
- **FFmpeg** 4.4.8 (LGPL-2.1+), https://ffmpeg.org (`buildroot/package/ffmpeg4-compat-xylem`):
  `libavcodec.so.58`, `libavformat.so.58`, `libavutil.so.56`,
  `libswresample.so.3` and `libswscale.so.5` when `PORTMASTER=1`.
- **libFLAC 8** (`libflac8_1.3.3-2+deb11u2_arm64.deb`, BSD-3-Clause), from
  Debian 11 (`buildroot/package/flac8-compat-xylem`): `/usr/lib/libFLAC.so.8`
  when `PORTMASTER=1`, licence in `/usr/share/licenses/libflac8/copyright`.
- **SDL2** (zlib), Buildroot's, with gl4es workarounds in
  `buildroot/common/patches-portmaster/sdl2` from PortMaster-mlp1 when
  `PORTMASTER=1` or `LIB32=1`.
- **ewdb** (Apache-2.0), https://github.com/BrandonKowalski/ewdb at commit
  `4b21922`: the ADB daemon, `/usr/sbin/ewdbd`, which runs only once ADB is
  turned on. Linked into it: Go's standard library and
  `golang.org/x/sys` (BSD-3-Clause), and `github.com/creack/pty` (MIT).
- **Realtek's Wi-Fi and Bluetooth firmware** from linux-firmware (rtw88's,
  and the rtl_bt files), under the terms linux-firmware carries them with.
- **Rockchip's rkbin**, https://github.com/rockchip-linux/rkbin, at commit
  `3e288fe814e059dd06833495f845cab04ac20a5c`, under the license that
  repository carries: closed binaries, fetched at build time and checked by
  SHA-256 (`scripts/build-bootloader.sh`), never committed as they are. The
  boot loader built from them is committed, in each board's `bootloader/`.

## The RG DS Plus

- **Its device tree** (`buildroot/board/rgdsplus/dts`) is ROCKNIX's
  `rk3568-anbernic-rg-ds-plus.dts` and `rk3568-anbernic-rg-ds.dtsi`
  (GPL-2.0-or-later or MIT), with xylem's changes. What it cuts in deep sleep
  follows BananaLinux's pull request 429, by Dmitry Rezvanov (MIT).
- **Awinic's speaker amplifier file** (`aw88166_acf.bin`, the tuning and DSP
  code for the speakers' two AW88166 amplifiers), as **ROCKNIX** ships it in
  https://github.com/ROCKNIX/extra-firmware (`RK3566/aw88166_acf.bin` at
  `8834a0c8`); the stock card's `aw883xx_acf.bin` byte for byte. License:
  none stated. Closed: fetched at build time and checked by SHA-256
  (`buildroot/package/aw88166-firmware-xylem`), never committed here, in the
  image as `/lib/firmware/aw88166_acf.bin`, and not covered by xylem's
  license.
- **Weston's kiosk shell for two panels**
  (`buildroot/package/weston-kiosk-two-panels-xylem`): Weston's own module
  (MIT) built a second time with Green Genes' two-panel patch, beside the
  stock one.
- **Its boot loader** (`buildroot/board/rgdsplus/bootloader`): `idbloader.img`
  holds rkbin's DDR init `rk3568_ddr_1056MHz_v1.26.bin` and U-Boot's SPL;
  `u-boot.itb` holds U-Boot and rkbin's `rk3568_bl31_v1.46.elf`. rkbin's
  `rk356x_spl_v1.14.bin` is fetched too, for recovery over USB; it is in no
  image.

## The Miniloong Pocket 1

- **Its device tree** (`buildroot/board/mlp1/dts`) is ROCKNIX's
  `rk3566-miniloong.dtsi` (from `rk3566-miniloong.dts` at `dbe4039d28`,
  GPL-2.0-or-later or MIT) and `rk3566-miniloong-pocket1.dts` with xylem's
  changes.
- **Its boot loader** (`buildroot/board/mlp1/bootloader`): `idbloader.img`
  holds Rockchip's closed DDR init `rk3566_ddr_1056MHz_v1.21.bin` (rkbin
  commit `f2f49cc9c4285164a158f63738866fd8cf135628`, checked by SHA-256) and
  Rockchip's closed SPL `rk356x_spl_v1.14.bin` (rkbin
  `3e288fe814e059dd06833495f845cab04ac20a5c`, checked by SHA-256), matching
  stock's first stage for units without an eMMC; `u-boot.itb` holds U-Boot
  and rkbin's `rk3568_bl31_v1.46.elf`.
- **The joypad driver** (`buildroot/package/rocknix-joypad-xylem`):
  **ROCKNIX's** `rocknix-joypad` (GPL-2.0+,
  https://github.com/ROCKNIX/rocknix-joypad, commit
  `ac1be0fa0c4e1f7feb9a900fc428d7ac6014029c`).
- **The RTL8723DS Bluetooth firmware**
  (`buildroot/package/rtl8723ds-bt-firmware-xylem`): `rtl8723ds_fw.bin` and
  `rtl8723ds_config.bin` from `christianhaitian/dArkOS` (commit
  `1dac9ef95e841b0b3027c8b8d81b6674905363ef`, originally from
  `armbian/firmware`), closed binary firmware checked by SHA-256 and not
  redistributed apart from the image (`REDISTRIBUTE = NO`).
