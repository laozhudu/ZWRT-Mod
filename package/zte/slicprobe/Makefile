# SPDX-License-Identifier: GPL-2.0-only
include $(TOPDIR)/rules.mk
include $(INCLUDE_DIR)/kernel.mk

PKG_NAME:=slicprobe
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0-only

PKG_BUILD_DIR:=$(KERNEL_BUILD_DIR)/$(PKG_NAME)
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk

define KernelPackage/slicprobe
  SUBMENU:=Voice over IP
  TITLE:=G7615AV5 SLIC probe register/gpio poker (/proc/slicprobe)
  DEPENDS:=@TARGET_zte_zx279133
  FILES:=$(PKG_BUILD_DIR)/slicprobe.ko
  AUTOLOAD:=$(call AutoLoad,85,slicprobe)
endef

define KernelPackage/slicprobe/description
 Debug-only helper: read/write pinctrl registers, drive arbitrary GPIO lines
 through the SET/CLEAR registers (bypassing gpiolib ownership) for the
 G7615AV5 POTS/SLIC bring-up.
endef

define Build/Prepare
	rm -rf $(PKG_BUILD_DIR)
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) ./src/* $(PKG_BUILD_DIR)/
	$(CP) ./Kbuild $(PKG_BUILD_DIR)/
endef

define Build/Compile
	+$(KERNEL_MAKE) $(PKG_JOBS) M="$(PKG_BUILD_DIR)" modules
endef

$(eval $(call KernelPackage,slicprobe))
