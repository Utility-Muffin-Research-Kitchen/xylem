################################################################################
#
# xylem-outputs: xylem's Weston module, the panel's colour temperature and a TV
#
################################################################################

XYLEM_OUTPUTS_VERSION = 1.0
XYLEM_OUTPUTS_SITE = $(BR2_EXTERNAL_XYLEM_PATH)/package/xylem-outputs/src
XYLEM_OUTPUTS_SITE_METHOD = local
XYLEM_OUTPUTS_LICENSE = GPL-3.0+
XYLEM_OUTPUTS_LICENSE_FILES = LICENSE
XYLEM_OUTPUTS_DEPENDENCIES = weston host-pkgconf

define XYLEM_OUTPUTS_COPY_LICENSE
	mkdir -p $(@D)
	cp -f $(BR2_EXTERNAL_XYLEM_PATH)/../LICENSE $(@D)/LICENSE
endef
XYLEM_OUTPUTS_POST_RSYNC_HOOKS += XYLEM_OUTPUTS_COPY_LICENSE
XYLEM_OUTPUTS_PRE_LEGAL_INFO_HOOKS += XYLEM_OUTPUTS_COPY_LICENSE

# Weston loads it from its module folder, by the name weston.ini gives
define XYLEM_OUTPUTS_BUILD_CMDS
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -O2 -Wall -fPIC -shared \
		$$($(PKG_CONFIG_HOST_BINARY) --cflags libweston-14 wayland-server) \
		-o $(@D)/xylem-outputs.so $(@D)/xylem-outputs.c \
		$$($(PKG_CONFIG_HOST_BINARY) --libs libweston-14 wayland-server) -lm
endef

define XYLEM_OUTPUTS_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/xylem-outputs.so \
		$(TARGET_DIR)/usr/lib/weston/xylem-outputs.so
endef

$(eval $(generic-package))
