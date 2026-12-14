################################################################################
#
# vulkan-wsi-layer-xylem
#
################################################################################

# Arm's Vulkan WSI layer (now on Mesa's GitLab): an implicit layer that adds
# VK_KHR_wayland_surface to a driver that has none, presenting through
# dma-bufs it allocates from a DMA-BUF heap. The Mali blob's own Vulkan
# presents only to a display (VK_KHR_display) or headless. Built against
# Vulkan-Headers 1.4.356, the version the layer is checked against
# (Buildroot's headers and loader are 1.4.317; the loader stays Buildroot's).
# The units have the system heap only (no CMA region), so it allocates there.
# The layer has no install rules: the library goes to /usr/lib and its
# manifest, with the library's bare name, to implicit_layer.d.
# DISABLE_WSI_LAYER=1 turns it off for one program. Green Genes' three
# patches: 0001, without the compositor's explicit-sync protocol (sway on the
# blob, in the lab), wait for each frame before committing it, in place of
# refusing the surface. 0002: a format the
# compositor lists with the implicit modifier only (sway on the blob: ARGB8888)
# gets linear buffers, sent without a modifier. 0003: an opaque surface too, its
# buffers handed over under the format without alpha (vkmark, most games).
VULKAN_WSI_LAYER_XYLEM_VERSION = 56e7a91f04f4e922a7869119b256770a07524518
VULKAN_WSI_LAYER_XYLEM_SITE = https://gitlab.freedesktop.org/mesa/vulkan-wsi-layer.git
VULKAN_WSI_LAYER_XYLEM_SITE_METHOD = git
VULKAN_WSI_LAYER_XYLEM_LICENSE = MIT
VULKAN_WSI_LAYER_XYLEM_LICENSE_FILES = LICENSE
VULKAN_WSI_LAYER_XYLEM_HEADERS_VERSION = 1.4.356
VULKAN_WSI_LAYER_XYLEM_HEADERS_SOURCE = v$(VULKAN_WSI_LAYER_XYLEM_HEADERS_VERSION).tar.gz
VULKAN_WSI_LAYER_XYLEM_EXTRA_DOWNLOADS = \
	https://github.com/KhronosGroup/Vulkan-Headers/archive/refs/tags/$(VULKAN_WSI_LAYER_XYLEM_HEADERS_SOURCE)
VULKAN_WSI_LAYER_XYLEM_DEPENDENCIES = \
	host-pkgconf \
	vulkan-headers \
	vulkan-loader \
	libdrm \
	wayland \
	wayland-protocols \
	host-wayland

define VULKAN_WSI_LAYER_XYLEM_EXTRACT_HEADERS
	mkdir -p $(@D)/xylem-vulkan-headers
	$(call suitable-extractor,$(VULKAN_WSI_LAYER_XYLEM_HEADERS_SOURCE)) \
		$(VULKAN_WSI_LAYER_XYLEM_DL_DIR)/$(VULKAN_WSI_LAYER_XYLEM_HEADERS_SOURCE) | \
		$(TAR) --strip-components=1 -C $(@D)/xylem-vulkan-headers $(TAR_OPTIONS) -
endef
VULKAN_WSI_LAYER_XYLEM_POST_EXTRACT_HOOKS += VULKAN_WSI_LAYER_XYLEM_EXTRACT_HEADERS

# The layer builds with -Werror, which GCC 15 (Buildroot 2026.02) stops on:
# 'local_strides[0]' may be used uninitialized in util/wsialloc. Warnings
# stay warnings here. Also drop SYSTEM on wayland_wsi's Wayland include dir:
# host CMake 3.25 emits `-isystem $(STAGING_DIR)/usr/include`, which breaks
# GCC 15's `#include_next <stdlib.h>` in `<cstdlib>`; `-I` is already passed
# via WAYLAND_CLIENT_CFLAGS.
define VULKAN_WSI_LAYER_XYLEM_NO_WERROR
	$(SED) 's/ -Wall -Werror -Wextra/ -Wall -Wextra/' $(@D)/CMakeLists.txt
	$(SED) 's/target_include_directories(wayland_wsi SYSTEM PRIVATE/target_include_directories(wayland_wsi PRIVATE/' $(@D)/CMakeLists.txt
endef
VULKAN_WSI_LAYER_XYLEM_POST_PATCH_HOOKS += VULKAN_WSI_LAYER_XYLEM_NO_WERROR

VULKAN_WSI_LAYER_XYLEM_CONF_OPTS = \
	-DVULKAN_CXX_INCLUDE=$(VULKAN_WSI_LAYER_XYLEM_SRCDIR)/xylem-vulkan-headers/include \
	-DBUILD_WSI_HEADLESS=ON \
	-DBUILD_WSI_WAYLAND=ON \
	-DBUILD_WSI_DISPLAY=OFF \
	-DSELECT_EXTERNAL_ALLOCATOR=dma_buf_heaps \
	-DWSIALLOC_MEMORY_HEAP_NAME=system \
	-DKERNEL_HEADER_DIR=$(STAGING_DIR)/usr/include

define VULKAN_WSI_LAYER_XYLEM_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 \
		$(VULKAN_WSI_LAYER_XYLEM_BUILDDIR)/libVkLayer_window_system_integration.so \
		$(TARGET_DIR)/usr/lib/libVkLayer_window_system_integration.so
	mkdir -p $(TARGET_DIR)/usr/share/vulkan/implicit_layer.d
	sed 's#"\./libVkLayer_window_system_integration\.so"#"libVkLayer_window_system_integration.so"#' \
		$(VULKAN_WSI_LAYER_XYLEM_BUILDDIR)/VkLayer_window_system_integration.json \
		> $(TARGET_DIR)/usr/share/vulkan/implicit_layer.d/VkLayer_window_system_integration.json
endef

$(eval $(cmake-package))
