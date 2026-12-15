#!/bin/sh
#
# Prepare a USB stick for the BlackArmor NAS440 persistent OpenWrt install.
#
#   p1  ext2   (64 MB)  - kernel uImage as "owrt.img"   (U-Boot ext2load)
#   p2  ext4   (rest)   - OpenWrt rootfs (settings persist here, LABEL=OWRTROOT)
#
# Run on a Linux host as root:
#
#   sudo ./make-usb.sh /dev/sdX [build-dir]
#
# build-dir defaults to the tree containing this script, or ./openwrt next to it
#
set -eu

DEV=${1:?usage: make-usb.sh /dev/sdX [build-dir]   (BOOTFS=fat16 to use FAT16)}
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ -d "$HERE/bin/targets/kirkwood/generic" ]; then
	BUILD=${2:-"$HERE/bin/targets/kirkwood/generic"}
else
	BUILD=${2:-"$HERE/openwrt/bin/targets/kirkwood/generic"}
fi

[ "$(id -u)" = 0 ] || { echo "ERROR: run as root (needs to partition $DEV)"; exit 1; }
[ -b "$DEV" ] || { echo "ERROR: $DEV is not a block device"; exit 1; }

case "$DEV" in
	*sd[a-z]|*sd[a-z][a-z]|*vd[a-z]|*nvme[0-9]n[0-9]|*mmcblk[0-9]) ;;
	*) echo "ERROR: unexpected device name (pass the whole disk, e.g. /dev/sdb)"; exit 1 ;;
esac
case "$DEV" in
	*[0-9]) P1="${DEV}p1"; P2="${DEV}p2" ;;
	*)      P1="${DEV}1";  P2="${DEV}2" ;;
esac

KERNEL=$(ls "$BUILD"/*blackarmor-nas440-uImage 2>/dev/null | grep -v initramfs | head -n1)
ROOTFS=$(ls "$BUILD"/*blackarmor-nas440-ext4-rootfs.img 2>/dev/null | head -n1)
[ -n "$KERNEL" ] || { echo "ERROR: kernel uImage not found in $BUILD (run build.sh first)"; exit 1; }
if [ -z "$ROOTFS" ]; then
	ROOTFS_GZ=$(ls "$BUILD"/*blackarmor-nas440-ext4-rootfs.img.gz 2>/dev/null | head -n1)
	[ -n "$ROOTFS_GZ" ] || { echo "ERROR: rootfs image (.img or .img.gz) not found in $BUILD (run build.sh first)"; exit 1; }
	TMPD=$(mktemp -d)
	trap 'rm -rf "$TMPD"' EXIT INT TERM
	ROOTFS="$TMPD/rootfs.img"
	echo "==> decompressing $(basename "$ROOTFS_GZ")"
	gzip -dc "$ROOTFS_GZ" > "$ROOTFS"
fi

echo "!!! This will ERASE $DEV"
echo "    kernel: $KERNEL"
echo "    rootfs: $ROOTFS"
printf '    type "yes" to continue: '
read -r ans
[ "$ans" = yes ] || { echo "aborted"; exit 1; }

umount "${P1}" 2>/dev/null || true
umount "${P2}" 2>/dev/null || true

echo "==> partitioning"
parted --script "$DEV" mklabel msdos
parted --script "$DEV" mkpart primary ext2 1MiB 65MiB
parted --script "$DEV" mkpart primary ext4 65MiB 100%
partprobe "$DEV" 2>/dev/null || true
sleep 1

echo "==> formatting"
# Boot filesystem: ext2 by default (the stock Seagate U-Boot chokes reading FAT
# from USB). Set BOOTFS=fat16 to create a FAT16 kernel partition instead.
if [ "${BOOTFS:-ext2}" = "fat16" ]; then
	mkfs.vfat -F16 -n OWRTBOOT "$P1"
else
	mkfs.ext2 -q -L OWRTBOOT "$P1"
fi
dd if="$ROOTFS" of="$P2" bs=4M conv=fsync status=none
e2fsck -f -y "$P2" >/dev/null 2>&1 || true
resize2fs "$P2" >/dev/null
e2label "$P2" OWRTROOT

echo "==> installing kernel + rootfs"
mkdir -p /mnt/owrtboot /mnt/owrtroot
mount "$P1" /mnt/owrtboot
cp "$KERNEL" /mnt/owrtboot/owrt.img
sync
umount /mnt/owrtboot

mount "$P2" /mnt/owrtroot
R=/mnt/owrtroot

# The image already ships files/etc/config/{network,dhcp} (LAN = DHCP client)
# and files/etc/uci-defaults/99-blackarmor-net, so nothing is overridden here.

# U-Boot environment access from OpenWrt (same layout as the vendor firmware)
cat > "$R/etc/fw_env.config" <<'EOF'
/dev/mtd1	0x0	0x4000	0x4000
EOF

sync
umount /mnt/owrtroot
rmdir /mnt/owrtboot /mnt/owrtroot 2>/dev/null || true

echo
echo "Done. On the NAS, set the boot command to load the kernel from the stick:"
echo
echo "  fw_setenv bootcmd \"usb start; fatload usb 0:1 0x800000 owrt.img; setenv bootargs console=ttyS0,115200 root=LABEL=OWRTROOT rootfstype=ext4 rootwait; bootm 0x800000; run bootcmd_vendor\""
echo
echo "Then insert the stick and reboot. Remove the stick to fall back to the vendor firmware."

