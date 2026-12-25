#!/bin/bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KATSU_DIR="$REPO_ROOT/katsu/modules/ports/lapis"
KATSU_IMAGE="$REPO_ROOT/katsu-work/image/katsu.img"
if [ -z "${LAPIS_REPO_URL:-}" ]; then
    LAPIS_REPO_URL="https://lenovo-yoga-tab-plus.github.io/lapis-pkgs/repo/ultramarine/"
fi

VARIANTS="${1:-gnome plasma cutefish}"

echo "=============================================="
echo " Fedora for Lenovo Yoga Tab Plus (lapis)"
echo " Full build pipeline"
echo " Packages from: $LAPIS_REPO_URL"
echo " Variants: $VARIANTS"
echo "=============================================="
echo

# The repo URL is baked into files Katsu reads. Edit a copy of those
# bytes and put the tracked files back before this script exits.
TRACKED_REPO_FILES=(
    "$KATSU_DIR"/repodir/*.repo
    "$KATSU_DIR/lapis-dnf-repo.sh"
)
REPO_URL_BACKUP=$(mktemp -d)
restore_tracked_repo_files() {
    local src name
    for src in "${TRACKED_REPO_FILES[@]}"; do
        name=$(basename "$src")
        if [ -f "$REPO_URL_BACKUP/$name" ]; then
            cp -a "$REPO_URL_BACKUP/$name" "$src"
        fi
    done
    rm -rf "$REPO_URL_BACKUP"
}
for src in "${TRACKED_REPO_FILES[@]}"; do
    cp -a "$src" "$REPO_URL_BACKUP/$(basename "$src")"
done
trap restore_tracked_repo_files EXIT
if [[ ! "$LAPIS_REPO_URL" =~ ^(https?|file)://[^[:space:]]+$ ]]; then
    echo "ERROR: Invalid LAPIS_REPO_URL: $LAPIS_REPO_URL" >&2
    exit 1
fi
# Local Katsu runs outside the CI container. Point pinned keys at this checkout.
python3 - "$LAPIS_REPO_URL" "$KATSU_DIR" "${TRACKED_REPO_FILES[@]}" <<'PYTHON'
import pathlib, sys
url, root = sys.argv[1:3]
for arg in sys.argv[3:]:
    p = pathlib.Path(arg)
    text = p.read_text()
    if p.name in ("lapis-pkgs.repo", "lapis-dnf-repo.sh"):
        text = "".join(f"baseurl={url}\n" if line.startswith("baseurl=") else line
                       for line in text.splitlines(keepends=True))
    p.write_text(text.replace("file:///build/katsu/modules/ports/lapis/",
                              pathlib.Path(root).as_uri() + "/"))
PYTHON

for variant in $VARIANTS; do
    YAML="$KATSU_DIR/lapis-${variant}.yaml"
    if [ ! -f "$YAML" ]; then
        echo "SKIP: $YAML not found"
        continue
    fi

    echo ""
    echo "====== Building: $variant ======"

    echo "=== Phase 1: Build Katsu image ($variant) ==="
    rm -rf "$REPO_ROOT/katsu-work"
    python3 "$REPO_ROOT/scripts/with-terra.py" "$KATSU_DIR/terra45.asc" \
        katsu -o disk-image "$YAML"

    if [ ! -f "$KATSU_IMAGE" ]; then
        echo "ERROR: Katsu image not found at $KATSU_IMAGE"
        find "$REPO_ROOT/katsu-work" -type f 2>/dev/null || true
        exit 1
    fi
    echo "Image: $KATSU_IMAGE ($(du -h "$KATSU_IMAGE" | cut -f1))"

    echo "=== Phase 2: Post-process ($variant) ==="
    sudo VARIANT_NAME="$variant" "$REPO_ROOT/scripts/post-process-image.sh" "$KATSU_IMAGE"
done

echo ""
echo "=============================================="
echo " Build complete!"
echo " Flash with: output/fedora-lapis-*/flash.sh"
echo "=============================================="
