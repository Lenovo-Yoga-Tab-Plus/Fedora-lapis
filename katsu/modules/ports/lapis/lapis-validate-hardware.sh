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

kernel_has_module() {
    local rel="$1" name="$2"
    local dir="/usr/lib/modules/$rel"
    local us="${name//-/_}" hy="${name//_/-}" found
    if [ -f "$dir/modules.builtin" ] &&
        grep -Eq "/(${us}|${hy})\\.ko$" "$dir/modules.builtin"; then
        return 0
    fi
    found="$(find "$dir" -type f \( \
        -name "${us}.ko" -o -name "${us}.ko.xz" -o -name "${us}.ko.zst" -o -name "${us}.ko.gz" -o \
        -name "${hy}.ko" -o -name "${hy}.ko.xz" -o -name "${hy}.ko.zst" -o -name "${hy}.ko.gz" \
        \) -print -quit)"
    [ -n "$found" ]
}

echo "Validating lapis kernel, modules, and initramfs..."
assert_file /boot/Image
assert_file /boot/dtbs/qcom/sm8650-lenovo-tb520fu.dtb
assert_file /boot/initramfs-linux-lapis.img
INITRAMFS_BYTES="$(stat -c '%s' /boot/initramfs-linux-lapis.img)"
if [ "$INITRAMFS_BYTES" -lt 262144 ] || [ "$INITRAMFS_BYTES" -gt 67108864 ]; then
    echo "Unexpected initramfs size: ${INITRAMFS_BYTES} bytes" >&2
    exit 1
fi

if [ -f /usr/share/kernel/lenovo-lapis/kernel.release ]; then
    KERNVER="$(tr -d '\n' < /usr/share/kernel/lenovo-lapis/kernel.release)"
else
    KERNVER="$(find /usr/lib/modules -mindepth 1 -maxdepth 1 -type d -printf '%f\n' -quit)"
fi
if [ -z "$KERNVER" ] || [ ! -d "/usr/lib/modules/$KERNVER" ]; then
    echo "Missing kernel modules directory for '${KERNVER:-unknown}'" >&2
    exit 1
fi

for MODULE_CONF in \
    /usr/lib/modules-load.d/lapis.conf \
    /usr/lib/modules-load.d/waydroid.conf
do
    assert_file "$MODULE_CONF"
    while read -r mod; do
        case "$mod" in
            ''|\#*) continue ;;
        esac
        if ! kernel_has_module "$KERNVER" "$mod"; then
            echo "kernel-lapis $KERNVER has no module named $mod (listed in $MODULE_CONF)" >&2
            exit 1
        fi
    done < "$MODULE_CONF"
done

KERNEL_CFG="/boot/config-${KERNVER}"
assert_file "$KERNEL_CFG"
if ! grep -q '^CONFIG_DRM_MSM=y$' "$KERNEL_CFG"; then
    echo "kernel-lapis must build CONFIG_DRM_MSM into the kernel" >&2
    exit 1
fi
for opt in CONFIG_PSI CONFIG_ANDROID_BINDER_IPC CONFIG_ANDROID_BINDERFS; do
    if ! grep -q "^${opt}=y$" "$KERNEL_CFG"; then
        echo "kernel-lapis must enable $opt for Waydroid" >&2
        exit 1
    fi
done
if ! grep -q '^CONFIG_ANDROID_BINDER_DEVICES=""$' "$KERNEL_CFG"; then
    echo "kernel-lapis must leave CONFIG_ANDROID_BINDER_DEVICES empty for binderfs" >&2
    exit 1
fi

echo "Validating lapis audio, cameras, and configs..."
assert_file /usr/share/alsa/ucm2/conf.d/sm8650/Lenovo-TB520FU.conf
assert_file /usr/share/alsa/ucm2/Lenovo/TB520FU/HiFi.conf
assert_file /usr/lib/systemd/system/hexagonrpcd-adsp-sensorspd.service
assert_file /usr/lib/systemd/system/qrtr-ns.service
assert_file /usr/lib/udev/rules.d/90-lapis-wifi-regdom.rules
assert_file /usr/share/glib-2.0/schemas/zz-lapis-extensions.gschema.override
assert_file /usr/share/glib-2.0/schemas/99-lapis-sensors.gschema.override
assert_file /usr/share/wireplumber/wireplumber.conf.d/50-lapis-libcamera-only.conf

# Check the installed audio stack on both desktops.
for file in \
    /usr/lib64/lapis/pipewire-0.3/libpipewire-module-protocol-pulse.so \
    /usr/lib/systemd/user/pipewire-pulse.service.d/60-lapis.conf \
    /usr/share/wireplumber/scripts/monitors/lapis-alsa.lua \
    /usr/share/wireplumber/wireplumber.conf.d/lapis-audio.conf; do
    if [ ! -s "$file" ]; then
        echo "Missing Lapis audio file $file" >&2
        exit 1
    fi
done
if [ -e "/usr/lib/systemd/user/org.gnome.Shell@.service.d/20-lapis-audio.conf" ] ||
    [ "$(readlink "/etc/systemd/user/org.gnome.Shell-disable-extensions.service" || true)" = /dev/null ]; then
    echo "Obsolete GNOME session overrides are present" >&2
    exit 1
fi

