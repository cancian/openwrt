# OpenWrt build kit — Seagate BlackArmor NAS440 (USB boot, persistent)

Builds OpenWrt (kirkwood) for the BlackArmor NAS440 (Marvell 88F6281, 256 MB RAM)
with a NAS440 device tree, for **booting from USB**:

- **`*-initramfs-uImage`** — test image, runs from RAM, settings are lost on reboot;
- **`*-uImage` + `*-rootfs.img`** — persistent setup: kernel from a FAT partition,
  root filesystem (ext4) on the stick, so **settings and packages survive reboots**.

No NAND flashing is needed, and the vendor firmware stays in place as a fallback.

---

## 1. Contents

```
dts/kirkwood-blackarmor-nas440.dts       device tree (hn/seagate-blackarmor-nas + USB host)
device-seagate_blackarmor-nas440.mk      OpenWrt device profile (kernel/rootfs images)
build.sh                                  one-shot builder (OpenWrt + DTS + profile)
make-usb.sh                               prepares the USB stick (FAT kernel + ext4 rootfs)
optional/ahci-6121-irq-order.patch        SATA-2/3 workaround for drive bays 1/2
```

Hardware in the DTS: both GbE ports, SoC SATA (bays 3/4), PCIe 88SE6121 AHCI
(bays 1/2), I2C ADT7473 fan monitor, RTC, power/reset GPIOs, UART (CN4), NAND,
USB host.

## 2. Build host requirements

Linux (Ubuntu/Debian recommended), 4+ cores, **20 GB free disk**:

```sh
sudo apt update
sudo apt install -y build-essential clang flex bison g++ gawk gcc-multilib \
  g++-multilib gettext git libncurses-dev libssl-dev python3 python3-setuptools \
  rsync swig unzip zlib1g-dev file wget libelf-dev parted dosfstools e2fsprogs
```

## 3. Build

```sh
cd blackarmor-nas440
./build.sh
```

The script:

1. clones OpenWrt (`main`, shallow) into `./openwrt`;
2. generates a kernel patch that adds the DTS (`arch/arm/boot/dts/marvell/` on
   kernel ≥ 6.7, `arch/arm/boot/dts/` on older);
3. inserts the device profile into `target/linux/kirkwood/image/Makefile`;
4. sets up the package feeds (copies `feeds.conf.default` to `feeds.conf`, appends
   the third-party `sbwml/luci-app-diskman` feed, runs `feeds update -a` and
   `feeds install -a`) so `luci-app-diskman` and friends are available;
5. appends the kernel options that make **root-on-USB** work
   (`USB_EHCI_HCD`, `USB_EHCI_HCD_ORION`, `USB_STORAGE`, `EXT4_FS` = `y`) and
   removes the `kmod-usb2` package so nothing overrides them to `=m`;
6. builds kernel uImage + ext4 rootfs + initramfs.

Expected artifacts in `bin/targets/kirkwood/generic/`:

```
openwrt-*-kirkwood-generic-seagate_blackarmor-nas440-uImage             (kernel)
openwrt-*-kirkwood-generic-seagate_blackarmor-nas440-rootfs.img         (ext4 rootfs)
openwrt-*-kirkwood-generic-seagate_blackarmor-nas440-initramfs-uImage   (test)
```

Other branches / options:

```sh
OPENWRT_BRANCH=v24.10.8 ./build.sh
ENABLE_AHCI_FIX=1 ./build.sh

# parallelism / verbosity are selectable:
./build.sh -j1            # single-threaded (default, safest on 4 GB RAM)
./build.sh -j8            # 8 parallel jobs
./build.sh -v -j4         # verbose trace + 4 jobs
```

The script checks the generated kernel `.config` and warns if USB/ext4 came out
as modules instead of built-in.

## 4. Prepare the USB stick

```sh
sudo ./make-usb.sh /dev/sdX
```

Creates:

| Partition | FS | Content |
|---|---|---|
| p1, 64 MB | FAT32 (OWRTBOOT) | kernel uImage as **`owrt.img`** |
| p2, rest | ext4 (LABEL=**OWRTROOT**) | rootfs image, resized to fill, pre-seeded config |

The image ships a small rootfs overlay in `files/`:

```
files/etc/config/network              LAN (eth0) = DHCP client, hostname blackarmor
files/etc/config/dhcp                 no DHCP server / no RA on lan
files/etc/uci-defaults/99-blackarmor-net   re-asserts proto=dhcp on first boot
```

So on first boot the box asks **your existing DHCP server** (router1) for an
address — it does not take 192.168.1.1 and does not run a DHCP server itself.
Look for `blackarmor` in the router's leases, then SSH there.

## 5. Boot it

The NAS U-Boot environment (written from the vendor Linux via `fw_setenv`):

```sh
fw_setenv bootcmd_vendor "nand reset; nand read.e 0x800000 0x000c4000 0x00198200; check_crc32 PrEr; nand reset; nand read.e 0x40000 0x002c4000 0x00230400; check_crc32 KrNl; setenv bootargs \$(console) \$(bootargs_root); bootm 0x40000;"

fw_setenv bootcmd "usb start; fatload usb 0:1 0x800000 owrt.img; setenv bootargs console=ttyS0,115200 root=LABEL=OWRTROOT rootfstype=ext4 rootwait; bootm 0x800000; run bootcmd_vendor"
```

Behavior:

- stick with `owrt.img` present → OpenWrt boots; **settings persist** on p2;
- stick absent / kernel missing → falls back to the vendor firmware;
- `root=LABEL=OWRTROOT` is used because the internal SATA disks occupy
  `/dev/sda…sdd` — never use `/dev/sda2` here.

Revert to vendor-only boot:

```sh
fw_setenv bootcmd "run bootcmd_vendor"
```

## 6. Notes / caveats

- **Never flash the NAND** with these images unless you intend to replace the
  Seagate firmware; the USB flow leaves U-Boot and the vendor rootfs untouched.
- The loader step **cannot fall back if the kernel loads and then hangs** — that
  case needs a serial console (`kwboot`) to recover. Before rebooting, make sure
  the stick contains a known-good image.
- **LCD, LEDs, fan control and the power button** have no mainline drivers; they
  work only under the vendor firmware or the hn Debian setup.
- **MAC addresses** are not read from the U-Boot environment; set them in
  `/etc/config/network` (`option macaddr`) or via LuCI after first boot.
- Drive bays 1/2 need `kmod-ata-ahci` and, for SATA-2/3 disks, the optional
  IRQ-order patch; bays 3/4 use `kmod-ata-marvell-sata`.
- Kernel version drift: the DTS patch is version independent; the optional AHCI
  patch may need refreshing with quilt on newer kernels.

## 7. Credits

DTS and hardware reverse engineering: Hajo Noerenberg
(<https://github.com/hn/seagate-blackarmor-nas>), with earlier work by
Andreas Fischer (bantu) and Evgeni Dobrev.



