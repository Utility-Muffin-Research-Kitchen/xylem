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
PORTMASTER_FLOOR_XYLEM_LICENSE_FILES = LICENSE

define PORTMASTER_FLOOR_XYLEM_COPY_LICENSE
	mkdir -p $(@D)
	cp -f $(BR2_EXTERNAL_XYLEM_PATH)/../LICENSE $(@D)/LICENSE
endef
PORTMASTER_FLOOR_XYLEM_POST_RSYNC_HOOKS += PORTMASTER_FLOOR_XYLEM_COPY_LICENSE
PORTMASTER_FLOOR_XYLEM_PRE_LEGAL_INFO_HOOKS += PORTMASTER_FLOOR_XYLEM_COPY_LICENSE

define PORTMASTER_FLOOR_XYLEM_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/pm-floor $(TARGET_DIR)/usr/bin/pm-floor
	$(INSTALL) -D -m 0755 $(@D)/systemctl $(TARGET_DIR)/usr/bin/systemctl
	$(INSTALL) -D -m 0755 $(@D)/retroarch $(TARGET_DIR)/usr/bin/retroarch
	$(INSTALL) -D -m 0644 $(@D)/profile.sh $(TARGET_DIR)/etc/profile.d/portmaster-floor.sh
	$(INSTALL) -D -m 0644 $(@D)/env $(TARGET_DIR)/usr/share/portmaster-floor/env
	mkdir -p $(TARGET_DIR)/roms/ports $(TARGET_DIR)/opt/tools
endef

$(eval $(generic-package))
