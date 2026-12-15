################################################################################
#
# xylem-splash: the boot screen, with how long the boot took
#
################################################################################

XYLEM_SPLASH_VERSION = 1.0
XYLEM_SPLASH_SITE = $(BR2_EXTERNAL_XYLEM_PATH)/package/xylem-splash/src
XYLEM_SPLASH_SITE_METHOD = local
XYLEM_SPLASH_LICENSE = GPL-3.0+
XYLEM_SPLASH_LICENSE_FILES = LICENSE

define XYLEM_SPLASH_COPY_LICENSE
	mkdir -p $(@D)
	cp -f $(BR2_EXTERNAL_XYLEM_PATH)/../LICENSE $(@D)/LICENSE
endef
XYLEM_SPLASH_POST_RSYNC_HOOKS += XYLEM_SPLASH_COPY_LICENSE
XYLEM_SPLASH_PRE_LEGAL_INFO_HOOKS += XYLEM_SPLASH_COPY_LICENSE
# Not the splash's own: a board's post-image.sh (board/rgdsplus's) compresses the kernel
# with the host's lz4, and Buildroot has no option to build host-lz4 on its
# own (a BR2_PACKAGE_HOST_LZ4 line in the config was silently ignored, so
# a fresh build failed in post-image). This package is always built.
XYLEM_SPLASH_DEPENDENCIES = host-lz4

define XYLEM_SPLASH_BUILD_CMDS
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -O2 -Wall -Wextra \
		-o $(@D)/xylem-splash $(@D)/xylem-splash.c
endef

define XYLEM_SPLASH_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/xylem-splash $(TARGET_DIR)/usr/bin/xylem-splash
endef

$(eval $(generic-package))
