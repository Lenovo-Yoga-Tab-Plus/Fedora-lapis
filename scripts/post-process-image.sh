#!/bin/bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DATE=$(date +%Y%m%d)
VARIANT="${VARIANT_NAME:-gnome}"
IMAGE_NAME="fedora-lapis-${VARIANT}-${DATE}"
RAW_IMAGE="${1:-$REPO_ROOT/katsu-work/image/katsu.img}"
OUTPUT_DIR="$REPO_ROOT/output/$IMAGE_NAME"

ROOTFS_LABEL="fedora-lapis"
BOOT_LABEL="boot"
LINUXBOOT_LABEL="linuxboot"
ESP_LABEL="FEDORALAPIS"
DTB_NAME="sm8650-lenovo-tb520fu.dtb"
CMDLINE="root=LABEL=$ROOTFS_LABEL rw rootwait boot=LABEL=$BOOT_LABEL console=tty0 quiet splash plymouth.force-scale=2 mem_sleep_default=s2idle qcom_scm.drop_uefi_rpmb_listener=1"

SILICIUM_IMG="$REPO_ROOT/assets/silicium.img"
SILICIUM_SHA256="665927da2bcc072b96968992549e6a16d4f6903d5d1213068f8322bf9c5f57ab"
VBMETA_IMG="$REPO_ROOT/assets/vbmeta_stock.img"
VBMETA_SHA256="96240b003af4ad2fac963d6bff5727e5d9eca271f422cc28659010dcfa1cc594"
# lenovocust is 300 MiB. The files are about 105 MiB, so the single-boot
# image is 256 MiB. Multiboot keeps a 1 GiB copy for linuxboot.
BOOT_SIZE_MB=256
LINUXBOOT_SIZE_MB=1024
ESP_SIZE_MB=128

if [ "$(id -u)" -ne 0 ]; then
    echo "Must be run as root"
    exit 1
fi

if [ ! -f "$RAW_IMAGE" ]; then
    echo "Raw image not found: $RAW_IMAGE"
    echo "Usage: $0 <path-to-katsu-raw-image>"
    exit 1
fi

write_uefi_csv() {
    python3 - "$1" "$2" "$3" "$4" <<'PY'
import pathlib, sys
csv_path, entry_image, title, description = sys.argv[1:5]
text = f"{entry_image},{title},,{description}\r\n"
pathlib.Path(csv_path).write_bytes(b"\xff\xfe" + text.encode("utf-16le"))
PY
}

mkdir -p "$OUTPUT_DIR"
MNT=$(mktemp -d)
BOOT_MNT=$(mktemp -d)
ESP_MNT=$(mktemp -d)
GRUB_ROOT_MNT=""
ROOT_MNT=""
KATSU_ESP_MNT=""

cleanup() {
    umount "$MNT/boot" 2>/dev/null || true
    umount "$MNT" 2>/dev/null || true
    umount "$BOOT_MNT" 2>/dev/null || true
    umount "$ESP_MNT" 2>/dev/null || true
    if [ -n "${ROOT_MNT}" ]; then
        umount "$ROOT_MNT" 2>/dev/null || true
        rmdir "$ROOT_MNT" 2>/dev/null || true
    fi
    if [ -n "${KATSU_ESP_MNT}" ]; then
        umount "$KATSU_ESP_MNT" 2>/dev/null || true
        rmdir "$KATSU_ESP_MNT" 2>/dev/null || true
    fi
    if [ -n "${GRUB_ROOT_MNT}" ]; then
        umount "$GRUB_ROOT_MNT/dev/pts" 2>/dev/null || true
        umount "$GRUB_ROOT_MNT/dev" 2>/dev/null || true
        umount "$GRUB_ROOT_MNT/proc" 2>/dev/null || true
        umount "$GRUB_ROOT_MNT/boot" 2>/dev/null || true
        umount "$GRUB_ROOT_MNT" 2>/dev/null || true
        rmdir "$GRUB_ROOT_MNT" 2>/dev/null || true
    fi
    rmdir "$MNT" "$BOOT_MNT" "$ESP_MNT" 2>/dev/null || true
    losetup -j "$RAW_IMAGE" | cut -d: -f1 | xargs -r losetup -d 2>/dev/null || true
    true
}
trap cleanup EXIT

echo "=== Setting up loop device ==="
LOOP=$(losetup --find --show --partscan "$RAW_IMAGE")

ESP_PART="${LOOP}p1"
BOOT_PART="${LOOP}p2"
ROOT_PART="${LOOP}p3"

echo "=== Extracting rootfs ==="
mount "$ROOT_PART" "$MNT"
mkdir -p "$MNT/boot"
mount "$BOOT_PART" "$MNT/boot"

KERNEL_VER=$(cat "$MNT/usr/share/kernel/lenovo-lapis/kernel.release")
echo "Kernel version: ${KERNEL_VER:-missing}"
INITRAMFS="$MNT/boot/initramfs-${KERNEL_VER}.img"
if [ -z "$KERNEL_VER" ] || [ ! -s "$INITRAMFS" ]; then
    echo "ERROR: initramfs missing (kernel '${KERNEL_VER:-unknown}')" >&2
    ls -la "$MNT/boot/" >&2 || true
    exit 1
