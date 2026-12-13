################################################################################
#
# portmaster-floor-xylem
#
################################################################################

# Built from the tree (src/), as xylem-tools
PORTMASTER_FLOOR_XYLEM_VERSION = 1
PORTMASTER_FLOOR_XYLEM_SITE = $(BR2_EXTERNAL_XYLEM_PATH)/package/portmaster-floor-xylem/src
PORTMASTER_FLOOR_XYLEM_SITE_METHOD = local
PORTMASTER_FLOOR_XYLEM_LICENSE = GPL-3.0+

define PORTMASTER_FLOOR_XYLEM_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/pm-floor $(TARGET_DIR)/usr/bin/pm-floor
	$(INSTALL) -D -m 0755 $(@D)/systemctl $(TARGET_DIR)/usr/bin/systemctl
	$(INSTALL) -D -m 0755 $(@D)/retroarch $(TARGET_DIR)/usr/bin/retroarch
	$(INSTALL) -D -m 0755 $(@D)/S15devfd $(TARGET_DIR)/etc/init.d/S15devfd
	$(INSTALL) -D -m 0644 $(@D)/profile.sh $(TARGET_DIR)/etc/profile.d/portmaster-floor.sh
	$(INSTALL) -D -m 0644 $(@D)/env $(TARGET_DIR)/usr/share/portmaster-floor/env
	mkdir -p $(TARGET_DIR)/roms/ports $(TARGET_DIR)/opt/tools
endef

$(eval $(generic-package))
