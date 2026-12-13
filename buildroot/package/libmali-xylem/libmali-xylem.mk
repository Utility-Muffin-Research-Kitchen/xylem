################################################################################
#
# libmali-xylem: the Mali blob, its hook and wrappers, as the system's EGL,
# GLES and GBM
#
################################################################################

# The one blob Leaf pins (Leaf/stage/mlp1-graphics/aarch64-mali.lock.json):
# JeffyCN/mirrors, branch libmali-next, at this commit, by URL, with the
# sha256 checked (libmali-xylem.hash), and its licence beside it. Fetched at
# build time and never committed here (R4).
#
# With it, the hook and wrappers ROCKNIX builds into its blob (its libmali
# package: -Dwrappers=enabled -Dhooks=true), from the same tree and commit as
# the blob. JeffyCN's meson build would want the whole tree, every blob
# included, so the two are built here as it builds them:
#  - libmali-hook.so.1 from hook/hook.c, linked to the blob. Among other
#    things its eglGetDisplay tries the Wayland, X11 and GBM platforms when
#    the blob's own gives no display: SDL 2 on Wayland asks only with
#    eglGetDisplay(wl_display), which the blob refuses.
#  - libEGL.so.1, libGLESv2.so.2, libGLESv1_CM.so.1 and libgbm.so.1: empty
#    libraries that need the hook, then the blob, so a program that loads
#    them (SDL's dlopen included) finds the hook's functions first. They go
#    to /usr/lib under the names programs load, with the names they link
#    (libEGL.so and the rest) beside them.
# The HAS_ flags follow the functions the blob exports, as the meson build
# checks them. Hook and wrappers find the blob through a RUNPATH of
# /usr/lib/mali. From Green Genes' libmali-gg, as its release built it.
LIBMALI_XYLEM_VERSION = 4233031d818e97a19e8a9cdbbd5c15795ededd93
ifeq ($(BR2_arm),y)
LIBMALI_XYLEM_SITE = https://raw.githubusercontent.com/JeffyCN/mirrors/$(LIBMALI_XYLEM_VERSION)/lib/arm-linux-gnueabihf
LIBMALI_XYLEM_SOURCE = libmali-bifrost-g52-g29p1-gles.so
LIBMALI_XYLEM_LIBDIR = /usr/lib32/mali
LIBMALI_XYLEM_HOOK_EXTRA = $(BR2_EXTERNAL_XYLEM_PATH)/package/libmali-xylem/armhf-shader-cache.c
LIBMALI_XYLEM_WRAPPER_DIR = $(LIBMALI_XYLEM_LIBDIR)
else
LIBMALI_XYLEM_SITE = https://raw.githubusercontent.com/JeffyCN/mirrors/$(LIBMALI_XYLEM_VERSION)/lib/aarch64-linux-gnu
LIBMALI_XYLEM_SOURCE = libmali-bifrost-g52-g29p1.so
LIBMALI_XYLEM_LIBDIR = /usr/lib/mali
LIBMALI_XYLEM_WRAPPER_DIR = /usr/lib
endif
LIBMALI_XYLEM_EXTRA_DOWNLOADS = \
	https://raw.githubusercontent.com/JeffyCN/mirrors/$(LIBMALI_XYLEM_VERSION)/END_USER_LICENCE_AGREEMENT.txt \
	https://raw.githubusercontent.com/JeffyCN/mirrors/$(LIBMALI_XYLEM_VERSION)/hook/hook.c
LIBMALI_XYLEM_LICENSE = Arm Mali EULA (blob), GPL-2.0+ (hook)
LIBMALI_XYLEM_LICENSE_FILES = END_USER_LICENCE_AGREEMENT.txt
LIBMALI_XYLEM_REDISTRIBUTE = NO
# libdrm for the hook; Mesa for the EGL and GBM headers it builds against
LIBMALI_XYLEM_DEPENDENCIES = libdrm mesa3d-xylem

LIBMALI_XYLEM_GBM_OPTIONAL = \
	gbm_bo_get_modifier \
	gbm_bo_create_with_modifiers \
	gbm_bo_create_with_modifiers2 \
	gbm_surface_create_with_modifiers \
	gbm_surface_create_with_modifiers2

LIBMALI_XYLEM_WRAPPERS = libEGL.so.1 libGLESv1_CM.so.1 libGLESv2.so.2 libgbm.so.1

LIBMALI_XYLEM_LINK = $(TARGET_LDFLAGS) -Wl,--enable-new-dtags -Wl,-rpath,$(LIBMALI_XYLEM_LIBDIR) -L$(@D)

