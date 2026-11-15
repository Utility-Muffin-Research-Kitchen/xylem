################################################################################
#
# xylem-splash: the boot screen, with how long the boot took
#
################################################################################

XYLEM_SPLASH_VERSION = 1.0
XYLEM_SPLASH_SITE = $(BR2_EXTERNAL_XYLEM_PATH)/package/xylem-splash/src
XYLEM_SPLASH_SITE_METHOD = local
XYLEM_SPLASH_LICENSE = GPL-3.0+

define XYLEM_SPLASH_BUILD_CMDS
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -O2 -Wall -Wextra \
		-o $(@D)/xylem-splash $(@D)/xylem-splash.c
endef

define XYLEM_SPLASH_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/xylem-splash $(TARGET_DIR)/usr/bin/xylem-splash
endef

$(eval $(generic-package))
