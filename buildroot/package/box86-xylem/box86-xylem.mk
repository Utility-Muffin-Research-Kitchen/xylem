################################################################################
#
# box86-xylem
#
################################################################################

BOX86_XYLEM_VERSION = 0579f8b9c47d87d700724f4cce559b06cbd2b0f5
BOX86_XYLEM_SITE = $(call github,ptitSeb,box86,$(BOX86_XYLEM_VERSION))
BOX86_XYLEM_LICENSE = MIT
BOX86_XYLEM_LICENSE_FILES = LICENSE

# PortMaster-mlp1 uses the generic ARMv8 profile with an armhf compiler.
# PortMaster supplies its own x86 libraries and runs box86 explicitly.
BOX86_XYLEM_CONF_OPTS = -DARM64=ON -DARM_DYNAREC=ON -DCMAKE_BUILD_TYPE=RelWithDebInfo \
	-DNO_CONF_INSTALL=ON -DNO_LIB_INSTALL=ON

define BOX86_XYLEM_SET_GITREV
	$(SED) 's/git rev-parse --short HEAD/printf %s $(shell echo $(BOX86_XYLEM_VERSION) | cut -c1-7)/g' $(@D)/CMakeLists.txt
endef
BOX86_XYLEM_POST_PATCH_HOOKS += BOX86_XYLEM_SET_GITREV

define BOX86_XYLEM_INSTALL_LICENSE
	$(INSTALL) -D -m 0644 $(@D)/LICENSE $(TARGET_DIR)/usr/share/licenses/box86/LICENSE
endef
BOX86_XYLEM_POST_INSTALL_TARGET_HOOKS += BOX86_XYLEM_INSTALL_LICENSE

$(eval $(cmake-package))
