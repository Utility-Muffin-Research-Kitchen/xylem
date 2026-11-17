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
# Bring-up LED markers (no serial console yet). U-Boot's preboot and bootcmd
# set the earlier ones (bootcmd leaves the top amber, bottom on, once the card
# answers). Here: script started = top LED red, bottom still on; about to start
# Linux = top red, bottom off. The kernel's LED drivers then turn the top green
# and leave the bottom off. panic=0 keeps a kernel panic from rebooting, so the
# LEDs stay at the stage it died in.
mw.l 0xfdd60004 0x00100000
mw.l 0xfe760000 0x40004000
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
# CPU ran at 408 MHz (read back with the registers below). 816 MHz needs
# 850 mV by the RK3568's operating points, the same as 408, and vdd_cpu is at
# 850 mV here, so the divider goes to 1: CRU_CLKSEL_CON02 SCLK_CORE_SRC_DIV,
# bits 4:0, write-masked.
xmark x:try_checks
mw.l 0xfdd20108 0x001f0000
#
# Development: the CPU PLL (APLL_CON0/1), the CRU mode register and the CPU
# clock select/divider registers, on the kernel command line as xylem.apll=,
# to see what clock U-Boot runs the CPU at
setexpr.l apll0 *0xfdd20000
setexpr.l apll1 *0xfdd20004
setexpr.l crumode *0xfdd200c0
setexpr.l clksel0 *0xfdd20100
setexpr.l clksel2 *0xfdd20108
setenv kloaded 0
if load ${devtype} ${devnum}:${distro_bootpart} ${kernel_addr_r} ${kernel}; then setenv kloaded 1; fi
setenv kload ${load_ms}
xmark x:kernel_loaded
# driver_async_probe: the Goodix touch controller probes in the background.
# Its reset sequence sleeps about 90 ms, and the I2C drivers probe one after
# the other ahead of the root mount.
setenv bootargs "root=PARTUUID=b921b045-1df0-41c3-af44-4c6f280d3fae rootwait rw rootfstype=ext4 console=tty1 loglevel=7 panic=0 driver_async_probe=Goodix-TS xylem.try=${try} xylem.script=${script} xylem.mmc=${mmc_mode},${mmc_clock},${mmc_width} xylem.kload=${kload} xylem.tune=${mmc_tune} xylem.oploops=${op_loops} xylem.v18=${mmc_v18} xylem.cycled=${cycled} xylem.opresp=${op_resp} xylem.apll=${apll0},${apll1},${crumode},${clksel0},${clksel2}"
setenv dloaded 0
if load ${devtype} ${devnum}:${distro_bootpart} ${fdt_addr_r} ${dtb}; then setenv dloaded 1; fi
xmark x:dtb_loaded
test ${kloaded} = 1 && test ${dloaded} = 1 && mw.l 0xfdd60004 0x00300000 && booti ${kernel_addr_r} - ${fdt_addr_r}
