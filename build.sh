#!/bin/sh
#
# Build OpenWrt (kirkwood) for the Seagate BlackArmor NAS440.
#
# Produces:
#   *-initramfs-uImage  - test image, runs from RAM (no persistence)
#   *-uImage            - kernel for the persistent USB-root setup
#   *-rootfs.img        - ext4 root filesystem image for the USB stick
#
# Usage:
#   ./build.sh [-v] [-j N] [--src /path/to/openwrt]
#
#   -v, --verbose     trace every command (set -x) and build with V=s
#   -j N, -jN         number of parallel make jobs (default: 1)
#   --src PATH        OpenWrt source tree to use (default: $OPENWRT_SRC or ./openwrt)
#
# Environment:
#   OPENWRT_SRC=/home/cancian/Desktop/openwrt
#   OPENWRT_BRANCH=v25.12.6      branch used when the tree has to be cloned (default)
#   JOBS=3                       parallel make jobs (same as -j3)
#   MAKE_V=s                     make verbosity (s = verbose, 99 = debug)
#   ENABLE_AHCI_FIX=1            add the 88SE6121 IRQ workaround
#
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# If build.sh lives inside an OpenWrt tree (next to scripts/feeds), use that
# tree; otherwise look for ./openwrt next to the script.
if [ -f "$HERE/scripts/feeds" ]; then
	SRC=${OPENWRT_SRC:-"$HERE"}
	IN_TREE=1
else
	SRC=${OPENWRT_SRC:-"$HERE/openwrt"}
	IN_TREE=0
fi
BRANCH=${OPENWRT_BRANCH:-v25.12.6}
JOBS=${JOBS:-1}
DTS_NAME=kirkwood-blackarmor-nas440
VERBOSE=0
MAKE_V=${MAKE_V:-s}

usage() {
	cat <<EOF
Usage: $(basename "$0") [-v] [-j N] [--src PATH]

  -v, --verbose   trace every command (set -x), build with V=s
  -j N, -jN       number of parallel make jobs (default: 1)
  --src PATH      OpenWrt source tree (default: this tree if build.sh is inside it, else ./openwrt)
  -h, --help      show this help

Environment: OPENWRT_SRC, OPENWRT_BRANCH, JOBS, MAKE_V, ENABLE_AHCI_FIX
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
		-v|--verbose) VERBOSE=1; shift ;;
		-j)
			[ $# -ge 2 ] || { echo "ERROR: -j requires a number (e.g. -j4)"; exit 1; }
			JOBS=$2; shift 2 ;;
		-j*)
			JOBS=${1#-j}; shift ;;
		--src) SRC=$2; shift 2 ;;
		-h|--help) usage; exit 0 ;;
		*) echo "ERROR: unknown argument: $1"; usage; exit 1 ;;
	esac
done

case "$JOBS" in
	''|*[!0-9]*) echo "ERROR: invalid job count '$JOBS' (expected a number, e.g. 1, 4, 8)"; exit 1 ;;
esac
[ "$JOBS" -ge 1 ] 2>/dev/null || { echo "ERROR: job count must be >= 1"; exit 1; }

say() { printf '\n==> %s\n' "$*"; }

command -v git >/dev/null 2>&1 || { echo "ERROR: git is required"; exit 1; }
command -v make >/dev/null 2>&1 || { echo "ERROR: make is required"; exit 1; }

if [ ! -d "$SRC" ]; then
	say "cloning OpenWrt ($BRANCH) into $SRC"
	git clone --verbose --depth 1 -b "$BRANCH" https://github.com/openwrt/openwrt.git "$SRC"
fi
[ -f "$SRC/scripts/feeds" ] || { echo "ERROR: $SRC is not an OpenWrt source tree"; exit 1; }
cd "$SRC"

