# U-Boot boot script for the RG DS Plus. U-Boot's distro boot finds this as
# boot.scr on the FAT boot partition and runs it. It loads the kernel and the
# device tree from that same partition and boots.
#
# console=ttyS2,1500000 is kept for when the debug UART is wired; nothing is on
# the other end yet. loglevel=7 and earlycon make a first boot as loud as
# possible on that line. The root partition is found by PARTUUID, so it doesn't
# matter whether the card comes up as mmcblk0 or mmcblk1.
#
# Bring-up LED markers (no serial console yet). U-Boot's preboot and bootcmd
# set the earlier ones (bootcmd leaves the top amber, bottom on, once the card
# answers). Here: script started = top LED red, bottom still on; about to start
# Linux = top red, bottom off. The kernel's LED drivers then turn the top green
# and leave the bottom off. panic=0 keeps a kernel panic from rebooting, so the
# LEDs stay at the stage it died in.
mw.l 0xfdd60004 0x00100000
mw.l 0xfe760000 0x40004000
setenv bootargs "root=PARTUUID=b921b045-1df0-41c3-af44-4c6f280d3fae rootwait rw rootfstype=ext4 earlycon console=ttyS2,1500000 console=tty1 loglevel=7 panic=0"
load ${devtype} ${devnum}:${distro_bootpart} ${kernel_addr_r} /Image && load ${devtype} ${devnum}:${distro_bootpart} ${fdt_addr_r} /rk3568-anbernic-rg-ds-plus.dtb && mw.l 0xfdd60004 0x00300000 && booti ${kernel_addr_r} - ${fdt_addr_r}
