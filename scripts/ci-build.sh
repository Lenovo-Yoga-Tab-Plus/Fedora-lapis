#!/bin/bash
set -euo pipefail

REPO_ROOT="/build"
BUILD_GIT_REV="${BUILD_GIT_REV:-unknown}"
KATSU_DIR="$REPO_ROOT/katsu/modules/ports/lapis"
KATSU_IMAGE="$REPO_ROOT/katsu-work/image/katsu.img"
if [ -z "${LAPIS_REPO_URL:-}" ]; then
    LAPIS_REPO_URL="https://lenovo-yoga-tab-plus.github.io/lapis-pkgs/repo/ultramarine/"
fi

VARIANTS="${BUILD_VARIANTS:-gnome plasma cutefish}"

echo "=============================================="
echo " Fedora for Lenovo Yoga Tab Plus (lapis)"
echo " CI Build Pipeline"
echo " Rev: $BUILD_GIT_REV"
echo " Variants: $VARIANTS"
echo " Repo: $LAPIS_REPO_URL"
echo "=============================================="
echo

# Same URL rewrite as build-all.sh. Restore the tracked files on the way out
# so a run against a git checkout does not leave the sed behind.
TRACKED_REPO_FILES=(
    "$KATSU_DIR/repodir/lapis-pkgs.repo"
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
python3 - "$LAPIS_REPO_URL" \
    "$KATSU_DIR/repodir/lapis-pkgs.repo" \
    "$KATSU_DIR/lapis-dnf-repo.sh" <<'PY'
import pathlib, sys
url = sys.argv[1]
for arg in sys.argv[2:]:
    p = pathlib.Path(arg)
    lines = [f"baseurl={url}" if line.startswith("baseurl=") else line
             for line in p.read_text().splitlines()]
    p.write_text("\n".join(lines) + "\n")
PY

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
    VARIANT_NAME="$variant" "$REPO_ROOT/scripts/post-process-image.sh" "$KATSU_IMAGE"
done

echo ""
echo "=== Summarize output ==="
ls -lhR "$REPO_ROOT/output/" 2>/dev/null || true

echo ""
echo "=============================================="
echo " Build complete!"
echo "=============================================="