# some extracted/copied trees lose the executable bit on helper scripts
chmod +x config/*.sh scripts/* 2>/dev/null || true

# Rootfs overlay: /etc/config/network (LAN = DHCP client), /etc/config/dhcp,
# /etc/uci-defaults/99-blackarmor-net
if [ "$HERE" != "$SRC" ] && [ -d "$HERE/files" ]; then
	mkdir -p "$SRC/files"
	cp -a "$HERE/files/." "$SRC/files/"
	say "installed files/ overlay (LAN as DHCP client)"
fi
chmod 755 "$SRC/files/etc/uci-defaults/"* 2>/dev/null || true
chmod 755 "$SRC/files/etc/init.d/"* 2>/dev/null || true

# Package feeds (luci, packages, ...) + the third-party luci-app-diskman feed
[ -f feeds.conf ] || cp feeds.conf.default feeds.conf
grep -q '^src-git diskman ' feeds.conf || \
	echo 'src-git diskman https://github.com/sbwml/luci-app-diskman.git' >> feeds.conf
./scripts/feeds update -a
./scripts/feeds install -a
say "package feeds installed (incl. luci-app-diskman)"
if [ "$VERBOSE" = 1 ]; then
	say "verbose mode: tracing commands (make V=$MAKE_V)"
	set -x
fi

PATCHDIR=$(ls -d target/linux/kirkwood/patches-* 2>/dev/null | head -n1)
[ -n "$PATCHDIR" ] || { echo "ERROR: $SRC does not look like an OpenWrt tree"; exit 1; }
KV=${PATCHDIR##*patches-}
if [ "$KV" != "6.12" ]; then
	echo "WARNING: this tree uses kernel $KV, but the kit was verified against"
	echo "         OpenWrt 25.12.x / kernel 6.12 (DTS, USB-root config, AHCI patch)."
	echo "         Continuing anyway; use OPENWRT_BRANCH=v25.12.6 for a known-good tree."
fi
case "$KV" in
	6.[0-6]|6.[0-6].*) DTS_SUBDIR=arch/arm/boot/dts ;;
	*)                 DTS_SUBDIR=arch/arm/boot/dts/marvell ;;
esac
say "kernel $KV -> DTS at $DTS_SUBDIR"

# 1) Device tree as a quilt kernel patch (creates a new file, no context needed)
PATCH="$PATCHDIR/110-add-blackarmor-nas440-dts.patch"
{
	echo '--- /dev/null'
	echo "+++ b/$DTS_SUBDIR/$DTS_NAME.dts"
	echo "@@ -0,0 +1,$(wc -l < "$HERE/dts/$DTS_NAME.dts") @@"
	sed 's/^/+/' "$HERE/dts/$DTS_NAME.dts"
} > "$PATCH"
say "wrote $PATCH"

# 2) Device profile in the kirkwood image Makefile
IMK=target/linux/kirkwood/image/Makefile
if ! grep -q 'Device/seagate_blackarmor-nas440' "$IMK"; then
	BLOCK=$(cat "$HERE/device-seagate_blackarmor-nas440.mk")
	if [ "$DTS_SUBDIR" = "arch/arm/boot/dts" ]; then
		BLOCK=$(printf '%s\n' "$BLOCK" | sed 's|^  DEVICE_DTS_DIR := .*|  DEVICE_DTS_DIR := $(DTS_DIR)|')
	fi
	awk -v block="$BLOCK" '
		/^\$\(eval \$\(call BuildImage\)\)/ { print block; print "" }
		{ print }
	' "$IMK" > "$IMK.new"
	mv "$IMK.new" "$IMK"
	say "patched $IMK"
fi

# 3a) Drop kmod-usb2 from the target defaults (it would force USB EHCI to =m)
TARGETMK=target/linux/kirkwood/Makefile
sed -i 's/^DEFAULT_PACKAGES += uboot-envtools kmod-usb2$/DEFAULT_PACKAGES += uboot-envtools/' "$TARGETMK"

# 3b) Kernel: USB storage + ext4 must be built in (the root filesystem lives on USB)
KCFG="target/linux/kirkwood/config-$KV"
for sym in \
	CONFIG_USB_EHCI_HCD=y \
	CONFIG_USB_EHCI_HCD_ORION=y \
	CONFIG_USB_STORAGE=y \
	CONFIG_EXT4_FS=y
do
	grep -qx "$sym" "$KCFG" 2>/dev/null || echo "$sym" >> "$KCFG"
done
say "kernel config: USB EHCI/ORION + USB storage + ext4 built in"

# 4) Marvell 88SE6121 AHCI interrupt workaround (bays 1/2 with SATA-2/3 disks)
#    NOTE: kernel 6.12.112 already contains ahci_mv_irq_handler() upstream, so
#    applying this patch there produces a duplicate definition and breaks the
#    build. It is only needed on older kernels (< 6.12.112).
if [ "${ENABLE_AHCI_FIX:-0}" = "1" ]; then
	if grep -q 'ahci_mv_irq_handler' "$HERE/optional/ahci-6121-irq-order.patch" 2>/dev/null && \
	   tar -xJOf "$SRC/dl/linux-$KV"*.tar.xz "linux-$KV"*/drivers/ata/ahci.c 2>/dev/null | grep -q ahci_mv_irq_handler; then
		say "AHCI fix is already upstream in kernel $KV - not adding the patch"
	elif ls "$PATCHDIR"/*ahci*irq* >/dev/null 2>&1; then
		say "AHCI IRQ patch already present in $PATCHDIR - not adding a duplicate"
	else
		cp "$HERE/optional/ahci-6121-irq-order.patch" "$PATCHDIR/111-ata-ahci-mv-irq-order.patch"
		say "enabled optional AHCI patch"
	fi
fi

# 5) Select target + device, build
cat > .config <<EOF
CONFIG_TARGET_kirkwood=y
CONFIG_TARGET_kirkwood_generic=y
CONFIG_TARGET_kirkwood_generic_DEVICE_seagate_blackarmor-nas440=y
CONFIG_TARGET_ROOTFS_INITRAMFS=y
CONFIG_TARGET_ROOTFS_EXT4FS=y
CONFIG_TARGET_ROOTFS_PARTSIZE=1024
CONFIG_BUSYBOX_CONFIG_RENICE=y
# CONFIG_KERNEL_WERROR is not set
CONFIG_PACKAGE_kmod-md-raid10=y
EOF
make defconfig
grep -q 'CONFIG_TARGET_kirkwood_generic_DEVICE_seagate_blackarmor-nas440=y' .config || {
	echo "ERROR: device profile was not selected (check CONFIG_TARGET_kirkwood_generic_DEVICE_*)"
	exit 1
}

say "building with $JOBS jobs (V=$MAKE_V)"
make -j"$JOBS" V="$MAKE_V"

say "verifying kernel has USB root support built in"
KCONF=$(ls build_dir/target-*/linux-*/linux-"$KV"/.config 2>/dev/null | head -n1 || true)
if [ -n "$KCONF" ]; then
	for sym in CONFIG_USB_EHCI_HCD CONFIG_USB_STORAGE CONFIG_EXT4_FS; do
		if grep -q "^$sym=y" "$KCONF"; then
			echo "  $sym=y"
		else
			echo "  WARNING: $sym is not '=y' in $KCONF (root-on-USB may fail)"
		fi
	done
fi

say "result:"
ls -l bin/targets/kirkwood/generic/*blackarmor-nas440* 2>/dev/null || {
	echo "no image found — check the build log above";
	exit 1;
}