define LIBMALI_XYLEM_EXTRACT_CMDS
	cp $(LIBMALI_XYLEM_DL_DIR)/$(LIBMALI_XYLEM_SOURCE) $(@D)/
	cp $(LIBMALI_XYLEM_DL_DIR)/END_USER_LICENCE_AGREEMENT.txt $(@D)/
	cp $(LIBMALI_XYLEM_DL_DIR)/hook.c $(@D)/
endef

define LIBMALI_XYLEM_BUILD_CMDS
	ln -sf $(LIBMALI_XYLEM_SOURCE) $(@D)/libmali.so.1
	ln -sf libmali.so.1 $(@D)/libmali.so
	flags=; \
	for f in $(LIBMALI_XYLEM_GBM_OPTIONAL); do \
		if $(TARGET_READELF) --dyn-syms -W $(@D)/$(LIBMALI_XYLEM_SOURCE) | \
			awk -v f=$$f '$$7 != "UND" && $$8 == f { ok = 1 } END { exit !ok }'; then \
			flags="$$flags -DHAS_$$f"; \
		fi; \
	done; \
	echo "libmali-xylem: hook flags:$$flags"; \
	$(TARGET_CC) $(TARGET_CFLAGS) -fPIC -shared -o $(@D)/libmali-hook.so.1 $(@D)/hook.c $(LIBMALI_XYLEM_HOOK_EXTRA) \
		-DLIBMALI_SO='"libmali.so.1"' -DHAS_GBM -DHAS_EGL $$flags \
		-I$(STAGING_DIR)/usr/include/libdrm \
		$(LIBMALI_XYLEM_LINK) -Wl,-soname,libmali-hook.so.1 -lmali -ldrm -ldl -lpthread
	ln -sf libmali-hook.so.1 $(@D)/libmali-hook.so
	: > $(@D)/wrapper.c
	for n in $(LIBMALI_XYLEM_WRAPPERS); do \
		$(TARGET_CC) $(TARGET_CFLAGS) -fPIC -shared -o $(@D)/$$n $(@D)/wrapper.c \
			$(LIBMALI_XYLEM_LINK) -Wl,-soname,$$n -Wl,--no-as-needed -lmali-hook -lmali || exit 1; \
	done
endef

# The blob is a Vulkan driver too (64-bit): a loader manifest names it, the
# blob itself and not the wrappers (the hook is EGL's). Under 32-bit armhf
# (common/lib32.config) it is GLES-only, with wrappers beside it under
# /usr/lib32/mali for build-lib32.sh to link into /usr/lib32.
LIBMALI_XYLEM_VULKAN_API = 1.3.0

ifneq ($(BR2_arm),y)
define LIBMALI_XYLEM_INSTALL_ICD
	mkdir -p $(TARGET_DIR)/usr/share/vulkan/icd.d
	printf '%s\n' '{' \
		'    "file_format_version": "1.0.0",' \
		'    "ICD": {' \
		'        "library_path": "$(LIBMALI_XYLEM_LIBDIR)/libmali.so.1",' \
		'        "api_version": "$(LIBMALI_XYLEM_VULKAN_API)"' \
		'    }' \
		'}' > $(TARGET_DIR)/usr/share/vulkan/icd.d/mali.json
endef

define LIBMALI_XYLEM_INSTALL_SYSTEM_NAMES
	ln -sf mali/libmali.so.1 $(TARGET_DIR)/usr/lib/libmali.so.1
	for n in $(LIBMALI_XYLEM_WRAPPERS); do \
		ln -sf $$n $(TARGET_DIR)/usr/lib/$${n%.so.*}.so || exit 1; \
	done
endef
endif

# Mesa's libraries are never in the root (mesa3d-xylem). A wrapper's name is
# taken out first all the same, so nothing is ever written through a link.
define LIBMALI_XYLEM_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/$(LIBMALI_XYLEM_SOURCE) $(TARGET_DIR)$(LIBMALI_XYLEM_LIBDIR)/libmali.so.1
	$(INSTALL) -D -m 0755 $(@D)/libmali-hook.so.1 $(TARGET_DIR)$(LIBMALI_XYLEM_LIBDIR)/libmali-hook.so.1
	for n in $(LIBMALI_XYLEM_WRAPPERS); do \
		rm -f $(TARGET_DIR)$(LIBMALI_XYLEM_WRAPPER_DIR)/$$n; \
		$(INSTALL) -D -m 0755 $(@D)/$$n $(TARGET_DIR)$(LIBMALI_XYLEM_WRAPPER_DIR)/$$n || exit 1; \
	done
	$(INSTALL) -D -m 0644 $(@D)/END_USER_LICENCE_AGREEMENT.txt \
		$(TARGET_DIR)/usr/share/licenses/libmali/END_USER_LICENCE_AGREEMENT.txt
	$(LIBMALI_XYLEM_INSTALL_ICD)
	$(LIBMALI_XYLEM_INSTALL_SYSTEM_NAMES)
endef

$(eval $(generic-package))
