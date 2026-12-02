#!/bin/bash
set -eux

install -d /etc/yum.repos.d
install -Dm644 /dev/stdin /etc/yum.repos.d/lapis-pkgs.repo <<'EOF'
[lapis-pkgs]
name=Lapis Packages for the Lenovo Yoga Tab Plus
baseurl=https://lenovo-yoga-tab-plus.github.io/lapis-pkgs/repo/ultramarine/
enabled=1
gpgcheck=0
skip_if_unavailable=True
EOF
