################################################################################
#
# xylem-tools: xylem's small programs, and the init scripts that go with them
#
################################################################################

XYLEM_TOOLS_VERSION = 1.0
XYLEM_TOOLS_SITE = $(BR2_EXTERNAL_XYLEM_PATH)/package/xylem-tools/src
XYLEM_TOOLS_SITE_METHOD = local
XYLEM_TOOLS_LICENSE = GPL-3.0+
XYLEM_TOOLS_LICENSE_FILES = LICENSE

define XYLEM_TOOLS_COPY_LICENSE
	mkdir -p $(@D)
	cp -f $(BR2_EXTERNAL_XYLEM_PATH)/../LICENSE $(@D)/LICENSE
endef
XYLEM_TOOLS_POST_RSYNC_HOOKS += XYLEM_TOOLS_COPY_LICENSE
XYLEM_TOOLS_PRE_LEGAL_INFO_HOOKS += XYLEM_TOOLS_COPY_LICENSE

XYLEM_TOOLS_PROGRAMS = xylem-mark xylem-frame xylem-screen xylem-key xylem-kmsgrab xylem-poweron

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
	$(INSTALL) -D -m 0755 $(@D)/xylem-gpu $(TARGET_DIR)/usr/bin/xylem-gpu
	$(INSTALL) -D -m 0755 $(@D)/xylem-weston $(TARGET_DIR)/usr/bin/xylem-weston
	# Stock LoongOS's name and arguments, which a frontend's screen capture
	# calls (xylem-kmsgrab answers as stock's when called kmsgrab)
	ln -sf xylem-kmsgrab $(TARGET_DIR)/usr/bin/kmsgrab
endef

$(eval $(generic-package))
