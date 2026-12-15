define Build/copy-rootfs
	cp $(IMAGE_ROOTFS) $@
endef

define Device/seagate_blackarmor-nas440
  DEVICE_VENDOR := Seagate
  DEVICE_MODEL := Blackarmor NAS440
  DEVICE_DTS := kirkwood-blackarmor-nas440
  DEVICE_DTS_DIR := $(DTS_DIR)/marvell
  DEVICE_PACKAGES := kmod-ata-ahci kmod-ata-marvell-sata \
	kmod-gpio-button-hotplug kmod-hwmon-adt7475 kmod-rtc-mv \
	mdadm kmod-md-raid456 kmod-md-raid1 kmod-dm e2fsprogs lvm2 \
	hdparm hd-idle luci luci-app-samba4 samba4-server \
	block-mount mount-utils nano luci-app-diskman kmod-md-linear blkid pciutils usbutils htop tcpdump iftop luci-app-filemanager vsftpd
  KERNEL_INSTALL := 1
  FILESYSTEMS := ext4
  IMAGES := rootfs.img
  IMAGE/rootfs.img := copy-rootfs
  PAGESIZE := 512
  SUBPAGESIZE := 256
  BLOCKSIZE := 16k
  UBINIZE_OPTS := -e 1
endef
TARGET_DEVICES += seagate_blackarmor-nas440