fi
ls -la "$MNT/boot/" | head -20

SIZE=$(du -sBM "$MNT" | awk '{print $1}' | tr -d 'M')
SIZE=$((SIZE + (SIZE / 8) + 512))
echo "Rootfs size: ${SIZE}M"

truncate -s "${SIZE}M" "$OUTPUT_DIR/fedora_rootfs.raw"
MKE2FS_DEVICE_PHYS_SECTSIZE=4096 MKE2FS_DEVICE_SECTSIZE=4096 \
    mkfs.ext4 -F -L "$ROOTFS_LABEL" -b 4096 "$OUTPUT_DIR/fedora_rootfs.raw"
ROOT_MNT=$(mktemp -d)
mount -o loop "$OUTPUT_DIR/fedora_rootfs.raw" "$ROOT_MNT"
rsync -aHAX --exclude '/tmp/*' --exclude '/boot/*' --exclude '/boot/efi' "$MNT/" "$ROOT_MNT/"

mkdir -p "$ROOT_MNT/boot/efi" "$ROOT_MNT/etc/systemd/system-generators"
cat > "$ROOT_MNT/etc/fstab" <<EOF
LABEL=$ROOTFS_LABEL /         ext4 defaults,x-systemd.growfs 0 1
LABEL=$ESP_LABEL    /boot/efi vfat umask=0077,shortname=winnt 0 2
EOF
# /boot is not in fstab. lenovocust is LABEL=boot and linuxboot is
# LABEL=linuxboot. The generator mounts the label GRUB put on the command
# line, so a mode switch cannot attach the other boot partition.
cat > "$ROOT_MNT/etc/systemd/system-generators/lapis-boot-mount" <<EOF
#!/bin/sh
set -eu
dest=\${1:?}
label=
for arg in \$(cat /proc/cmdline); do
    case \$arg in
        boot=LABEL=*) label=\${arg#boot=LABEL=} ;;
    esac
done
case \$label in
    ${BOOT_LABEL}|${LINUXBOOT_LABEL}) ;;
    *) exit 0 ;;
esac
cat > "\$dest/boot.mount" <<UNIT
[Unit]
Description=Lapis boot partition
Before=local-fs.target

[Mount]
What=/dev/disk/by-label/\${label}
Where=/boot
Type=ext4
Options=defaults,nofail,x-systemd.device-timeout=10s
UNIT
mkdir -p "\$dest/local-fs.target.wants"
ln -sfn ../boot.mount "\$dest/local-fs.target.wants/boot.mount"
EOF
chmod 755 "$ROOT_MNT/etc/systemd/system-generators/lapis-boot-mount"

mkdir -p "$ROOT_MNT/boot/grub"
cat > "$ROOT_MNT/boot/grub/grub.cfg" <<EOF
search --no-floppy --label --set=boot $BOOT_LABEL
set prefix=(\$boot)/grub2
configfile (\$boot)/grub2/grub.cfg
EOF
printf '%s\n' "$CMDLINE" > "$ROOT_MNT/etc/cmdline"

# This rootfs is assembled on Ubuntu CI, so it has no SELinux labels.
# /.autorelabel makes the first boot relabel before enforcing policy.
touch "$ROOT_MNT/.autorelabel"

umount "$ROOT_MNT"
rmdir "$ROOT_MNT"
ROOT_MNT=""

echo "=== Creating boot image ==="
truncate -s "${BOOT_SIZE_MB}M" "$OUTPUT_DIR/fedora_boot.raw"
MKE2FS_DEVICE_SECTSIZE=4096 MKE2FS_DEVICE_PHYS_SECTSIZE=4096 \
    mkfs.ext4 -F -L "$BOOT_LABEL" -b 4096 \
    -O ^64bit,^metadata_csum,^metadata_csum_seed,^orphan_file \
    "$OUTPUT_DIR/fedora_boot.raw"
mount -o loop "$OUTPUT_DIR/fedora_boot.raw" "$BOOT_MNT"

KERNEL_IMAGE=""
for f in "$MNT/boot/Image" "$MNT/boot/vmlinuz-$KERNEL_VER.uncompressed"; do
    [ -f "$f" ] && KERNEL_IMAGE="$f" && break
done
KERNEL_IMAGE_GZ=""
for f in "$MNT/boot/Image.gz" "$MNT/boot/vmlinuz-$KERNEL_VER"; do
    [ -f "$f" ] && KERNEL_IMAGE_GZ="$f" && break
done
INITRAMFS_STABLE="initramfs-linux-lapis.img"

if [ -z "$KERNEL_IMAGE" ] || [ ! -f "$KERNEL_IMAGE" ]; then
    echo "ERROR: uncompressed kernel Image not found under $MNT/boot" >&2
    ls -la "$MNT/boot/" >&2 || true
    exit 1
