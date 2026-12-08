#!/bin/bash
set -eux

systemctl enable plasmalogin.service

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

mkdir -p /etc/environment.d
cat > /etc/environment.d/90-plasma-keyboard.conf <<EOF
KWIN_IM_SHOW_ALWAYS=1
PLASMA_KEYBOARD_USE_QT_LAYOUTS=1
EOF

# VirtualKeyboardMode=2 keeps the on-screen keyboard available when the folio
# keyboard is attached. This applies to the desktop and to the login screen,
# whose kwin is started with --inputmethod plasma-keyboard.
mkdir -p /etc/xdg
cat > /etc/xdg/kwinrc <<'EOF'
[Wayland]
InputMethod=/usr/share/applications/org.kde.plasma.keyboard.desktop
VirtualKeyboardMode=2
EOF

# Plasma Login does not read sddm.conf. The greeter is a Qt client of its own
# kwin. The panel is about 270 dpi, and without an explicit factor the login
# UI draws at 1x. Scale 2 matches the Plasma default. HiDPI scaling stays off
# so the factor is not applied twice.
mkdir -p /usr/lib/systemd/user/plasma-login.service.d
cat > /usr/lib/systemd/user/plasma-login.service.d/20-lapis-display.conf <<'EOF'
[Service]
Environment=QT_SCALE_FACTOR=2
Environment=QT_ENABLE_HIGHDPI_SCALING=0
EOF
