################################################################################
#
# aw88166-firmware-xylem: the RG DS Plus speakers' amplifier file
#
################################################################################

# Awinic's aw88166_acf.bin, the way ROCKNIX ships it: RK3566/aw88166_acf.bin
# from ROCKNIX/extra-firmware, at the commit ROCKNIX's own extra-firmware
# package pins, by URL, with its sha256 checked (aw88166-firmware-xylem.hash).
# It is the stock card's /lib/firmware/aw883xx_acf.bin byte for byte (git
# blob 3c73fb64), added to extra-firmware by Noxwell on 2026-09-13. Fetched
# at build time and never committed here (R4). From Green Genes'
# aw88166-firmware-gg.
#
# Mainline's aw88166 driver asks for aw88166_acf.bin and gives up without
# it. Here snd-soc-aw88166 is built as a module and loaded in the background
# by S50pulseaudio (/etc/xylem/sound-modules) once the root is mounted, when
# this file is already reachable; common/linux/patches/0029 also keeps the
# driver from stalling boot or failing registration if probed before it is,
# retrying from a work item instead.
#
# Awinic's tuning and DSP code for these speakers, with no licence stated, so
# it isn't redistributed apart from the image (legal-info leaves it out) and
# THIRD-PARTY.md says so.
AW88166_FIRMWARE_XYLEM_VERSION = 8834a0c80f5b24fee5ed9e18c1560dc48a6f1bd9
AW88166_FIRMWARE_XYLEM_SITE = https://raw.githubusercontent.com/ROCKNIX/extra-firmware/$(AW88166_FIRMWARE_XYLEM_VERSION)/RK3566
AW88166_FIRMWARE_XYLEM_SOURCE = aw88166_acf.bin
AW88166_FIRMWARE_XYLEM_LICENSE = PROPRIETARY
AW88166_FIRMWARE_XYLEM_REDISTRIBUTE = NO

define AW88166_FIRMWARE_XYLEM_EXTRACT_CMDS
	cp $(AW88166_FIRMWARE_XYLEM_DL_DIR)/$(AW88166_FIRMWARE_XYLEM_SOURCE) $(@D)/
endef

define AW88166_FIRMWARE_XYLEM_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0644 $(@D)/$(AW88166_FIRMWARE_XYLEM_SOURCE) \
		$(TARGET_DIR)/lib/firmware/aw88166_acf.bin
endef

$(eval $(generic-package))
