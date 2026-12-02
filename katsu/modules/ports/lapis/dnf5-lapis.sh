#!/bin/bash
# Katsu DNF wrapper. plymouth owns /etc/plymouth/plymouthd.conf, and
# lapis-configs 1.1-16 also shipped that path. Pull those two packages out of
# the main transaction and install them with --replacefiles. 1.1-17 no longer
# packages the file; this stays safe either way.
#
# Katsu invokes: dnf5 do -y --action=install --installroot=PATH pkgs...
set -euo pipefail

REAL=/usr/bin/dnf5
LAPIS_REPO_URL="${LAPIS_REPO_URL:-https://lenovo-yoga-tab-plus.github.io/lapis-pkgs/repo/ultramarine/}"

is_install=0
installroot=""
prev=""
filtered=()
deferred=()

for arg in "$@"; do
    case "$arg" in
        --installroot=*)
            installroot="${arg#--installroot=}"
            ;;
        --action=install)
            is_install=1
            ;;
        install|reinstall|in)
            is_install=1
            ;;
    esac
    if [ "$prev" = "--installroot" ]; then
        installroot="$arg"
    fi
    prev="$arg"
done

if [ "$is_install" -eq 0 ]; then
    exec "$REAL" "$@"
fi

for arg in "$@"; do
    case "$arg" in
        lapis-configs|lapis-metapkg)
            deferred+=("$arg")
            ;;
        *)
            filtered+=("$arg")
            ;;
    esac
done

"$REAL" "${filtered[@]}"

if [ ${#deferred[@]} -eq 0 ]; then
    exit 0
fi
if [ -z "$installroot" ]; then
    echo "dnf5-lapis: deferred ${deferred[*]} but no --installroot" >&2
    exit 1
fi
if rpm --root "$installroot" -q lapis-configs >/dev/null 2>&1 &&
   rpm --root "$installroot" -q lapis-metapkg >/dev/null 2>&1; then
    exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
"$REAL" -y download --destdir "$tmp" --nogpgcheck \
    --repofrompath "lapis,${LAPIS_REPO_URL}" \
    --setopt=lapis.gpgcheck=0 \
    lapis-configs lapis-metapkg
shopt -s nullglob
rpms=("$tmp"/*.rpm)
shopt -u nullglob
if [ ${#rpms[@]} -eq 0 ]; then
    echo "dnf5-lapis: no RPMs downloaded for lapis-configs/lapis-metapkg" >&2
    exit 1
fi
rpm --root "$installroot" -Uvh --replacefiles "${rpms[@]}"
