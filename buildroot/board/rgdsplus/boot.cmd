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
# A quicker power button: the RK817 powers on after the button has been held
# for 500 ms (its OTP default) or 100 ms, set by bit 7 of PMIC_PWRON_KEY
# (0xF7; RK817 datasheet; the RK809 ships at 100 ms). It takes effect from the
# next power-on and very likely lasts while the battery is connected; setting
# it every boot puts it back after a battery disconnect. The register read
# 0x06 on this unit (the datasheet defaults: 6 s long-press power-off, 1 s
# long-press interrupt, 20 ms debounce), so 0x86 changes only bit 7. A plain
# write: an earlier read-modify-write used setexpr with a pipe character,
# which U-Boot's old shell won't parse, and the card had to come out again.
i2c dev 0
i2c mw 0x20 0xf7 0x86
setenv kernel /Image
setenv dtb /rk3568-anbernic-rg-ds-plus.dtb
setenv try 0
if test -e ${devtype} ${devnum}:${distro_bootpart} /Image.try && test ! -e ${devtype} ${devnum}:${distro_bootpart} /tried; then setenv try 1; fi
if test ${try} = 1; then fatwrite ${devtype} ${devnum}:${distro_bootpart} ${scriptaddr} /tried 1; setenv kernel /Image.try; fi
if test ${try} = 1 && test -e ${devtype} ${devnum}:${distro_bootpart} /try.dtb; then setenv dtb /try.dtb; fi
setenv kloaded 0
if load ${devtype} ${devnum}:${distro_bootpart} ${kernel_addr_r} ${kernel}; then setenv kloaded 1; fi
setenv kload ${load_ms}
setenv bootargs "root=PARTUUID=b921b045-1df0-41c3-af44-4c6f280d3fae rootwait rw rootfstype=ext4 console=tty1 loglevel=7 panic=0 xylem.try=${try} xylem.script=${script} xylem.mmc=${mmc_mode},${mmc_clock},${mmc_width} xylem.kload=${kload}"
test ${kloaded} = 1 && load ${devtype} ${devnum}:${distro_bootpart} ${fdt_addr_r} ${dtb} && mw.l 0xfdd60004 0x00300000 && booti ${kernel_addr_r} - ${fdt_addr_r}