fi

cp "$KERNEL_IMAGE" "$BOOT_MNT/Image"
[ -n "$KERNEL_IMAGE_GZ" ] && [ -f "$KERNEL_IMAGE_GZ" ] && cp "$KERNEL_IMAGE_GZ" "$BOOT_MNT/Image.gz"
cp "$INITRAMFS" "$BOOT_MNT/initramfs-$KERNEL_VER.img"
ln "$BOOT_MNT/initramfs-$KERNEL_VER.img" "$BOOT_MNT/$INITRAMFS_STABLE"
if [ ! -s "$BOOT_MNT/$INITRAMFS_STABLE" ]; then
    echo "ERROR: initramfs was not copied onto the boot image" >&2
    exit 1
fi

mkdir -p "$BOOT_MNT/dtbs/qcom" "$BOOT_MNT/grub2"
shopt -s nullglob
dtb_files=("$MNT/boot/dtbs/qcom"/sm8650-lenovo-tb520fu*.dtb)
shopt -u nullglob
if [ ${#dtb_files[@]} -eq 0 ]; then
    echo "ERROR: no DTB found under $MNT/boot/dtbs/qcom" >&2
    exit 1
fi
cp "${dtb_files[@]}" "$BOOT_MNT/dtbs/qcom/"
if [ ! -f "$BOOT_MNT/dtbs/qcom/$DTB_NAME" ]; then
    echo "ERROR: $DTB_NAME missing from the kernel package" >&2
    exit 1
fi

[ -f "$MNT/boot/System.map-$KERNEL_VER" ] && cp "$MNT/boot/System.map-$KERNEL_VER" "$BOOT_MNT/"
[ -f "$MNT/boot/config-$KERNEL_VER" ] && cp "$MNT/boot/config-$KERNEL_VER" "$BOOT_MNT/"
printf '%s\n' "$CMDLINE" > "$BOOT_MNT/cmdline.txt"

ordered_dtbs=()
for name in "$DTB_NAME" sm8650-lenovo-tb520fu-simplefb.dtb sm8650-lenovo-tb520fu-kms.dtb; do
    [ -f "$BOOT_MNT/dtbs/qcom/$name" ] && ordered_dtbs+=("dtbs/qcom/$name")
done
for dtb in "${dtb_files[@]}"; do
    rel="dtbs/qcom/$(basename "$dtb")"
    case " ${ordered_dtbs[*]} " in
        *" $rel "*) ;;
        *) ordered_dtbs+=("$rel") ;;
    esac
done

initramfs_rel="$INITRAMFS_STABLE"
"$REPO_ROOT/scripts/write-lapis-grub-cfg.sh" \
    "$BOOT_MNT/grub2/grub.cfg" \
    "$BOOT_LABEL" \
    "$CMDLINE" \
    "Image" \
    "$initramfs_rel" \
    "${ordered_dtbs[@]}"

umount "$BOOT_MNT"

echo "=== Growing the multiboot boot filesystem to 1 GiB ==="
cp "$OUTPUT_DIR/fedora_boot.raw" "$OUTPUT_DIR/fedora_linuxboot.raw"
truncate -s "${LINUXBOOT_SIZE_MB}M" "$OUTPUT_DIR/fedora_linuxboot.raw"
e2fsck -f -y "$OUTPUT_DIR/fedora_linuxboot.raw" || [ "$?" -le 1 ]
resize2fs "$OUTPUT_DIR/fedora_linuxboot.raw"
# lenovocust keeps LABEL=boot. linuxboot gets its own label and UUID so
# GRUB and the boot generator cannot open the other partition.
tune2fs -L "$LINUXBOOT_LABEL" -U random "$OUTPUT_DIR/fedora_linuxboot.raw"
mount -o loop "$OUTPUT_DIR/fedora_linuxboot.raw" "$BOOT_MNT"
sed -i \
    -e 's/boot=LABEL=boot/boot=LABEL=linuxboot/g' \
    -e 's/--label boot /--label linuxboot /g' \
    "$BOOT_MNT/grub2/grub.cfg" "$BOOT_MNT/cmdline.txt"
grep -q 'boot=LABEL=linuxboot' "$BOOT_MNT/grub2/grub.cfg"
grep -q 'boot=LABEL=linuxboot' "$BOOT_MNT/cmdline.txt"
grep -q -- '--label linuxboot' "$BOOT_MNT/grub2/grub.cfg"
umount "$BOOT_MNT"
boot_label_now="$(blkid -s LABEL -o value "$OUTPUT_DIR/fedora_boot.raw")"
linux_label_now="$(blkid -s LABEL -o value "$OUTPUT_DIR/fedora_linuxboot.raw")"
if [ "$boot_label_now" != "$BOOT_LABEL" ] || [ "$linux_label_now" != "$LINUXBOOT_LABEL" ]; then
    echo "ERROR: boot labels are '$boot_label_now' and '$linux_label_now'" >&2
    exit 1
fi

