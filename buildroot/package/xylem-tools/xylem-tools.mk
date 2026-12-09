################################################################################
#
# xylem-tools: xylem's small programs, and the init scripts that go with them
#
################################################################################

XYLEM_TOOLS_VERSION = 1.0
XYLEM_TOOLS_SITE = $(BR2_EXTERNAL_XYLEM_PATH)/package/xylem-tools/src
XYLEM_TOOLS_SITE_METHOD = local
XYLEM_TOOLS_LICENSE = GPL-3.0+

XYLEM_TOOLS_PROGRAMS = xylem-mark xylem-frame xylem-screen xylem-key

define XYLEM_TOOLS_BUILD_CMDS
	$(foreach p,$(XYLEM_TOOLS_PROGRAMS),
		$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -O2 -Wall \
			-o $(@D)/$(p) $(@D)/$(p).c
	)
endef

define XYLEM_TOOLS_INSTALL_TARGET_CMDS
	$(foreach p,$(XYLEM_TOOLS_PROGRAMS),
		$(INSTALL) -D -m 0755 $(@D)/$(p) $(TARGET_DIR)/usr/bin/$(p)
	)
	$(INSTALL) -D -m 0755 $(@D)/S98rcsdone $(TARGET_DIR)/etc/init.d/S98rcsdone
endef

$(eval $(generic-package))
