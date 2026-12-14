################################################################################
#
# ffmpeg4-compat-xylem
#
################################################################################

# The release DiscoBoy's and VideoFromHell's paks build (their
# scripts/build-mlp1-ffmpeg.sh has the same sha256)
FFMPEG4_COMPAT_XYLEM_VERSION = 4.4.8
FFMPEG4_COMPAT_XYLEM_SOURCE = ffmpeg-$(FFMPEG4_COMPAT_XYLEM_VERSION).tar.xz
FFMPEG4_COMPAT_XYLEM_SITE = https://ffmpeg.org/releases
FFMPEG4_COMPAT_XYLEM_LICENSE = LGPL-2.1+
FFMPEG4_COMPAT_XYLEM_LICENSE_FILES = LICENSE.md COPYING.LGPLv2.1
FFMPEG4_COMPAT_XYLEM_DEPENDENCIES = host-pkgconf zlib bzip2

FFMPEG4_COMPAT_XYLEM_CONF_OPTS = \
	--prefix=/usr \
	--enable-cross-compile \
	--cross-prefix=$(TARGET_CROSS) \
	--sysroot=$(STAGING_DIR) \
	--host-cc="$(HOSTCC)" \
	--arch=$(BR2_ARCH) \
	--target-os=linux \
	--pkg-config="$(PKG_CONFIG_HOST_BINARY)" \
	--enable-shared \
	--disable-static \
	--disable-programs \
	--disable-doc \
	--disable-debug \
	--disable-avdevice \
	--disable-avfilter \
	--disable-autodetect \
	--enable-zlib \
	--enable-bzlib \
	--disable-encoders \
	--disable-muxers \
	--disable-network

define FFMPEG4_COMPAT_XYLEM_CONFIGURE_CMDS
	(cd $(@D) && ./configure $(FFMPEG4_COMPAT_XYLEM_CONF_OPTS) \
		--extra-cflags="$(TARGET_CFLAGS) -std=gnu17")
endef

define FFMPEG4_COMPAT_XYLEM_BUILD_CMDS
	$(TARGET_MAKE_ENV) $(MAKE) -C $(@D)
endef

# The libraries by the names programs ask for; no headers or development
# links, so nothing builds against them by accident
define FFMPEG4_COMPAT_XYLEM_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/libavcodec/libavcodec.so.58 $(TARGET_DIR)/usr/lib/libavcodec.so.58
	$(INSTALL) -D -m 0755 $(@D)/libavformat/libavformat.so.58 $(TARGET_DIR)/usr/lib/libavformat.so.58
	$(INSTALL) -D -m 0755 $(@D)/libavutil/libavutil.so.56 $(TARGET_DIR)/usr/lib/libavutil.so.56
	$(INSTALL) -D -m 0755 $(@D)/libswresample/libswresample.so.3 $(TARGET_DIR)/usr/lib/libswresample.so.3
	$(INSTALL) -D -m 0755 $(@D)/libswscale/libswscale.so.5 $(TARGET_DIR)/usr/lib/libswscale.so.5
endef

$(eval $(generic-package))