echo "=== Creating ESP image ==="
truncate -s "${ESP_SIZE_MB}M" "$OUTPUT_DIR/fedora_esp.raw"
# pstoredump is a 128M FAT16 volume with 4096-byte sectors.
mkfs.fat -F 16 -S 4096 -n "$ESP_LABEL" "$OUTPUT_DIR/fedora_esp.raw"
mount -o loop "$OUTPUT_DIR/fedora_esp.raw" "$ESP_MNT"

KATSU_ESP_MNT=$(mktemp -d)
if mount "$ESP_PART" "$KATSU_ESP_MNT" 2>/dev/null; then
    if [ -d "$KATSU_ESP_MNT/EFI" ]; then
        cp -r "$KATSU_ESP_MNT/EFI" "$ESP_MNT/"
    fi
    umount "$KATSU_ESP_MNT"
fi
rmdir "$KATSU_ESP_MNT" 2>/dev/null || true
KATSU_ESP_MNT=""

if [ ! -d "$ESP_MNT/EFI/fedora" ]; then
    for efi_src in \
        "$MNT/boot/efi/EFI/fedora" \
        "$MNT/boot/efi/EFI/BOOT" \
        "$MNT/usr/lib/shim" \
        "$MNT/usr/lib/grub/arm64-efi"; do
        [ -d "$efi_src" ] || continue
        mkdir -p "$ESP_MNT/EFI/fedora" "$ESP_MNT/EFI/BOOT"
        for efi_file in shimaa64.efi grubaa64.efi mmaa64.efi fbaa64.efi; do
            [ -f "$efi_src/$efi_file" ] && cp "$efi_src/$efi_file" "$ESP_MNT/EFI/fedora/"
        done
        [ -f "$ESP_MNT/EFI/fedora/shimaa64.efi" ] || [ -f "$ESP_MNT/EFI/fedora/grubaa64.efi" ] && break
    done
fi

mkdir -p "$ESP_MNT/EFI/fedora" "$ESP_MNT/EFI/BOOT"
if [ -f "$ESP_MNT/EFI/fedora/shimaa64.efi" ]; then
    cp "$ESP_MNT/EFI/fedora/shimaa64.efi" "$ESP_MNT/EFI/BOOT/BOOTAA64.EFI"
elif [ -f "$ESP_MNT/EFI/fedora/grubaa64.efi" ]; then
    cp "$ESP_MNT/EFI/fedora/grubaa64.efi" "$ESP_MNT/EFI/BOOT/BOOTAA64.EFI"
else
    echo "ERROR: No shimaa64.efi or grubaa64.efi found in Katsu image" >&2
    exit 1
fi
if [ ! -f "$ESP_MNT/EFI/fedora/fbaa64.efi" ]; then
    for fba_src in \
        "$ESP_MNT/EFI/BOOT/fbaa64.efi" \
        "$MNT/boot/efi/EFI/fedora/fbaa64.efi" \
        "$MNT/boot/efi/EFI/BOOT/fbaa64.efi" \
        "$MNT/usr/lib/shim/fbaa64.efi" \
        "$MNT/usr/lib/grub/arm64-efi/fbaa64.efi"; do
        if [ -f "$fba_src" ]; then
            cp "$fba_src" "$ESP_MNT/EFI/fedora/fbaa64.efi"
            break
        fi
    done
fi
if [ -f "$ESP_MNT/EFI/fedora/fbaa64.efi" ]; then
    cp "$ESP_MNT/EFI/fedora/fbaa64.efi" "$ESP_MNT/EFI/BOOT/fbaa64.efi"
fi

BOOT_FS_UUID="$(blkid -s UUID -o value "$OUTPUT_DIR/fedora_boot.raw")"
if [ -z "$BOOT_FS_UUID" ]; then
    echo "ERROR: unable to read UUID from fedora_boot.raw" >&2
    exit 1
fi

for shim_vendor in fedora BOOT; do
    mkdir -p "$ESP_MNT/EFI/$shim_vendor"
    cat > "$ESP_MNT/EFI/$shim_vendor/grub.cfg" <<ESPCFG
if [ -f \${config_directory}/bootuuid.cfg ]; then
  source \${config_directory}/bootuuid.cfg
fi
if [ -n "\${BOOT_UUID}" ]; then
  search --fs-uuid "\${BOOT_UUID}" --set prefix --no-floppy
else
  search --label $BOOT_LABEL --set prefix --no-floppy
fi
if [ -d (\$prefix)/grub2 ]; then
  set prefix=(\$prefix)/grub2
  configfile \$prefix/grub.cfg
else
  set prefix=(\$prefix)/boot/grub2
  configfile \$prefix/grub.cfg
fi
boot
ESPCFG
    cat > "$ESP_MNT/EFI/$shim_vendor/bootuuid.cfg" <<UUIDCFG
set BOOT_UUID="$BOOT_FS_UUID"
UUIDCFG
done
if [ -f "$ESP_MNT/EFI/fedora/shimaa64.efi" ]; then
    write_uefi_csv "$ESP_MNT/EFI/fedora/BOOTAA64.CSV" "shimaa64.efi" "Fedora" "Fedora Lapis"
