#!/bin/bash
set -eux

assert_file() {
    if [ ! -f "$1" ]; then
        echo "Missing required file: $1" >&2
        exit 1
    fi
}

assert_firmware() {
    if [ -f "$1" ] || [ -f "${1}.xz" ] || [ -f "${1}.zst" ]; then
        return 0
    fi
    echo "Missing required firmware: $1" >&2
    exit 1
}

echo "Validating lapis kernel and audio..."
assert_file /boot/dtbs/qcom/sm8650-lenovo-tb520fu.dtb
assert_file /usr/share/alsa/ucm2/conf.d/sm8650/Lenovo-TB520FU.conf
assert_file /usr/share/alsa/ucm2/Lenovo/TB520FU/HiFi.conf
assert_file /usr/lib/systemd/system/hexagonrpcd-adsp-sensorspd.service
assert_file /usr/lib/systemd/system/qrtr-ns.service

if ! [ -x /usr/bin/hexagonrpcd ]; then
    echo "Missing hexagonrpcd" >&2
    exit 1
fi

echo "Validating lapis firmware..."
assert_firmware /usr/lib/firmware/qcom/sm8650/lenovo/tb520fu/adsp.mbn
assert_firmware /usr/lib/firmware/qcom/sm8650/lenovo/tb520fu/cdsp.mbn

if [ -f /etc/gdm/custom.conf ]; then
    echo "Validating GNOME initial setup..."
    rpm -q gnome-initial-setup &>/dev/null || {
        echo "gnome-initial-setup is not installed" >&2
        exit 1
    }
    grep -q '^InitialSetupEnable=True' /etc/gdm/custom.conf || {
        echo "GDM InitialSetupEnable is not True" >&2
        exit 1
    }
    if grep -q '^AutomaticLogin=root' /etc/gdm/custom.conf; then
        echo "GDM still autologins as root" >&2
        exit 1
    fi
    if [ ! -x /usr/libexec/gnome-initial-setup ]; then
        echo "gnome-initial-setup binary missing" >&2
        exit 1
    fi
fi

echo "Hardware validation passed."
