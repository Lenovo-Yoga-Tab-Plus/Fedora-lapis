#!/usr/bin/env bash
# Exercise the generated installers with a fake fastboot and tiny images.
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
OUTPUT_DIR=$d OUT=$d
sed -n '/^cat > .*flash.sh.*FLASH/,$p' scripts/post-process-image.sh | sed '/^MFLASH$/q' > "$d/generate"
source "$d/generate"
cd "$d"
cat > fastboot <<'MOCK'
#!/usr/bin/env bash
set -eu
if [[ $1 == devices ]]; then
    if [[ $scenario == swap && -f seen ]]; then echo 'other fastboot'
    else echo 'original fastboot'; fi
    touch seen
    exit
fi
[[ $1 == -s && $2 == original ]] || { touch unpinned; exit 1; }
shift 2
if [[ $1 == getvar ]]; then
    case $2 in
        product) echo 'product: lapis' ;;
        current-slot)
            if [[ $scenario == slot && -e checked ]]; then echo 'current-slot: b'
            else echo 'current-slot: a'; fi
            touch checked ;;
        partition-size:vbmeta_a) [[ $scenario != missing ]] && echo "$2: 0x100" ;;
        partition-size:linuxboot) echo "$2: 0x100" ;;
        *) echo "$2: 0x100" ;;
    esac
else
    echo "$*" >> writes
fi
MOCK
chmod +x fastboot
export PATH="$d:$PATH" scenario
for img in silicium.img vbmeta_stock.img {fedora,endeavouros}_{boot,linuxboot,esp,esp_multiboot,rootfs}.raw; do
    echo x > "$img"
done
sha256sum *.raw *.img > SHA256SUMS
for script in flash.sh flash-multiboot.sh; do
    answers=$'yes\nlinuxboot'
    [[ $script != flash-multiboot.sh ]] || answers=$'linuxroot\nyes'
    scenario=valid
    partitions=(fedora_esp.raw fedora_boot.raw)
    if [[ $script == flash-multiboot.sh ]]; then
        partitions=(fedora_esp_multiboot.raw fedora_linuxboot.raw)
    fi
    for image in silicium.img vbmeta_stock.img fedora_rootfs.raw "${partitions[@]}"; do
        for fault in missing duplicate; do
            rm -f writes
            sha256sum *.raw *.img | awk -v image="$image" -v fault="$fault" '
                $2 != image { print }
                $2 == image && fault == "duplicate" { print; print }
            ' > SHA256SUMS
            if bash "$script" <<< "$answers" >log 2>&1 || [[ -e writes ]]; then
                echo "$script accepted $fault checksum for $image" >&2
                exit 1
            fi
            grep -Fq "entry for $image" log
        done
    done
    sha256sum *.raw *.img > SHA256SUMS
    for scenario in swap missing slot valid; do
        rm -f seen checked writes unpinned
        if bash "$script" <<< "$answers" >log 2>&1; then
            [[ $scenario == valid && $(wc -l < writes) == 6 ]]
        else
            [[ $scenario != valid && ! -e writes ]] || { cat log; exit 1; }
        fi
        [[ ! -e unpinned ]]
    done
done
