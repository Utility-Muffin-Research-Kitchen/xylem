################################################################################
#
# mlp1-poweron-led-xylem: charger plug-in LED hook for the Miniloong Pocket 1
#
################################################################################

MLP1_POWERON_LED_XYLEM_VERSION = 1.0
MLP1_POWERON_LED_XYLEM_SITE = $(BR2_EXTERNAL_XYLEM_PATH)/package/mlp1-poweron-led-xylem/src
MLP1_POWERON_LED_XYLEM_SITE_METHOD = local
MLP1_POWERON_LED_XYLEM_LICENSE = GPL-3.0+
MLP1_POWERON_LED_XYLEM_LICENSE_FILES = LICENSE

define MLP1_POWERON_LED_XYLEM_COPY_LICENSE
	mkdir -p $(@D)
	cp -f $(BR2_EXTERNAL_XYLEM_PATH)/../LICENSE $(@D)/LICENSE
endef
MLP1_POWERON_LED_XYLEM_POST_RSYNC_HOOKS += MLP1_POWERON_LED_XYLEM_COPY_LICENSE
MLP1_POWERON_LED_XYLEM_PRE_LEGAL_INFO_HOOKS += MLP1_POWERON_LED_XYLEM_COPY_LICENSE

define MLP1_POWERON_LED_XYLEM_BUILD_CMDS
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -O2 -Wall -Wextra \
		-o $(@D)/poweron-led $(@D)/poweron-led.c
endef

define MLP1_POWERON_LED_XYLEM_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/poweron-led $(TARGET_DIR)/usr/libexec/xylem/poweron-led
endef

$(eval $(generic-package))
