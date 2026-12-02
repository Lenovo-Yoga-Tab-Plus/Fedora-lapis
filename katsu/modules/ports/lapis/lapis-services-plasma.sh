#!/bin/bash
set -x

systemctl enable plasmalogin.service

# Fedora's default profile locks fingerprint login off, so Settings hides the row.
if ! authselect current | grep -q with-fingerprint; then
	authselect enable-feature with-fingerprint
fi

systemctl enable sshd NetworkManager bluetooth systemd-resolved systemd-timesyncd

mkdir -p /etc/NetworkManager/conf.d
rm -f /etc/NetworkManager/conf.d/wifi-iwd.conf
cat > /etc/NetworkManager/conf.d/wifi.conf <<'EOF'
[device]
wifi.backend=wpa_supplicant
EOF

systemctl enable tuned tuned-ppd

systemctl enable qrtr-ns.service || exit 1
systemctl enable hexagonrpcd-adsp-sensorspd.service || exit 1
systemctl enable iio-sensor-proxy.service || exit 1
systemctl enable mnt-persist.mount || true
systemctl enable lapis-hardware-mac.service || true
systemctl enable lapis-usb-gadget.service || exit 1
systemctl enable lapis-adbd.service || exit 1
systemctl enable lapis-charge.service || true
# mark-boot-successful.service ships enabled from lapis-utils.
systemctl enable mark-boot-successful.service || true

mkdir -p /etc/environment.d
cat > /etc/environment.d/90-plasma-keyboard.conf <<EOF
KWIN_IM_SHOW_ALWAYS=1
PLASMA_KEYBOARD_USE_QT_LAYOUTS=1
EOF
