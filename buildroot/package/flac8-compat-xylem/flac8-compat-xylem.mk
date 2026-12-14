################################################################################
#
# flac8-compat-xylem
#
################################################################################

# Debian's binary, by the sha256 PortMaster-mlp1 pins
# (locks/aarch64-compat-libs.lock.json)
FLAC8_COMPAT_XYLEM_VERSION = 1.3.3-2+deb11u2
FLAC8_COMPAT_XYLEM_SOURCE = libflac8_$(FLAC8_COMPAT_XYLEM_VERSION)_arm64.deb
FLAC8_COMPAT_XYLEM_SITE = http://archive.debian.org/debian/pool/main/f/flac
FLAC8_COMPAT_XYLEM_LICENSE = BSD-3-Clause
FLAC8_COMPAT_XYLEM_LICENSE_FILES = usr/share/doc/libflac8/copyright
FLAC8_COMPAT_XYLEM_DEPENDENCIES = libogg

define FLAC8_COMPAT_XYLEM_EXTRACT_CMDS
	cd $(@D) && ar x $(FLAC8_COMPAT_XYLEM_DL_DIR)/$(FLAC8_COMPAT_XYLEM_SOURCE) && tar -xf data.tar.*
endef

define FLAC8_COMPAT_XYLEM_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/usr/lib/aarch64-linux-gnu/libFLAC.so.8 $(TARGET_DIR)/usr/lib/libFLAC.so.8
	$(INSTALL) -D -m 0644 $(@D)/usr/share/doc/libflac8/copyright $(TARGET_DIR)/usr/share/licenses/libflac8/copyright
endef

$(eval $(generic-package))
