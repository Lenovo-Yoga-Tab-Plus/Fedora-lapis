#!/bin/bash
set -eux

systemctl enable gdm.service

# Fedora's default profile locks fingerprint login off, so Settings hides the row.
if ! authselect current | grep -q with-fingerprint; then
	authselect enable-feature with-fingerprint
fi
grep -q with-fingerprint /etc/authselect/authselect.conf

systemctl enable NetworkManager bluetooth systemd-resolved systemd-timesyncd
# Public images leave sshd disabled (matches EndeavourOS and security policy).
systemctl disable sshd.service || true
# Do not block boot waiting for Wi-Fi on a tablet.
systemctl mask NetworkManager-wait-online.service

mkdir -p /etc/NetworkManager/conf.d
rm -f /etc/NetworkManager/conf.d/wifi-iwd.conf
cat > /etc/NetworkManager/conf.d/wifi.conf <<'EOF'
[connection]
wifi.cloned-mac-address=preserve

[device]
wifi.backend=wpa_supplicant
wifi.scan-rand-mac-address=no
EOF

systemctl enable tuned tuned-ppd

systemctl enable qrtr-ns.service
systemctl enable hexagonrpcd-adsp-sensorspd.service
systemctl enable iio-sensor-proxy.service
systemctl enable lapis-ssc-resume.service
systemctl enable mnt-persist.mount || true
systemctl enable lapis-hardware-mac.service || true
systemctl enable lapis-usb-gadget.service
# Stays installed, and does not start until /etc/lapis/adbd-allow exists.
systemctl enable lapis-adbd.service
systemctl enable lapis-charge.service || true
# mark-boot-successful.service ships in lapis-utils. --skip-unavailable must
# not hide a missing package: the slot retry counter hits 0 without this unit.
rpm -q lapis-utils >/dev/null
systemctl enable mark-boot-successful.service
systemctl enable lapis-qtee.service
systemctl enable lapis-gk-state.service || true

# Lapis uses a static grub.cfg without grubenv; mark-boot-successful.service
# already handles A/B slot marking via lapis-slot.
mkdir -p /etc/systemd/user
ln -sf /dev/null /etc/systemd/user/grub-boot-success.timer
ln -sf /dev/null /etc/systemd/user/grub-boot-success.service
