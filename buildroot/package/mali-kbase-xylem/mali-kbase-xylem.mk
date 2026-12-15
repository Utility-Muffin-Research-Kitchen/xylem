################################################################################
#
# mali-kbase-xylem: Arm's Mali kernel driver, as a module
#
################################################################################

# ROCKNIX's projects/ROCKNIX/packages/linux-drivers/mali-bifrost for its
# RK3566 devices (mainline kernel): rocknix/mali_kbase at the commit ROCKNIX
# pins, built through the midgard folder's own Makefile with the options
# ROCKNIX passes (the devicetree platform, devfreq). 0001 is ROCKNIX's
# devices/RK3566/patches/mali-bifrost/002-lowercase-interrupts-first.patch;
# 0002 builds it against Linux 7.1 and 0003 adds the GPU's busy and idle
# counters in sysfs (Green Genes'). The GPU node's extra properties are the
# kernel's patch 0023.
MALI_KBASE_XYLEM_VERSION = 422e192b7e3aa3140f34de34765b798817c1f749
MALI_KBASE_XYLEM_SITE = $(call github,rocknix,mali_kbase,$(MALI_KBASE_XYLEM_VERSION))
MALI_KBASE_XYLEM_LICENSE = GPL-2.0
MALI_KBASE_XYLEM_LICENSE_FILES = product/kernel/license.txt
MALI_KBASE_XYLEM_DEPENDENCIES = linux

MALI_KBASE_XYLEM_SRC = $(@D)/product/kernel/drivers/gpu/arm/midgard
MALI_KBASE_XYLEM_MAKE_OPTS = \
	$(LINUX_MAKE_FLAGS) \
	KDIR=$(LINUX_DIR) \
	CONFIG_MALI_MIDGARD=m \
	CONFIG_MALI_PLATFORM_NAME=devicetree \
	CONFIG_MALI_REAL_HW=y \
	CONFIG_MALI_DEVFREQ=y \
	CONFIG_MALI_GATOR_SUPPORT=y

define MALI_KBASE_XYLEM_BUILD_CMDS
	$(TARGET_MAKE_ENV) $(MAKE) -C $(MALI_KBASE_XYLEM_SRC) $(MALI_KBASE_XYLEM_MAKE_OPTS) all
endef

# In extra/, where depmod (Buildroot's, at the end of the build) finds it
define MALI_KBASE_XYLEM_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0644 $(MALI_KBASE_XYLEM_SRC)/mali_kbase.ko \
		$(TARGET_DIR)/lib/modules/$(LINUX_VERSION_PROBED)/extra/mali_kbase.ko
endef

$(eval $(generic-package))
