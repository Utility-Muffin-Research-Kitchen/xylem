# U-Boot boot script for the RG DS Plus. U-Boot's boot command runs it from the
# FAT boot partition. It loads the kernel and the device tree from that same
# partition and boots.
#
# No serial console: nothing is wired to the debug UART, and the kernel has no
# serial driver (linux-rgdsplus.config). Kernel messages go to the VT, which no
# one sees, and to pstore, which keeps them across a reset; loglevel=7 so a
# crash log has everything. The root partition is found by PARTUUID, so it
# doesn't matter whether the card comes up as mmcblk0 or mmcblk1.
#
# Test boots: a new kernel goes on the partition as /Image.try (and its device
# tree as /try.dtb, if it has its own). The first boot that finds it writes
# /tried, then boots it with xylem.try=1. If that boot is good, it's confirmed
# by renaming it to /Image and removing /tried; if it isn't, the next reset
# finds /tried and boots /Image as before. So a kernel that doesn't come up
# costs a press of reset, not a trip to the card reader. (local/xupdate try
# and xupdate confirm do the Linux side.)
#
# Keep the commands plain: one-line ifs, no nesting, and no apostrophes outside
# comments. U-Boot's old shell took one inside a quoted echo as a quote, gave
# up on the script before it booted anything, and the card had to come out.
#
# The quicker power button (the RK817 powering on after 100 ms instead of
# 500) is set by Linux's RK817 driver now, patches/linux/0007: here it was an
# I2C write, 12 ms of every boot.
#
# Development: xmark (u-boot/0010) adds bootstage marks between the steps,
# read back from Linux in /proc/device-tree/bootstage
setenv kernel /Image
setenv dtb /rk3568-anbernic-rg-ds-plus.dtb
setenv try 0
if test -e ${devtype} ${devnum}:${distro_bootpart} /Image.try && test ! -e ${devtype} ${devnum}:${distro_bootpart} /tried; then setenv try 1; fi
if test ${try} = 1; then fatwrite ${devtype} ${devnum}:${distro_bootpart} ${scriptaddr} /tried 1; setenv kernel /Image.try; fi
if test ${try} = 1 && test -e ${devtype} ${devnum}:${distro_bootpart} /try.dtb; then setenv dtb /try.dtb; fi
# The CPU at full PLL speed for the rest of U-Boot, which unpacks the kernel.
# U-Boot sets the CPU PLL to 816 MHz but leaves the core divider at 2, so the
# CPU ran at 408 MHz (read back from the CPU clock registers). 816 MHz needs
# 850 mV by the RK3568's operating points, the same as 408, and vdd_cpu is at
# 850 mV here, so the divider goes to 1: CRU_CLKSEL_CON02 SCLK_CORE_SRC_DIV,
# bits 4:0, write-masked.
xmark x:try_checks
# Development: timer5, started by the mainline SPL (u-boot/0021) and left
# running by BL31, read right after the mark above, as xylem.t5=: the time
# from the start of the SPL, across the counter restart in BL31. With the
# old APLL readout on the command line as well, the script stopped at the
# setenv bootargs line (cause not found), so that readout went.
setexpr.l t5 *0xfe5f00a8
mw.l 0xfdd20108 0x001f0000
setenv kloaded 0
if load ${devtype} ${devnum}:${distro_bootpart} ${kernel_addr_r} ${kernel}; then setenv kloaded 1; fi
setenv kload ${load_ms}
xmark x:kernel_loaded
# panic=1: a kernel panic reboots after a second; ramoops keeps its log for
# the next boot (/sys/fs/pstore). init=: the boot screen runs as init, then
# becomes busybox's init (package/xylem-splash). driver_async_probe=*: every
# driver that allows it probes in the background, on all four cores, instead
# of one after the other on one ahead of the root mount (the PMIC's 55 ms on
# I2C held the SD card's driver back, the sound card took 9 ms): init 46 ms
# sooner. It started with the Goodix touch controller alone, whose reset
# sequence sleeps about 90 ms.
setenv bootargs "root=PARTUUID=b921b045-1df0-41c3-af44-4c6f280d3fae rootwait rw rootfstype=ext4 console=tty1 loglevel=7 panic=1 init=/usr/bin/xylem-splash driver_async_probe=* xylem.try=${try} xylem.script=${script} xylem.mmc=${mmc_mode},${mmc_clock},${mmc_width} xylem.kload=${kload} xylem.tune=${mmc_tune} xylem.oploops=${op_loops} xylem.v18=${mmc_v18} xylem.cycled=${cycled} xylem.opresp=${op_resp} xylem.t5=${t5}"
setenv dloaded 0
if load ${devtype} ${devnum}:${distro_bootpart} ${fdt_addr_r} ${dtb}; then setenv dloaded 1; fi
xmark x:dtb_loaded
test ${kloaded} = 1 && test ${dloaded} = 1 && booti ${kernel_addr_r} - ${fdt_addr_r}
