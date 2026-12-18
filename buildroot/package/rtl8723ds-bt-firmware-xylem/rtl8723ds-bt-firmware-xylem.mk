################################################################################
#
# rtl8723ds-bt-firmware-xylem
#
################################################################################

# The MLP1's Bluetooth firmware. linux-firmware has the RTL8723D's USB build
# only; mainline's btrtl asks for rtl_bt/rtl8723ds_fw.bin and its config (the
# UART's rate and flow control) and gives up without them. These are dArkOS's
# (9709a59, "obtained from armbian/firmware rtl_bt"), by URL at a commit, with
# their sha256 checked.
#
# Realtek's, no licence stated beside them, so they aren't redistributed apart
# from the image (legal-info leaves them out) and THIRD-PARTY.md says so.
RTL8723DS_BT_FIRMWARE_XYLEM_VERSION = 1dac9ef95e841b0b3027c8b8d81b6674905363ef
RTL8723DS_BT_FIRMWARE_XYLEM_SITE = https://raw.githubusercontent.com/christianhaitian/dArkOS/$(RTL8723DS_BT_FIRMWARE_XYLEM_VERSION)/firmware/rtl8723ds
RTL8723DS_BT_FIRMWARE_XYLEM_SOURCE = rtl8723ds_fw.bin
RTL8723DS_BT_FIRMWARE_XYLEM_EXTRA_DOWNLOADS = rtl8723ds_config.bin
RTL8723DS_BT_FIRMWARE_XYLEM_LICENSE = PROPRIETARY
RTL8723DS_BT_FIRMWARE_XYLEM_REDISTRIBUTE = NO

define RTL8723DS_BT_FIRMWARE_XYLEM_EXTRACT_CMDS
	cp $(RTL8723DS_BT_FIRMWARE_XYLEM_DL_DIR)/rtl8723ds_fw.bin \
		$(RTL8723DS_BT_FIRMWARE_XYLEM_DL_DIR)/rtl8723ds_config.bin $(@D)/
endef

define RTL8723DS_BT_FIRMWARE_XYLEM_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0644 $(@D)/rtl8723ds_fw.bin \
		$(TARGET_DIR)/lib/firmware/rtl_bt/rtl8723ds_fw.bin
	$(INSTALL) -D -m 0644 $(@D)/rtl8723ds_config.bin \
		$(TARGET_DIR)/lib/firmware/rtl_bt/rtl8723ds_config.bin
endef

$(eval $(generic-package))