elif [ -f "$ESP_MNT/EFI/fedora/grubaa64.efi" ]; then
    write_uefi_csv "$ESP_MNT/EFI/fedora/BOOTAA64.CSV" "grubaa64.efi" "Fedora" "Fedora Lapis"
fi
# BOOTAA64.CSV is read by BOOTAA64.EFI. The name in the CSV has to be the
# next loader. BOOTAA64.EFI would chainload the fallback into itself.
boot_csv_loader=""
if [ -f "$ESP_MNT/EFI/BOOT/fbaa64.efi" ]; then
    boot_csv_loader="fbaa64.efi"
elif [ -f "$ESP_MNT/EFI/fedora/grubaa64.efi" ]; then
    cp "$ESP_MNT/EFI/fedora/grubaa64.efi" "$ESP_MNT/EFI/BOOT/grubaa64.efi"
    boot_csv_loader="grubaa64.efi"
fi
if [ -n "$boot_csv_loader" ]; then
    write_uefi_csv "$ESP_MNT/EFI/BOOT/BOOTAA64.CSV" "$boot_csv_loader" "Fedora" "Fedora Lapis"
fi

umount "$ESP_MNT"
LINUXBOOT_UUID="$(blkid -s UUID -o value "$OUTPUT_DIR/fedora_linuxboot.raw")"
if [ -z "$LINUXBOOT_UUID" ] || [ "$LINUXBOOT_UUID" = "$BOOT_FS_UUID" ]; then
    echo "ERROR: linuxboot UUID is not distinct from the lenovocust boot UUID" >&2
    exit 1
fi
cp "$OUTPUT_DIR/fedora_esp.raw" "$OUTPUT_DIR/fedora_esp_multiboot.raw"
mount -o loop "$OUTPUT_DIR/fedora_esp_multiboot.raw" "$ESP_MNT"
sed -i \
    -e "s/set BOOT_UUID=\"${BOOT_FS_UUID}\"/set BOOT_UUID=\"${LINUXBOOT_UUID}\"/" \
    -e "s/--label ${BOOT_LABEL}/--label ${LINUXBOOT_LABEL}/" \
    "$ESP_MNT"/EFI/*/grub.cfg "$ESP_MNT"/EFI/*/bootuuid.cfg
grep -q "$LINUXBOOT_UUID" "$ESP_MNT/EFI/BOOT/bootuuid.cfg"
grep -q -- "--label ${LINUXBOOT_LABEL}" "$ESP_MNT/EFI/BOOT/grub.cfg"
if grep -q -- "--label ${BOOT_LABEL}" "$ESP_MNT/EFI/BOOT/grub.cfg"; then
    echo "ERROR: multiboot ESP still searches for LABEL=${BOOT_LABEL}" >&2
    exit 1
fi
umount "$ESP_MNT"
umount "$MNT/boot"
umount "$MNT"

echo "=== Installing Mu-Silicium ==="
echo "$SILICIUM_SHA256  $SILICIUM_IMG" | sha256sum -c -
cp "$SILICIUM_IMG" "$OUTPUT_DIR/silicium.img"
echo "$VBMETA_SHA256  $VBMETA_IMG" | sha256sum -c -
cp "$VBMETA_IMG" "$OUTPUT_DIR/vbmeta_stock.img"

echo "=== Writing flash scripts ==="
cat > "$OUTPUT_DIR/flash.sh" <<'FLASH'
#!/usr/bin/env bash
# Single boot. The root image replaces userdata.
# The boot filesystem goes to the stock lenovocust volume, not linuxboot.
# Verification flags are written only on vbmeta_a. dtbo_b and slot B stay.
set -euo pipefail
cd "$(dirname "$0")"

require_one_fastboot_device() {
    local devices serial
    devices=$(fastboot devices)
    serial=$(awk '$2 == "fastboot" { print $1 }' <<< "$devices")
    if [[ -z $serial || $serial == *[[:space:]]* || $serial == *'?'* ]]; then
        echo "Expected one identifiable fastboot device." >&2
        exit 1
    fi
    if [[ -n ${target_serial:-} && $target_serial != "$serial" ]]; then
        echo "Fastboot device changed during preflight." >&2
        exit 1
    fi
    target_serial=$serial
}

target_fastboot() {
    fastboot -s "${target_serial:?missing fastboot serial}" "$@"
}

require_product_lapis() {
    local product
    product=$(target_fastboot getvar product 2>&1 | awk '
        {
            line=$0
            gsub(/\r/, "", line)
            sub(/^\(bootloader\) /, "", line)
            if (line ~ /^product: /) {
                sub(/^product: /, "", line)
                print line
                exit
            }
        }
    ' || true)
    if [ "$product" != "lapis" ]; then
        echo "Refusing to flash: product is '${product:-unknown}', expected lapis." >&2
        exit 1
    fi
}

current_slot() {
    local slot
    slot=$(target_fastboot getvar current-slot 2>&1 | awk '
        {
            line=$0
            gsub(/\r/, "", line)
            sub(/^\(bootloader\) /, "", line)
            if (line ~ /^current-slot: /) {
                sub(/^current-slot: /, "", line)
                print line
                exit
            }
        }
    ' || true)
    slot=$(printf '%s' "$slot" | tr '[:upper:]' '[:lower:]')
    case "$slot" in
        a|b) printf '%s\n' "$slot" ;;
        *)
            echo "Refusing to flash: current-slot is '${slot:-unknown}'." >&2
            exit 1
            ;;
    esac
}

