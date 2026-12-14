################################################################################
#
# mesa3d-xylem: Mesa's EGL, GLES and GBM headers and link libraries
#
################################################################################

# Plastron's buildroot/package/mesa3d-px2 (ericreinsmidt/plastron), with the
# Wayland platform added, by way of Green Genes' mesa3d-gg. Its hash file is
# the same tarball's. Buildroot's own mesa3d ties Panfrost to building LLVM
# and clang for the device (Mesa 25.1 and later precompile some of its GPU
# kernels).
#
# Built, never installed in the root: the system's graphics (Weston, SDL, the
# blob's hook) build against its headers, .pc files, and linkable SONAME stubs,
# and at run time get the Mali blob through its wrappers, which libmali-xylem
# puts under the same names. Mesa 25.0.7's meson.build disables shared-glapi
# and EGL unless at least one Gallium driver is enabled (with_dri requires
# with_gallium), so softpipe is built instead of Panfrost (skipping all
# Midgard/Bifrost/Valhall shader compilers) with shader-cache disabled.
MESA3D_XYLEM_VERSION = 25.0.7
MESA3D_XYLEM_SOURCE = mesa-$(MESA3D_XYLEM_VERSION).tar.xz
MESA3D_XYLEM_SITE = https://archive.mesa3d.org
MESA3D_XYLEM_LICENSE = MIT, SGI, Khronos
MESA3D_XYLEM_LICENSE_FILES = docs/license.rst
MESA3D_XYLEM_INSTALL_STAGING = YES
MESA3D_XYLEM_INSTALL_TARGET = NO
MESA3D_XYLEM_PROVIDES = libegl libgles libgbm

MESA3D_XYLEM_DEPENDENCIES = \
	host-bison \
	host-flex \
	host-python-mako \
	host-python-pyyaml \
	host-wayland \
	expat \
	libdrm \
	wayland \
	wayland-protocols \
	zlib

# Mesa's configure takes libudev when it finds one, so with eudev in the
# image it's named here: otherwise build order decides
ifeq ($(BR2_PACKAGE_HAS_UDEV),y)
MESA3D_XYLEM_DEPENDENCIES += udev
endif

MESA3D_XYLEM_CONF_OPTS = \
	-Dplatforms=wayland \
	-Dgallium-drivers=softpipe \
	-Dvulkan-drivers= \
	-Degl=enabled \
	-Dgbm=enabled \
	-Dgles1=disabled \
	-Dgles2=enabled \
	-Dopengl=false \
	-Dglx=disabled \
	-Dglvnd=disabled \
	-Dllvm=disabled \
	-Dshader-cache=disabled \
	-Dxmlconfig=disabled \
	-Dexpat=enabled \
	-Dzstd=disabled \
	-Dvalgrind=disabled \
	-Dlibunwind=disabled \
	-Dlmsensors=disabled \
	-Dselinux=false \
	-Dvideo-codecs= \
	-Dgallium-va=disabled \
	-Dgallium-vdpau=disabled \
	-Dgallium-xa=disabled \
	-Dgallium-nine=false \
	-Dgallium-opencl=disabled \
	-Dgallium-rusticl=false \
	-Dmicrosoft-clc=disabled \
	-Dosmesa=false \
	-Dperfetto=false \
	-Dteflon=false \
	-Dtools= \
	-Dbuild-tests=false \
	-Dhtml-docs=disabled

$(eval $(meson-package))
