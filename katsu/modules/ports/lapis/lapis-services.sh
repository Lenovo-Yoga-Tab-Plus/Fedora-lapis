#!/bin/bash
set -x

systemctl enable gdm.service

systemctl enable sshd NetworkManager iwd bluetooth systemd-resolved systemd-timesyncd

mkdir -p /etc/NetworkManager/conf.d
cat > /etc/NetworkManager/conf.d/wifi-iwd.conf <<'EOF'
[device]
wifi.backend=iwd
EOF

systemctl enable tuned tuned-ppd

systemctl enable qrtr-ns.service || true
systemctl enable hexagonrpcd-adsp-sensorspd.service || true
systemctl enable iio-sensor-proxy.service || true
systemctl enable mnt-persist.mount || true
systemctl enable lapis-hardware-mac.service || true
systemctl enable lapis-charge.service || true
# mark-boot-successful.service ships enabled from lapis-utils.
systemctl enable mark-boot-successful.service || true
systemctl enable lapis-qtee.service || true
