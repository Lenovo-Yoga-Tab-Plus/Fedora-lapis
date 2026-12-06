#!/bin/bash
# usb0 is the NCM gadget from lapis-usb-gadget. NetworkManager is the
# network service on this image, so the address lives in a keyfile.
# 172.16.42.1/24 is the address in lapis-configs' 10-usb0.network.
set -eux

install -d /usr/lib/NetworkManager/system-connections
install -Dm600 /dev/stdin /usr/lib/NetworkManager/system-connections/usb0.nmconnection <<'EOF'
[connection]
id=usb0
uuid=e4a1c0de-4242-401a-8b16-172164200001
type=ethernet
interface-name=usb0
autoconnect=true
autoconnect-priority=100

[ethernet]

[ipv4]
method=manual
address1=172.16.42.1/24
never-default=true
may-fail=true

[ipv6]
method=link-local

[proxy]
EOF

install -d /etc/NetworkManager/conf.d
cat > /etc/NetworkManager/conf.d/usb0.conf <<'EOF'
[device-usb0]
match-device=interface-name:usb0
managed=1
carrier-wait-timeout=0
EOF