verify_checksums() {
    local image
    for image in "$@"; do
        if ! awk -v file="$image" '
            length($1) == 64 && $1 ~ /^[[:xdigit:]]+$/ &&
            (substr($0,65) == "  " file || substr($0,65) == " *" file) { count++ }
            END { exit count != 1 }
        ' SHA256SUMS; then
            echo "Expected exactly one SHA256SUMS entry for $image" >&2
            exit 1
        fi
    done
    sha256sum --strict -c SHA256SUMS
}

fastboot_var() {
    local name="$1" line
    line="$(target_fastboot getvar "$name" 2>&1 | tr -d '\r' | sed 's/^(bootloader) //' || true)"
    printf '%s\n' "$line" | awk -v name="$name" 'index($0, name ":") == 1 {
        val = substr($0, length(name) + 2)
        gsub(/[[:space:]]/, "", val)
        print val
        exit
    }'
}

file_size_bytes() {
    local path="$1"
    if [ ! -f "$path" ]; then
        echo "Missing image file: $path" >&2
        exit 1
    fi
    if stat -c '%s' "$path" >/dev/null 2>&1; then
        stat -c '%s' "$path"
    else
        stat -f '%z' "$path"
    fi
}

parse_fastboot_size_bytes() {
    local raw="$1" hex bytes
    raw="$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]')"
    case "$raw" in
        ''|0|0x0) return 1 ;;
        0x*) hex="${raw#0x}" ;;
        *) hex="$raw" ;;
    esac
    case "$hex" in
        ''|*[!0-9a-f]*) return 1 ;;
    esac
    bytes="$((16#$hex))"
    if [ "$bytes" -le 0 ]; then
        return 1
    fi
    printf '%d\n' "$bytes"
}

require_partition_fits() {
    local part="$1" image="$2" raw part_bytes img_bytes
    img_bytes="$(file_size_bytes "$image")"
    raw="$(fastboot_var "partition-size:${part}")"
    if ! part_bytes="$(parse_fastboot_size_bytes "$raw")"; then
        echo "Refusing to flash: partition '${part}' was not found (partition-size:${part}='${raw:-missing}')." >&2
        exit 1
    fi
    if [ "$part_bytes" -lt "$img_bytes" ]; then
        echo "Refusing to flash: '${image}' (${img_bytes} bytes) is larger than partition '${part}' (${part_bytes} bytes)." >&2
        exit 1
    fi
    echo "Verified partition '${part}': ${part_bytes} bytes >= ${img_bytes} bytes (${image})."
}

# Older multiboot images labeled linuxboot as boot. Single-boot lenovocust
# still uses LABEL=boot, and this script does not rewrite linuxboot.
refuse_boot_label_collision() {
    local other="$1" size answer
    size="$(fastboot_var "partition-size:${other}")"
    case "$size" in
        ''|0|0x0|0x00000000|0x0000000000000000) return 0 ;;
    esac
    echo "${other} is present. Single-boot lenovocust is labeled boot, and ${other} is not rewritten." >&2
    echo "If an older install left ${other} labeled boot, GRUB and lapis-boot-mount can open the wrong partition." >&2
    echo "Confirm ${other} is labeled linuxboot (or bootold) before rebooting." >&2
    read -r -p "Type ${other} to confirm it is not labeled boot: " answer
    if [ "$answer" != "$other" ]; then
        echo "Cancelled." >&2
        exit 1
    fi
}

echo "Fedora - Lenovo Yoga Tab Plus (lapis) — single boot"
echo "  silicium.img      -> boot_a"
echo "  fedora_esp.raw    -> pstoredump"
echo "  fedora_boot.raw   -> lenovocust"
echo "  fedora_rootfs.raw -> userdata"
echo "  erase dtbo_a"
echo "  vbmeta_stock.img  -> vbmeta_a, verity and verification off"
echo
echo "Slot B, dtbo_b, vbmeta_b, and linuxboot are not written."
read -r -p "Type yes to flash: " answer
[ "$answer" = "yes" ] || { echo "Cancelled."; exit 1; }

require_one_fastboot_device
require_product_lapis
slot=$(current_slot) || exit 1
if [ "$slot" = "b" ]; then
    echo "Refusing to flash: current-slot is b. This script writes userdata." >&2
    echo "Leave the slot change to fastboot set_active a, then run this again." >&2
    exit 1
