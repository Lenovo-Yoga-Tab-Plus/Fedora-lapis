#!/bin/bash
set -x

BOOT_LABEL="boot"
ROOT_LABEL="fedora-lapis"
CMDLINE="root=LABEL=${ROOT_LABEL} rw rootwait boot=LABEL=${BOOT_LABEL} console=tty0 quiet splash plymouth.force-scale=1"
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
printf '%s\n' "$CMDLINE" > /boot/cmdline.txt

# 2944x1840. DeviceScale=1 keeps the spinner at panel size. The default
# bgrt theme has no firmware logo on this tablet, so the splash stays blank.
mkdir -p /etc/plymouth
cat > /etc/plymouth/plymouthd.conf <<'EOF'
[Daemon]
Theme=spinner
ShowDelay=0
DeviceTimeout=8
DeviceScale=1
EOF

KERNEL_VER=$(find /usr/lib/modules -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | head -n 1)

if [ -n "$KERNEL_VER" ]; then
    dracut --force --add plymouth --kver "$KERNEL_VER" "/boot/initramfs-${KERNEL_VER}.img" 2>/dev/null || \
        echo "WARNING: dracut failed, initramfs may need regeneration on first boot"
    if [ -f "/boot/initramfs-${KERNEL_VER}.img" ]; then
        cp -f "/boot/initramfs-${KERNEL_VER}.img" "/boot/${INITRAMFS_STABLE}"
    fi
fi

mkdir -p /boot/grub /boot/grub2

cat > /boot/grub/grub.cfg <<EOF
search --no-floppy --label --set=boot ${BOOT_LABEL}
set prefix=(\$boot)/grub2
configfile (\$boot)/grub2/grub.cfg
EOF

if [ -x /usr/local/bin/lapis-refresh-grub-config ]; then
    LAPIS_INITRAMFS_SOURCE="/boot/${INITRAMFS_STABLE}" /usr/local/bin/lapis-refresh-grub-config
else
    kernel_rel="Image"
    [ -f /boot/Image ] || kernel_rel="Image.gz"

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
        printf 'set default=0\nset timeout=1\n\n'
        printf 'insmod part_gpt\ninsmod ext2\ninsmod gzio\n\n'
        printf 'search --no-floppy --label %s --set=root\n\n' "$BOOT_LABEL"
        for dtb_rel in "${dtb_rels[@]}"; do
            printf 'menuentry "Fedora (Yoga Tab Plus)" {\n'
            printf '    linux /%s %s\n' "$kernel_rel" "$CMDLINE"
            if [ -f "/boot/${INITRAMFS_STABLE}" ]; then
                printf '    initrd /%s\n' "$INITRAMFS_STABLE"
            fi
            printf '    devicetree /%s\n' "$dtb_rel"
            printf '}\n\n'
        done
    } > /boot/grub2/grub.cfg
fi

rm -f /var/lib/systemd/random-seed
rm -f /etc/NetworkManager/system-connections/*.nmconnection
rm -f /etc/machine-id
touch /etc/machine-id
rm -f /var/lib/rpm/__db*
