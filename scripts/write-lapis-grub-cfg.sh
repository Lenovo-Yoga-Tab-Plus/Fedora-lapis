#!/bin/bash
# Generate GRUB config for the lapis boot partition.
# Usage: write-lapis-grub-cfg.sh <output> <boot_label> <cmdline> <kernel_rel> <initramfs_rel> [dtb_rel ...]
set -euo pipefail

out="$1"
boot_label="$2"
cmdline="$3"
kernel_rel="$4"
initramfs_rel="$5"
shift 5
dtb_rels=("$@")

if [ ${#dtb_rels[@]} -eq 0 ]; then
    echo "write-lapis-grub-cfg: no DTB paths given" >&2
    exit 1
fi
if [ -z "$initramfs_rel" ]; then
    echo "write-lapis-grub-cfg: initramfs path is required" >&2
    exit 1
fi

{
    printf 'set default=0\n'
    printf 'set timeout=15\n\n'
    printf 'insmod part_gpt\n'
    printf 'insmod ext2\n'
    printf 'insmod gzio\n\n'
    printf 'search --no-floppy --label %s --set=root\n\n' "$boot_label"

    for dtb_rel in "${dtb_rels[@]}"; do
        dtb_name="$(basename "$dtb_rel" .dtb)"
        case "$dtb_name" in
            sm8650-lenovo-tb520fu) title="NT36532" ;;
            sm8650-lenovo-tb520fu-simplefb) title="SimpleFB" ;;
            sm8650-lenovo-tb520fu-kms) title="KMS" ;;
            *) title="$dtb_name" ;;
        esac

        printf 'menuentry "Fedora (Yoga Tab Plus) - %s" {\n' "$title"
        printf '    linux /%s %s\n' "$kernel_rel" "$cmdline"
        printf '    initrd /%s\n' "$initramfs_rel"
        printf '    devicetree /%s\n' "$dtb_rel"
        printf '}\n\n'
    done
} > "$out"
