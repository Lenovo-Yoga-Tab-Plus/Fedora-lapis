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
ESP_LABEL="FEDORALAPIS"
DTB_NAME="sm8650-lenovo-tb520fu.dtb"
CMDLINE="root=LABEL=$ROOTFS_LABEL rw rootwait boot=LABEL=$BOOT_LABEL console=tty0 quiet splash plymouth.force-scale=2 mem_sleep_default=s2idle"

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

cleanup() {
    umount "$MNT/boot" 2>/dev/null || true
    umount "$MNT" 2>/dev/null || true
    umount "$BOOT_MNT" 2>/dev/null || true
    umount "$ESP_MNT" 2>/dev/null || true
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

KERNEL_VER=$(find "$MNT/usr/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | head -n 1)
echo "Kernel version: $KERNEL_VER"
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

cat > "$ROOT_MNT/etc/fstab" <<EOF
LABEL=$ROOTFS_LABEL /     ext4 defaults,x-systemd.growfs 0 1
LABEL=$BOOT_LABEL    /boot ext4 defaults 0 2
EOF

mkdir -p "$ROOT_MNT/boot/grub"
cat > "$ROOT_MNT/boot/grub/grub.cfg" <<EOF
search --no-floppy --label --set=boot $BOOT_LABEL
set prefix=(\$boot)/grub2
configfile (\$boot)/grub2/grub.cfg
EOF
printf '%s\n' "$CMDLINE" > "$ROOT_MNT/etc/cmdline"

umount "$ROOT_MNT"
rmdir "$ROOT_MNT"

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
INITRAMFS="$MNT/boot/initramfs-$KERNEL_VER.img"
INITRAMFS_STABLE="initramfs-linux-lapis.img"

if [ -z "$KERNEL_IMAGE" ] || [ ! -f "$KERNEL_IMAGE" ]; then
    echo "ERROR: uncompressed kernel Image not found under $MNT/boot" >&2
    ls -la "$MNT/boot/" >&2 || true
    exit 1
fi

cp "$KERNEL_IMAGE" "$BOOT_MNT/Image"
[ -n "$KERNEL_IMAGE_GZ" ] && [ -f "$KERNEL_IMAGE_GZ" ] && cp "$KERNEL_IMAGE_GZ" "$BOOT_MNT/Image.gz"
if [ -f "$INITRAMFS" ]; then
    cp "$INITRAMFS" "$BOOT_MNT/initramfs-$KERNEL_VER.img"
    cp "$INITRAMFS" "$BOOT_MNT/$INITRAMFS_STABLE"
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

initramfs_rel=""
if [ -f "$BOOT_MNT/$INITRAMFS_STABLE" ]; then
    initramfs_rel="$INITRAMFS_STABLE"
fi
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

if [ ! -d "$ESP_MNT/EFI/fedora" ]; then
    for efi_src in \
        "$MNT/boot/efi/EFI/fedora" \
        "$MNT/boot/efi/EFI/BOOT" \
        "$MNT/usr/lib/shim" \
        "$MNT/usr/lib/grub/arm64-efi"; do
        [ -d "$efi_src" ] || continue
        mkdir -p "$ESP_MNT/EFI/fedora" "$ESP_MNT/EFI/BOOT"
        for efi_file in shimaa64.efi grubaa64.efi mmaa64.efi; do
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
write_uefi_csv "$ESP_MNT/EFI/fedora/BOOTAA64.CSV" "shimaa64.efi" "Fedora" "Fedora Lapis"
write_uefi_csv "$ESP_MNT/EFI/BOOT/BOOTAA64.CSV" "BOOTAA64.EFI" "Fedora" "Fedora Lapis"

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

fastboot devices | grep -q . || { echo "No fastboot device." >&2; exit 1; }
fastboot flash boot_a silicium.img
fastboot flash pstoredump fedora_esp.raw
fastboot flash lenovocust fedora_boot.raw
fastboot flash userdata fedora_rootfs.raw
fastboot erase dtbo_a
fastboot --disable-verity --disable-verification flash vbmeta_a vbmeta_stock.img
FLASH
chmod +x "$OUTPUT_DIR/flash.sh"

cat > "$OUTPUT_DIR/flash-multiboot.sh" <<'MFLASH'
#!/usr/bin/env bash
# Multiboot. The root image goes to LINUX_NAME from sgdisk -c.
# userdata is not written. The boot filesystem goes to linuxboot.
set -euo pipefail
cd "$(dirname "$0")"

read -r -p "Rootfs partition name (LINUX_NAME): " ROOT_PART
[ -n "$ROOT_PART" ] || { echo "A partition name is required." >&2; exit 1; }
case "$ROOT_PART" in
    *[!a-z0-9_]*)
        echo "Use a short lowercase name." >&2
        exit 1
        ;;
    userdata|linuxboot|lenovocust|pstoredump|boot|boot_a|boot_b|dtbo|dtbo_a|dtbo_b|vbmeta|vbmeta_a|vbmeta_b|vbmeta_system|vbmeta_system_a|vbmeta_system_b|persist|fsg|fsc|modemst1|modemst2|metadata|super|xbl|xbl_a|xbl_b|abl|abl_a|abl_b)
        echo "$ROOT_PART is not a Linux rootfs target." >&2
        exit 1
        ;;
esac

echo
echo "Fedora - Lenovo Yoga Tab Plus (lapis) — multiboot"
echo "  silicium.img      -> boot_a"
echo "  fedora_esp.raw    -> pstoredump"
echo "  fedora_linuxboot.raw -> linuxboot"
echo "  fedora_rootfs.raw -> $ROOT_PART"
echo "  erase dtbo_a"
echo "  vbmeta_stock.img  -> vbmeta_a, verity and verification off"
echo
echo "userdata is not written. Slot B, dtbo_b, vbmeta_b, and lenovocust are not written."
read -r -p "Type yes to flash: " answer
[ "$answer" = "yes" ] || { echo "Cancelled."; exit 1; }

fastboot devices | grep -q . || { echo "No fastboot device." >&2; exit 1; }
fastboot flash boot_a silicium.img
fastboot flash pstoredump fedora_esp.raw
fastboot flash linuxboot fedora_linuxboot.raw
fastboot flash "$ROOT_PART" fedora_rootfs.raw
fastboot erase dtbo_a
fastboot --disable-verity --disable-verification flash vbmeta_a vbmeta_stock.img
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