fi
refuse_boot_label_collision linuxboot
verify_checksums silicium.img vbmeta_stock.img fedora_esp.raw fedora_boot.raw fedora_rootfs.raw
require_partition_fits vbmeta_a vbmeta_stock.img
require_partition_fits boot_a silicium.img
require_partition_fits pstoredump fedora_esp.raw
require_partition_fits lenovocust fedora_boot.raw
require_partition_fits userdata fedora_rootfs.raw
require_one_fastboot_device
require_product_lapis
[[ $(current_slot) == "$slot" ]] || { echo "Slot changed" >&2; exit 1; }
target_fastboot flash boot_a silicium.img
target_fastboot flash pstoredump fedora_esp.raw
target_fastboot flash lenovocust fedora_boot.raw
target_fastboot flash userdata fedora_rootfs.raw
target_fastboot erase dtbo_a
target_fastboot --disable-verity --disable-verification flash vbmeta_a vbmeta_stock.img
FLASH
chmod +x "$OUTPUT_DIR/flash.sh"

cat > "$OUTPUT_DIR/flash-multiboot.sh" <<'MFLASH'
#!/usr/bin/env bash
# Multiboot. The root image goes to LINUX_NAME from sgdisk -c.
# userdata is not written. The boot filesystem goes to linuxboot.
set -euo pipefail
cd "$(dirname "$0")"

require_one_fastboot_device() {
    local devices serial
    devices=$(fastboot devices)
    serial=$(awk '$2 == "fastboot" { print $1 }' <<< "$devices")
    if [[ -z $serial || $serial == *[[:space:]]* || $serial == *'?'* ]]; then
        echo "Expected one identifiable fastboot device." >&2
        exit 1
    fi
    if [[ -n ${target_serial:-} && $target_serial != "$serial" ]]; then
        echo "Fastboot device changed during preflight." >&2
        exit 1
    fi
    target_serial=$serial
}

target_fastboot() {
    fastboot -s "${target_serial:?missing fastboot serial}" "$@"
}

require_product_lapis() {
    local product
    product=$(target_fastboot getvar product 2>&1 | awk '
        {
            line=$0
            gsub(/\r/, "", line)
            sub(/^\(bootloader\) /, "", line)
            if (line ~ /^product: /) {
                sub(/^product: /, "", line)
                print line
                exit
            }
        }
    ' || true)
    if [ "$product" != "lapis" ]; then
        echo "Refusing to flash: product is '${product:-unknown}', expected lapis." >&2
        exit 1
    fi
}

current_slot() {
    local slot
    slot=$(target_fastboot getvar current-slot 2>&1 | awk '
        {
            line=$0
            gsub(/\r/, "", line)
            sub(/^\(bootloader\) /, "", line)
            if (line ~ /^current-slot: /) {
                sub(/^current-slot: /, "", line)
                print line
                exit
            }
        }
    ' || true)
    slot=$(printf '%s' "$slot" | tr '[:upper:]' '[:lower:]')
    case "$slot" in
        a|b) printf '%s\n' "$slot" ;;
        *)
            echo "Refusing to flash: current-slot is '${slot:-unknown}'." >&2
            exit 1
            ;;
    esac
}

verify_checksums() {
    local image
    for image in "$@"; do
        if ! awk -v file="$image" '
            length($1) == 64 && $1 ~ /^[[:xdigit:]]+$/ &&
            (substr($0,65) == "  " file || substr($0,65) == " *" file) { count++ }
            END { exit count != 1 }
        ' SHA256SUMS; then
            echo "Expected exactly one SHA256SUMS entry for $image" >&2
            exit 1
        fi
    done
    sha256sum --strict -c SHA256SUMS
}

fastboot_var() {
    local name="$1" line
    line="$(target_fastboot getvar "$name" 2>&1 | tr -d '\r' | sed 's/^(bootloader) //' || true)"
    printf '%s\n' "$line" | awk -v name="$name" 'index($0, name ":") == 1 {
        val = substr($0, length(name) + 2)
        gsub(/[[:space:]]/, "", val)
        print val
        exit
    }'
}

file_size_bytes() {
    local path="$1"
    if [ ! -f "$path" ]; then
        echo "Missing image file: $path" >&2
        exit 1
    fi
    if stat -c '%s' "$path" >/dev/null 2>&1; then
        stat -c '%s' "$path"
    else
        stat -f '%z' "$path"
    fi
}

parse_fastboot_size_bytes() {
    local raw="$1" hex bytes
    raw="$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]')"
    case "$raw" in
        ''|0|0x0) return 1 ;;
        0x*) hex="${raw#0x}" ;;
        *) hex="$raw" ;;
    esac
    case "$hex" in
        ''|*[!0-9a-f]*) return 1 ;;
    esac
    bytes="$((16#$hex))"
    if [ "$bytes" -le 0 ]; then
        return 1
    fi
    printf '%d\n' "$bytes"
}

