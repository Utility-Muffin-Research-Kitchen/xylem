################################################################################
#
# ewdb-xylem
#
################################################################################

# main on 2026-12-20, with the changes the cable network needs (upstream's
# pull request 2). Upstream has no version tags: its one tag, ci-builds,
# moves with every push.
EWDB_XYLEM_VERSION = ac38e29634d40a32fbd25dd09eb7ec9a9515439f
EWDB_XYLEM_SITE = $(call github,BrandonKowalski,ewdb,$(EWDB_XYLEM_VERSION))
EWDB_XYLEM_LICENSE = Apache-2.0
EWDB_XYLEM_LICENSE_FILES = LICENSE NOTICE
EWDB_XYLEM_GOMOD = ewdb
EWDB_XYLEM_BUILD_TARGETS = cmd/ewdbd
EWDB_XYLEM_LDFLAGS = -s -w
# Static, as upstream builds it
EWDB_XYLEM_GO_ENV = CGO_ENABLED=0

define EWDB_XYLEM_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/bin/ewdbd $(TARGET_DIR)/usr/sbin/ewdbd
endef

$(eval $(golang-package))
