#!/bin/bash
set -eux

install -d /etc/yum.repos.d
if [ -n "${LAPIS_REPO_GPGKEY:-}" ]; then
    install -Dm644 /dev/stdin /etc/yum.repos.d/lapis-pkgs.repo <<EOF
[lapis-pkgs]
name=Lapis Packages for the Lenovo Yoga Tab Plus
baseurl=https://lenovo-yoga-tab-plus.github.io/lapis-pkgs/repo/ultramarine/
enabled=1
gpgcheck=1
repo_gpgcheck=1
gpgkey=${LAPIS_REPO_GPGKEY}
skip_if_unavailable=True
EOF
else
    install -Dm644 /dev/stdin /etc/yum.repos.d/lapis-pkgs.repo <<'EOF'
[lapis-pkgs]
name=Lapis Packages for the Lenovo Yoga Tab Plus
baseurl=https://lenovo-yoga-tab-plus.github.io/lapis-pkgs/repo/ultramarine/
enabled=1
gpgcheck=0
skip_if_unavailable=True
EOF
fi

# fedora-repos and terra-release install their own repo files after the
# build repos. Keep qrtr and hexagonrpc available only from lapis-pkgs,
# and keep Fedora's kernel* packages out of /boot, including on a later
# dnf upgrade. lapis-pkgs.repo is not rewritten, so kernel-lapis stays.
python3 - <<'PY'
import pathlib
root = pathlib.Path("/etc/yum.repos.d")
wanted = ("qrtr", "hexagonrpc", "libcamera*", "kernel*")
for path in sorted(root.glob("*.repo")):
    if path.name == "lapis-pkgs.repo":
        continue
    lines = path.read_text().splitlines()
    out = []
    in_section = False
    has_exclude = False
    section = []

    def flush():
        global section, has_exclude, in_section
        if in_section and not has_exclude:
            section.append("excludepkgs=" + " ".join(wanted))
        out.extend(section)
        section = []
        has_exclude = False

    for line in lines:
        if line.startswith("[") and line.endswith("]"):
            flush()
            in_section = True
            section = [line]
            continue
        if in_section and line.startswith("excludepkgs="):
            pkgs = line.split("=", 1)[1].replace(",", " ").split()
            for name in wanted:
                if name not in pkgs:
                    pkgs.append(name)
            section.append("excludepkgs=" + " ".join(pkgs))
            has_exclude = True
            continue
        if in_section:
            section.append(line)
        else:
            out.append(line)
    flush()
    path.write_text("\n".join(out) + "\n")
PY
