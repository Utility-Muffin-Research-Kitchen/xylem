include $(sort $(wildcard $(BR2_EXTERNAL_XYLEM_PATH)/package/*/*.mk))

# util-linux's programs (UTIL_LINUX_BINARIES, which `storage` needs for
# sfdisk) without cfdisk, a full-screen partition editor nothing here runs.
# util-linux builds it with fdisk and sfdisk whenever ncurses is there, and its
# configure has no switch for it alone (--disable-fdisks drops sfdisk too), so
# it's taken out of the root once installed.
define XYLEM_UTIL_LINUX_NO_CFDISK
	rm -f $(TARGET_DIR)/sbin/cfdisk
endef
UTIL_LINUX_POST_INSTALL_TARGET_HOOKS += XYLEM_UTIL_LINUX_NO_CFDISK

# A board's device tree comes from its folder (board/BOARD/dts; the RG DS
# Plus's is ROCKNIX's, an RK3568 part of its RK3566 family). Copied in before
# every kernel build, not once after the source is patched, so an edit to the
# DTS always reaches a rebuilt kernel (plastron learned this the hard way).
# Each .dts there is added to the kernel's list unless it already names it:
# NAME.dtb as a word of its own, so a name inside a longer one doesn't count.
XYLEM_BOARD = $(call qstrip,$(BR2_XYLEM_BOARD))
define XYLEM_LINUX_ADD_DTS
	cp $(BR2_EXTERNAL_XYLEM_PATH)/board/$(XYLEM_BOARD)/dts/* $(@D)/arch/arm64/boot/dts/rockchip/
	for d in $(BR2_EXTERNAL_XYLEM_PATH)/board/$(XYLEM_BOARD)/dts/*.dts; do \
		n=$$(basename $$d .dts); \
		tr -s ' \t=\\' '\n' < $(@D)/arch/arm64/boot/dts/rockchip/Makefile | grep -qxF "$$n.dtb" || \
			echo 'dtb-$$(CONFIG_ARCH_ROCKCHIP) += '"$$n"'.dtb' >> $(@D)/arch/arm64/boot/dts/rockchip/Makefile; \
	done
endef
LINUX_PRE_BUILD_HOOKS += XYLEM_LINUX_ADD_DTS

# SQLite with FTS5: a frontend's library search tables are FTS5 ("no such
# module: fts5" without it). Buildroot has no option for it, so on its
# configure line. Buildroot doesn't notice the change on a tree already
# built: make rebuild.
SQLITE_CONF_OPTS += --fts5

# SDL2 with Vulkan: Buildroot configures it with --disable-video-vulkan, so
# an SDL program that asks for a Vulkan window gets "Vulkan support is either
# not configured in SDL..." although the image has the blob's Vulkan and
# Arm's WSI layer for Wayland. SDL loads libvulkan itself when asked, with its
# own headers: nothing more to build or link. The later option wins on the
# configure line.
SDL2_CONF_OPTS += --enable-video-vulkan

# Without D-Bus, if the image has it (the radios bring it): SDL would look
# for a session bus at every start, which nothing here has
ifeq ($(BR2_PACKAGE_DBUS),y)
SDL2_CONF_OPTS += --disable-dbus
endif

# BlueZ's state folder in the root is a link to the data partition
# (common/post-build.sh), which its install takes for a folder: gone before a
# rebuild installs again, put back by the post-build
define XYLEM_BLUEZ_STATE_LINK
	if [ -L $(TARGET_DIR)/var/lib/bluetooth ]; then rm -f $(TARGET_DIR)/var/lib/bluetooth; fi
endef
BLUEZ5_UTILS_PRE_INSTALL_TARGET_HOOKS += XYLEM_BLUEZ_STATE_LINK

# With the prebuilt external toolchain, Buildroot hides BR2_PACKAGE_GLIBC_UTILS;
# unpack getconf, ldd, and ldconfig captured from the SDK build only when
# requested (for example by the PortMaster floor), keeping base roots clean.
ifeq ($(BR2_TOOLCHAIN_EXTERNAL):$(BR2_XYLEM_GLIBC_UTILS),y:y)
define XYLEM_EXTERNAL_GLIBC_UTILS
	utils_tar="$(call qstrip,$(BR2_TOOLCHAIN_EXTERNAL_PATH))/share/xylem-glibc-utils.tar"; \
	[ -f "$$utils_tar" ] || { echo "external.mk: missing $$utils_tar (rebuild toolchain cache)" >&2; exit 1; }; \
	$(TAR) -C $(TARGET_DIR) -xf "$$utils_tar"
endef
TOOLCHAIN_EXTERNAL_CUSTOM_POST_INSTALL_TARGET_HOOKS += XYLEM_EXTERNAL_GLIBC_UTILS
endif
