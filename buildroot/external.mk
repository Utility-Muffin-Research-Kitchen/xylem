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
