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
assert_file /boot/initramfs-linux-lapis.img
assert_file /usr/share/alsa/ucm2/conf.d/sm8650/Lenovo-TB520FU.conf
assert_file /usr/share/alsa/ucm2/Lenovo/TB520FU/HiFi.conf
assert_file /usr/lib/systemd/system/hexagonrpcd-adsp-sensorspd.service
assert_file /usr/lib/systemd/system/qrtr-ns.service

if ! [ -x /usr/bin/hexagonrpcd ]; then
    echo "Missing hexagonrpcd" >&2
    exit 1
fi
if ! [ -x /usr/bin/qrtr-ns ]; then
    echo "Missing qrtr-ns. Fedora qrtr replaced the lapis package." >&2
    exit 1
fi
if ! grep -q '/var/lib/lapis-ssc/root' /usr/lib/systemd/system/hexagonrpcd-adsp-sensorspd.service; then
    echo "hexagonrpcd is not the lapis sensor service." >&2
    exit 1
fi
assert_file /var/lib/lapis-ssc/root/sensors/sns_reg.conf
assert_file /var/lib/lapis-ssc/root/dsp/adsp/sns_tppe.so
assert_file /var/lib/lapis-ssc/root/sensors/persist/registry/sns_reg_version
if [ ! -d /var/lib/lapis-ssc/root/sensors/config ]; then
    echo "SSC sensor config directory is missing" >&2
    exit 1
fi

echo "Validating lapis firmware..."
assert_firmware /usr/lib/firmware/qcom/sm8650/lenovo/tb520fu/adsp.mbn
assert_firmware /usr/lib/firmware/qcom/sm8650/lenovo/tb520fu/cdsp.mbn
assert_firmware /usr/lib/firmware/ath12k/WCN7850/hw2.0/tb520fu/amss.bin
assert_firmware /usr/lib/firmware/ath12k/WCN7850/hw2.0/tb520fu/m3.bin
assert_firmware /usr/lib/firmware/ath12k/WCN7850/hw2.0/tb520fu/regdb.bin
assert_firmware /usr/lib/firmware/ath12k/WCN7850/hw2.0/board.bin
assert_firmware /usr/lib/firmware/novatek/novatek_ts_tianma_fw.bin
assert_firmware /usr/lib/firmware/novatek/novatek_ts_boe_fw.bin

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
    root_lock=$(LC_ALL=C passwd -S root | awk '{ print $2 }')
    case "$root_lock" in
        L|LK) ;;
        *)
            echo "root password is not locked" >&2
            exit 1
            ;;
    esac
fi

echo "Validating sensors, modem stub, and fingerprint..."
assert_file /usr/lib/systemd/system/iio-sensor-proxy.service.d/lapis-sensor-proxy.conf
grep -q '^RestrictAddressFamilies=' /usr/lib/systemd/system/iio-sensor-proxy.service.d/lapis-sensor-proxy.conf || {
    echo "Sensor proxy still has Fedora's address-family lockdown" >&2
    exit 1
}
assert_file /usr/lib/systemd/system/rmtfs.service.d/no-modem.conf
assert_file /usr/share/polkit-1/rules.d/40-lapis-fprint.rules
assert_file /usr/lib/lapis-fingerprint/qsee_listener_dereg.ko
assert_file /usr/lib/systemd/system/lapis-qtee.service
assert_file /usr/lib/systemd/system/lapis-ssc-resume.service
grep -q with-fingerprint /etc/authselect/authselect.conf || {
    echo "Fingerprint login is locked off" >&2
    exit 1
}
grep -q mem_sleep_default=s2idle /etc/cmdline || {
    echo "Kernel cmdline is missing mem_sleep_default=s2idle" >&2
    exit 1
}
grep -q plymouth.force-scale=2 /etc/cmdline || {
    echo "Kernel cmdline is missing plymouth.force-scale=2" >&2
    exit 1
}
grep -q qcom_scm.drop_uefi_rpmb_listener=1 /etc/cmdline || {
    echo "Kernel cmdline is missing qcom_scm.drop_uefi_rpmb_listener=1" >&2
    exit 1
}
grep -q '^DeviceScale=2' /etc/plymouth/plymouthd.conf || {
    echo "Plymouth DeviceScale is not 2" >&2
    exit 1
}
systemctl is-enabled lapis-qtee.service >/dev/null || {
    echo "lapis-qtee.service is not enabled" >&2
    exit 1
}
systemctl is-enabled lapis-gk-state.service >/dev/null || {
    echo "lapis-gk-state.service is not enabled" >&2
    exit 1
}
systemctl is-enabled lapis-ssc-resume.service >/dev/null || {
    echo "lapis-ssc-resume.service is not enabled" >&2
    exit 1
}

echo "Hardware validation passed."
