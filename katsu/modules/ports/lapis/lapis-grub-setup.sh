#!/bin/bash
set -euxo pipefail

BOOT_LABEL="boot"
ROOT_LABEL="fedora-lapis"
CMDLINE="root=LABEL=${ROOT_LABEL} rw rootwait boot=LABEL=${BOOT_LABEL} console=tty0 quiet splash plymouth.force-scale=2 mem_sleep_default=s2idle qcom_scm.drop_uefi_rpmb_listener=1"
INITRAMFS_STABLE="initramfs-linux-lapis.img"
DTB_NAME="sm8650-lenovo-tb520fu.dtb"

printf '%s\n' lapis > /etc/hostname
cat > /etc/hosts <<'EOF'
127.0.0.1 localhost
::1       localhost
127.0.1.1 lapis.localdomain lapis
EOF

printf '%s\n' "$CMDLINE" > /etc/cmdline
mkdir -p /boot
# Older packages already installed directly into /boot.
if [ -d /usr/share/kernel/lenovo-lapis/boot ]; then
    cp -a /usr/share/kernel/lenovo-lapis/boot/. /boot/
fi
printf '%s\n' "$CMDLINE" > /boot/cmdline.txt

# 2944x1840 at ~270 dpi. Scale 1 draws the spinner at native pixels and it
# looks tiny. Scale 2 matches the panel. The bgrt theme has no firmware logo.
mkdir -p /etc/plymouth
cat > /etc/plymouth/plymouthd.conf <<'EOF'
[Daemon]
Theme=spinner
ShowDelay=0
DeviceTimeout=8
DeviceScale=2
EOF

KERNEL_VER=$(cat /usr/share/kernel/lenovo-lapis/kernel.release)
if [ -z "$KERNEL_VER" ]; then
    echo "no kernel modules directory; refusing to build without an initramfs" >&2
    exit 1
fi
if [ ! -f /usr/lib/dracut/dracut.conf.d/10-lapis.conf ]; then
    echo "lapis-dracut did not install /usr/lib/dracut/dracut.conf.d/10-lapis.conf" >&2
    exit 1
fi
# The disk and panel drivers are built into kernel-lapis (matching 10-lapis.conf
# and lapis-refresh-initramfs). Pass --no-hostonly --no-kernel explicitly so
# dracut-config-generic cannot pull kernel modules into the initramfs.
dracut --force --no-hostonly --no-kernel --add plymouth \
    --omit "firmware kernel-modules kernel-modules-extra kernel-network-modules bluetooth crypt systemd-cryptsetup dm lvm mdraid multipath nfs nbd iscsi fcoe fips cifs qemu qemu-net hwdb resume qcom-adsp devicetree-firmware" \
    --kver "$KERNEL_VER" "/boot/initramfs-${KERNEL_VER}.img"
if [ ! -s "/boot/initramfs-${KERNEL_VER}.img" ]; then
    echo "dracut did not produce an initramfs" >&2
    exit 1
fi
INITRAMFS_BYTES="$(stat -c '%s' "/boot/initramfs-${KERNEL_VER}.img")"
echo "Initramfs size: ${INITRAMFS_BYTES} bytes"
if [ "$INITRAMFS_BYTES" -lt 262144 ]; then
    echo "Dracut initramfs is unexpectedly small (${INITRAMFS_BYTES} bytes)" >&2
    exit 1
fi
if [ "$INITRAMFS_BYTES" -gt 67108864 ]; then
    echo "Dracut initramfs is larger than 64 MiB (${INITRAMFS_BYTES} bytes); kernel modules may have leaked into the initramfs" >&2
    exit 1
fi
cp -f "/boot/initramfs-${KERNEL_VER}.img" "/boot/${INITRAMFS_STABLE}"
if [ ! -s "/boot/${INITRAMFS_STABLE}" ]; then
    echo "stable initramfs copy is missing" >&2
    exit 1
fi

mkdir -p /boot/grub /boot/grub2

cat > /boot/grub/grub.cfg <<EOF
search --no-floppy --label --set=boot ${BOOT_LABEL}
set prefix=(\$boot)/grub2
configfile (\$boot)/grub2/grub.cfg
EOF

# Image staging has no installed boot volume. Write the initial menu here.
if [ -f /boot/Image ]; then
    kernel_rel="Image"
elif [ -f /boot/Image.gz ]; then
    kernel_rel="Image.gz"
else
    echo "no kernel Image under /boot" >&2
    exit 1
fi

dtb_rels=()
shopt -s nullglob
for dtb in /boot/dtbs/qcom/sm8650-lenovo-tb520fu.dtb \
           /boot/dtbs/qcom/sm8650-lenovo-tb520fu-simplefb.dtb \
           /boot/dtbs/qcom/sm8650-lenovo-tb520fu-kms.dtb \
           /boot/dtbs/qcom/sm8650-lenovo-tb520fu*.dtb; do
    rel="${dtb#/boot/}"
    case " ${dtb_rels[*]} " in
        *" $rel "*) ;;
        *) dtb_rels+=("$rel") ;;
    esac
done
shopt -u nullglob
[ ${#dtb_rels[@]} -eq 0 ] && dtb_rels=("dtbs/qcom/$DTB_NAME")

{
    printf 'set default=0\nset timeout=15\n\n'
    printf 'insmod part_gpt\ninsmod ext2\ninsmod gzio\n\n'
    printf 'search --no-floppy --label %s --set=root\n\n' "$BOOT_LABEL"
    for dtb_rel in "${dtb_rels[@]}"; do
        printf 'menuentry "Fedora (Yoga Tab Plus)" {\n'
        printf '    linux /%s %s\n' "$kernel_rel" "$CMDLINE"
        printf '    initrd /%s\n' "$INITRAMFS_STABLE"
        printf '    devicetree /%s\n' "$dtb_rel"
        printf '}\n\n'
    done
} > /boot/grub2/grub.cfg

rm -f /var/lib/systemd/random-seed
rm -f /etc/NetworkManager/system-connections/*.nmconnection
rm -f /etc/machine-id
touch /etc/machine-id
rm -f /var/lib/rpm/__db*
