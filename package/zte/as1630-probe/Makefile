# SPDX-License-Identifier: GPL-2.0-only
include $(TOPDIR)/rules.mk
include $(INCLUDE_DIR)/kernel.mk

PKG_NAME:=as1630-probe
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0-only

PKG_BUILD_DIR:=$(KERNEL_BUILD_DIR)/$(PKG_NAME)
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk

define KernelPackage/as1630-probe
  SUBMENU:=Voice over IP
  TITLE:=AS1630 SLIC SPI probe (debug /proc interface)
  DEPENDS:=@TARGET_zte_zx279133
  FILES:=$(PKG_BUILD_DIR)/as1630_probe.ko
  AUTOLOAD:=
endef

define KernelPackage/as1630-probe/description
 Debug-only spi_driver for the AS1630 (Kylin630) SLIC on G7615AV5: binds
 "saisi,as1630" and exposes /proc/as1630 (rd/wr/rr/rw/reset).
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

$(eval $(call KernelPackage,as1630-probe))
