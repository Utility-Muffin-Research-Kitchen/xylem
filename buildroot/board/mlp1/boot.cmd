# U-Boot boot script for the Miniloong Pocket 1. U-Boot's boot command
# (u-boot/mlp1.config) runs it from the card's FAT boot partition. It loads the
# kernel and the device tree from that same partition and boots.
#
# No serial console: nothing is wired to the debug UART, and kernel messages go
# to the VT and pstore (ramoops), with loglevel=7 so a crash log has
# everything. The root partition is found by PARTUUID, so it doesn't matter
# whether the card comes up as mmcblk0 or mmcblk1.
#
# Test boots: a new kernel goes on the partition as /Image.try (and its device
# tree as /try.dtb, if it has its own). The first boot that finds it writes
# /tried, then boots it with xylem.try=1.
#
# The boot flag: a word of RAM at 0x30040000, reserved in the device tree
# beside ramoops so it survives a reset. This script writes a mark there just
# before it starts the kernel, and Linux clears it once the boot is through
# (/etc/init.d/S99bootdone). If the mark is still there, the last boot never
# got that far, so this script clears it and leaves the boot to
# /boot.good.scr, which U-Boot runs next; the command line then says
# xylem.last=unfinished. armed: the mark was set by this same U-Boot run.
#
# Root A is the root partition the image has (rootfs), its kernel and device
# tree at /; root B is added by /etc/init.d/storage on the first boot
# (rootfs_b), its kernel and device tree under /b/. /slot-b marks root B as
# the confirmed slot; /try-X asks for one trial of slot X, which goes ahead
# only when this script writes /tried-X first. Only in the main run of a
# boot (run_main): a boot after one that died takes the confirmed slot.
#
# video=HDMI-A-1:d keeps the HDMI connector off through the boot: a TV would
# cost an EDID read and a mode set before the panel comes on, and /dev/fb0
# would take the size of the larger of the two instead of the panel's.
#
# Keep the commands plain: one-line ifs, no nesting, and no apostrophes
# outside comments.
setexpr.l bootflag *0x30040000
setenv run_main 1
if test "${bootflag}" = 58594c42 && test "${armed}" != 1; then mw.l 0x30040000 0; setenv lastboot unfinished; setenv run_main 0; fi
setenv slot a
if test -e ${devtype} ${devnum}:${distro_bootpart} /slot-b; then setenv slot b; fi
setenv trial 0
if test ${run_main} = 1 && test -e ${devtype} ${devnum}:${distro_bootpart} /try-a && test ! -e ${devtype} ${devnum}:${distro_bootpart} /tried-a; then setenv trial a; fi
if test ${run_main} = 1 && test -e ${devtype} ${devnum}:${distro_bootpart} /try-b && test ! -e ${devtype} ${devnum}:${distro_bootpart} /tried-b; then setenv trial b; fi
if test ${trial} != 0; then fatwrite ${devtype} ${devnum}:${distro_bootpart} ${scriptaddr} /tried-${trial} 1; fi
setenv took 0
if test ${trial} != 0 && test -e ${devtype} ${devnum}:${distro_bootpart} /tried-${trial}; then setenv took 1; fi
if test ${took} = 1; then setenv slot ${trial}; fi
setenv sdir /
if test ${slot} = b; then setenv sdir /b/; fi
setenv rootuuid 5225f40a-caad-4e65-a0dd-ff5b80565d90
if test ${slot} = b; then setenv rootuuid d1a638c0-13cc-57e7-bd9c-35d7ee3fd1e0; fi
setenv kernel ${sdir}Image
setenv dtb ${sdir}rk3566-miniloong-pocket1.dtb
# The lab kernel trial (scripts/push.sh): only in root A, and not during a slot trial
setenv try 0
if test ${run_main} = 1 && test ${took} = 0 && test ${slot} = a && test -e ${devtype} ${devnum}:${distro_bootpart} /Image.try && test ! -e ${devtype} ${devnum}:${distro_bootpart} /tried; then setenv try 1; fi
if test ${try} = 1; then fatwrite ${devtype} ${devnum}:${distro_bootpart} ${scriptaddr} /tried 1; setenv kernel /Image.try; fi
if test ${try} = 1 && test -e ${devtype} ${devnum}:${distro_bootpart} /try.dtb; then setenv dtb /try.dtb; fi
# The CPU clock U-Boot ran at, from the CRU (APLL_CON0, APLL_CON1,
# CLKSEL_CON2), for the kernel command line as xylem.cru= (816 MHz, not
# halved, is 2044,1441,0).
setexpr.l cru0 *0xfdd20000
setexpr.l cru1 *0xfdd20004
setexpr.l cru2 *0xfdd20108
setenv kloaded 0
if test ${run_main} = 1 && load ${devtype} ${devnum}:${distro_bootpart} ${kernel_addr_r} ${kernel}; then setenv kloaded 1; fi
setenv kload ${load_ms}
xmark x:kernel_loaded
setenv bootargs "root=PARTUUID=${rootuuid} rootwait ro rootfstype=ext4 console=tty1 loglevel=7 panic=1 init=/usr/bin/xylem-poweron driver_async_probe=* video=HDMI-A-1:d xylem.slot=${slot} xylem.chain=mainline xylem.try=${try} xylem.script=${script} xylem.mmc=${mmc_mode},${mmc_clock},${mmc_width} xylem.kload=${kload} xylem.tune=${mmc_tune} xylem.oploops=${op_loops} xylem.v18=${mmc_v18} xylem.cycled=${cycled} xylem.opresp=${op_resp} xylem.cru=${cru0},${cru1},${cru2} xylem.last=${lastboot}"
setenv dloaded 0
if test ${run_main} = 1 && load ${devtype} ${devnum}:${distro_bootpart} ${fdt_addr_r} ${dtb}; then setenv dloaded 1; fi
xmark x:dtb_loaded
setenv go 0
if test ${kloaded} = 1 && test ${dloaded} = 1; then setenv go 1; fi
if test ${go} = 1; then mw.l 0x30040000 0x58594c42; setenv armed 1; fi
test ${go} = 1 && booti ${kernel_addr_r} - ${fdt_addr_r}
