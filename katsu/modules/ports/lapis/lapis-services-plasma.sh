#!/bin/bash
set -x

systemctl enable plasmalogin.service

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

mkdir -p /etc/environment.d
cat > /etc/environment.d/90-plasma-keyboard.conf <<EOF
KWIN_IM_SHOW_ALWAYS=1
PLASMA_KEYBOARD_USE_QT_LAYOUTS=1
EOF
