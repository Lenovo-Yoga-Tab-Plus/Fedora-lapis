#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../katsu/modules/ports/lapis"
export GNUPGHOME
GNUPGHOME=$(mktemp -d)
trap 'rm -rf "$GNUPGHOME"' EXIT
check() {
    local primary
    primary=$(gpg --batch --show-keys --with-colons "$1.asc" |
        awk -F: '$1=="pub"{pub=1} pub && $1=="fpr"{print $10; pub=0}')
    [[ $primary == "$2" ]]
}
check fedora45 4F50A6114CD5C6976A7F1179655A4B02F577861E
check terra45 C2AC02124AF114F086592E3C8DDE7D14C1C23D8C
check rpmfusion-free E9A491A3DE247814E7E067EAE06F8ECDD651FF2E
check rpmfusion-nonfree 79BDB88F9BBF73910FD4095B6A2AF96194843C65
for file in repodir/*.repo; do
    grep -qx 'gpgcheck=1' "$file"
    key=$(sed -n 's#^gpgkey=file:///build/katsu/modules/ports/lapis/##p' "$file")
    [[ -n $key && -s $key ]] || { echo "Missing build key for $file" >&2; exit 1; }
done
grep -qx 'repo_gpgcheck=1' repodir/terra.repo
if grep -q -- '--nogpgcheck' ../../../../Dockerfile; then exit 1; fi
