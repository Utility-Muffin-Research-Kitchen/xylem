################################################################################
#
# rocknix-joypad-xylem
#
################################################################################

# ROCKNIX's packages/linux-drivers/rocknix-joypad: ROCKNIX/rocknix-joypad at
# the commit ROCKNIX pins, no patches. Upstream's Makefile builds only
# rocknix-joypad.ko when DEVICE is unset; the MLP1's node binds it.
ROCKNIX_JOYPAD_XYLEM_VERSION = ac1be0fa0c4e1f7feb9a900fc428d7ac6014029c
ROCKNIX_JOYPAD_XYLEM_SITE = $(call github,ROCKNIX,rocknix-joypad,$(ROCKNIX_JOYPAD_XYLEM_VERSION))
ROCKNIX_JOYPAD_XYLEM_LICENSE = GPL-2.0+
ROCKNIX_JOYPAD_XYLEM_LICENSE_FILES = rocknix-joypad.c

$(eval $(kernel-module))
$(eval $(generic-package))