rpm -q pipewire-plugin-libcamera >/dev/null || {
    echo "pipewire-plugin-libcamera is not installed" >&2
    exit 1
}
rpm -q libcamera libcamera-ipa >/dev/null || {
    echo "libcamera / libcamera-ipa is not installed" >&2
    exit 1
}
LIBCAM_EPOCH="$(rpm -q --qf '%{EPOCH}' libcamera)"
LIBCAM_SUMMARY="$(rpm -q --qf '%{SUMMARY}' libcamera)"
case "$LIBCAM_EPOCH" in
    ''|'(none)'|*[!0-9]*)
        echo "Installed libcamera is not the patched Epoch>=1 build (Epoch='${LIBCAM_EPOCH}', Summary='${LIBCAM_SUMMARY}')" >&2
        exit 1
        ;;
esac
if [ "$LIBCAM_EPOCH" -lt 1 ] || ! printf '%s\n' "$LIBCAM_SUMMARY" | grep -qiE 'TB520FU|Patched libcamera|lapis'; then
    echo "Installed libcamera does not match patched lapis build (Epoch='${LIBCAM_EPOCH}', Summary='${LIBCAM_SUMMARY}')" >&2
    exit 1
fi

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

desktop_validated=0
if [ -f /etc/gdm/custom.conf ] || rpm -q gdm >/dev/null 2>&1; then
    echo "Validating GNOME initial setup..."
    desktop_validated=1
    systemctl is-enabled gdm.service >/dev/null || {
        echo "gdm.service is not enabled" >&2
        exit 1
    }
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

if rpm -q plasma-login-manager >/dev/null 2>&1 || rpm -q sddm >/dev/null 2>&1; then
    echo "Validating Plasma display manager and first-boot..."
    desktop_validated=1
    if rpm -q plasma-login-manager >/dev/null 2>&1; then
        systemctl is-enabled plasmalogin.service >/dev/null || {
            echo "plasmalogin.service is not enabled" >&2
            exit 1
        }
        assert_file /etc/plasmalogin.conf.d/10-firstboot-autologin.conf
        assert_file /usr/lib/systemd/user/plasma-login.service.d/20-lapis-display.conf
    else
        systemctl is-enabled sddm.service >/dev/null || {
            echo "sddm.service is not enabled" >&2
            exit 1
        }
        assert_file /etc/sddm.conf.d/10-firstboot-autologin.conf
    fi
    if [ ! -x /usr/bin/kdialog ]; then
        echo "kdialog is missing on Plasma image" >&2
        exit 1
    fi
    if [ ! -x /usr/local/bin/lapis-firstboot-setup ]; then
        echo "lapis-firstboot-setup is missing on Plasma image" >&2
        exit 1
    fi
    assert_file /var/lib/lapis-firstboot/needs-setup
    assert_file /root/.config/autostart/lapis-firstboot-setup.desktop
    assert_file /etc/lapis-firstboot-dm
    assert_file /etc/environment.d/90-plasma-keyboard.conf
    assert_file /etc/xdg/kwinrc
fi

if [ "$desktop_validated" -eq 0 ]; then
    echo "Neither GNOME (gdm) nor Plasma (plasmalogin/sddm) was detected" >&2
    exit 1
fi

echo "Validating sensors, modem stub, fingerprint, and services..."
assert_file /usr/lib/systemd/system/iio-sensor-proxy.service.d/lapis-sensor-proxy.conf
grep -q '^RestrictAddressFamilies=' /usr/lib/systemd/system/iio-sensor-proxy.service.d/lapis-sensor-proxy.conf || {
    echo "Sensor proxy still has Fedora's address-family lockdown" >&2
    exit 1
}
assert_file /usr/lib/systemd/system/rmtfs.service.d/no-modem.conf
assert_file /usr/share/polkit-1/rules.d/40-lapis-fprint.rules
if [ ! -x /usr/lib/lapis-fingerprint/bin/gf_probe ]; then
    echo "Missing /usr/lib/lapis-fingerprint/bin/gf_probe" >&2
    exit 1
fi
assert_file /usr/lib/lapis-fingerprint/lib/libfprint-2.so.2
assert_file /usr/lib/systemd/system/fprintd.service.d/90-lapis-fingerprint.conf
assert_file /usr/lib/systemd/system/lapis-qtee.service
assert_file /usr/lib/systemd/system/lapis-ssc-resume.service
grep -q with-fingerprint /etc/authselect/authselect.conf || {
    echo "Fingerprint login is locked off" >&2
    exit 1
}
for cmdline_file in /etc/cmdline /boot/cmdline.txt; do
    assert_file "$cmdline_file"
    grep -q mem_sleep_default=s2idle "$cmdline_file" || {
        echo "$cmdline_file is missing mem_sleep_default=s2idle" >&2
        exit 1
    }
    grep -q plymouth.force-scale=2 "$cmdline_file" || {
        echo "$cmdline_file is missing plymouth.force-scale=2" >&2
        exit 1
    }
    grep -q qcom_scm.drop_uefi_rpmb_listener=1 "$cmdline_file" || {
        echo "$cmdline_file is missing qcom_scm.drop_uefi_rpmb_listener=1" >&2
        exit 1
    }
done
grep -q '^DeviceScale=2' /etc/plymouth/plymouthd.conf || {
    echo "Plymouth DeviceScale is not 2" >&2
    exit 1
}
if [ "$(systemctl is-enabled sshd.service 2>/dev/null || true)" = "enabled" ]; then
    echo "sshd.service must be disabled on public images" >&2
    exit 1
fi
if [ "$(systemctl is-enabled NetworkManager-wait-online.service 2>/dev/null || true)" != "masked" ]; then
    echo "NetworkManager-wait-online.service must be masked" >&2
    exit 1
fi
systemctl is-enabled systemd-timesyncd.service >/dev/null || {
    echo "systemd-timesyncd.service is not enabled" >&2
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