require_partition_fits() {
    local part="$1" image="$2" raw part_bytes img_bytes
    img_bytes="$(file_size_bytes "$image")"
    raw="$(fastboot_var "partition-size:${part}")"
    if ! part_bytes="$(parse_fastboot_size_bytes "$raw")"; then
        echo "Refusing to flash: partition '${part}' was not found (partition-size:${part}='${raw:-missing}')." >&2
        echo "Create '${part}' in the GPT first before running flash-multiboot.sh." >&2
        exit 1
    fi
    if [ "$part_bytes" -lt "$img_bytes" ]; then
        echo "Refusing to flash: '${image}' (${img_bytes} bytes) is larger than partition '${part}' (${part_bytes} bytes)." >&2
        exit 1
    fi
    echo "Verified partition '${part}': ${part_bytes} bytes >= ${img_bytes} bytes (${image})."
}

read -r -p "Rootfs partition name (LINUX_NAME): " ROOT_PART
[ -n "$ROOT_PART" ] || { echo "A partition name is required." >&2; exit 1; }
case "$ROOT_PART" in
    *[!a-z0-9_]*)
        echo "Use a short lowercase name." >&2
        exit 1
        ;;
    userdata|linuxboot|lenovocust|pstoredump|boot|boot_a|boot_b|dtbo|dtbo_a|dtbo_b|vbmeta|vbmeta_a|vbmeta_b|vbmeta_system|vbmeta_system_a|vbmeta_system_b|persist|fsg|fsc|modemst1|modemst2|metadata|super|xbl|xbl_a|xbl_b|abl|abl_a|abl_b|misc|frp|ddr|devinfo|logfs|splash|vendor_boot*|init_boot*|recovery*|tz*|hyp*|aop*|uefi*|keymaster*|devcfg*|modem*|dsp*)
        echo "$ROOT_PART is not a Linux rootfs target." >&2
        exit 1
        ;;
esac

echo
echo "Fedora - Lenovo Yoga Tab Plus (lapis) — multiboot"
echo "  silicium.img           -> boot_a"
echo "  fedora_esp_multiboot.raw -> pstoredump"
echo "  fedora_linuxboot.raw   -> linuxboot"
echo "  fedora_rootfs.raw      -> $ROOT_PART"
echo "  erase dtbo_a"
echo "  vbmeta_stock.img       -> vbmeta_a, verity and verification off"
echo
echo "userdata is not written. Slot B, dtbo_b, vbmeta_b, and lenovocust are not written."
read -r -p "Type yes to flash: " answer
[ "$answer" = "yes" ] || { echo "Cancelled."; exit 1; }

require_one_fastboot_device
require_product_lapis
slot=$(current_slot) || exit 1
if [ "$slot" = "b" ]; then
    echo "current-slot is b. userdata is not written."
fi
verify_checksums silicium.img vbmeta_stock.img fedora_esp_multiboot.raw fedora_linuxboot.raw fedora_rootfs.raw
require_partition_fits vbmeta_a vbmeta_stock.img
require_partition_fits boot_a silicium.img
require_partition_fits pstoredump fedora_esp_multiboot.raw
require_partition_fits linuxboot fedora_linuxboot.raw
require_partition_fits "$ROOT_PART" fedora_rootfs.raw
require_one_fastboot_device
require_product_lapis
[[ $(current_slot) == "$slot" ]] || { echo "Slot changed" >&2; exit 1; }
target_fastboot flash boot_a silicium.img
target_fastboot flash pstoredump fedora_esp_multiboot.raw
target_fastboot flash linuxboot fedora_linuxboot.raw
target_fastboot flash "$ROOT_PART" fedora_rootfs.raw
target_fastboot erase dtbo_a
target_fastboot --disable-verity --disable-verification flash vbmeta_a vbmeta_stock.img
MFLASH
chmod +x "$OUTPUT_DIR/flash-multiboot.sh"

echo "=== Writing build metadata ==="
cat > "$OUTPUT_DIR/BUILDINFO.txt" <<EOF
desktop=$VARIANT
date=$DATE
kernel=${KERNEL_VER:-unknown}
hostname=lapis
root_label=$ROOTFS_LABEL
boot_label=$BOOT_LABEL
linuxboot_label=$LINUXBOOT_LABEL
esp_label=$ESP_LABEL
cmdline=$CMDLINE
silicium_sha256=$SILICIUM_SHA256
vbmeta_sha256=$VBMETA_SHA256
EOF

echo "=== Generating checksums ==="
(
    cd "$OUTPUT_DIR"
    sha256sum \
        silicium.img \
        vbmeta_stock.img \
        fedora_esp.raw \
        fedora_esp_multiboot.raw \
        fedora_boot.raw \
        fedora_linuxboot.raw \
        fedora_rootfs.raw \
        flash.sh \
        flash-multiboot.sh \
        BUILDINFO.txt > SHA256SUMS
)

echo "=== Creating ZIP archive ==="
(cd "$OUTPUT_DIR" && zip -r "../$IMAGE_NAME.zip" .)

echo ""
echo "=== Done! ==="
echo "Output: $OUTPUT_DIR/"
echo "ZIP:    $REPO_ROOT/output/$IMAGE_NAME.zip"
