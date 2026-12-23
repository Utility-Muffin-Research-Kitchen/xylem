################################################################################
#
# weston-kiosk-two-panels-xylem: Weston's kiosk shell for a board with two
# panels, as a second module beside the stock one
#
################################################################################

# From Green Genes' weston-kiosk-two-panels-gg. scripts/build.sh cleans the
# package before every build, as it does all of ours built from the tree, so
# the module is always built against the Weston the image has.
WESTON_KIOSK_TWO_PANELS_XYLEM_VERSION = 1.0
WESTON_KIOSK_TWO_PANELS_XYLEM_SITE = $(BR2_EXTERNAL_XYLEM_PATH)/package/weston-kiosk-two-panels-xylem/src
WESTON_KIOSK_TWO_PANELS_XYLEM_SITE_METHOD = local
WESTON_KIOSK_TWO_PANELS_XYLEM_LICENSE = MIT
WESTON_KIOSK_TWO_PANELS_XYLEM_LICENSE_FILES = COPYING
WESTON_KIOSK_TWO_PANELS_XYLEM_DEPENDENCIES = weston host-patchelf

# Weston's source and build tree as its package left them (patched and
# configured), copied, so that this is the same Weston with one patch more.
# Only the kiosk shell's module is asked for; ninja builds what it links to
# again too, where the toolchain's headers are newer than Weston's objects.
define WESTON_KIOSK_TWO_PANELS_XYLEM_BUILD_CMDS
	rm -rf $(@D)/weston
	cp -a $(WESTON_DIR) $(@D)/weston
	patch -p1 -d $(@D)/weston < $(@D)/kiosk-shell-two-panels.patch
	$(TARGET_MAKE_ENV) $(HOST_DIR)/bin/ninja -C $(@D)/weston/buildroot-build kiosk-shell/kiosk-shell.so
endef

# The name has to end in -shell.so: Weston takes such a name as the file's and
# adds "-shell.so" to any other (frontend/main.c, wet_load_shell). The run path
# is the one Weston's install gives the stock module (kiosk-shell/meson.build),
# in place of the build tree's.
define WESTON_KIOSK_TWO_PANELS_XYLEM_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/weston/buildroot-build/kiosk-shell/kiosk-shell.so \
		$(TARGET_DIR)/usr/lib/weston/kiosk-two-panels-shell.so
	$(HOST_DIR)/bin/patchelf --set-rpath '$$ORIGIN' \
		$(TARGET_DIR)/usr/lib/weston/kiosk-two-panels-shell.so
endef

$(eval $(generic-package))
