#!/bin/bash
set -eux

if [ -n "${LAPIS_FIRSTBOOT_DM:-}" ]; then
    FIRSTBOOT_DM="$LAPIS_FIRSTBOOT_DM"
elif rpm -q plasma-login-manager &>/dev/null; then
    FIRSTBOOT_DM=plasmalogin
elif rpm -q gdm &>/dev/null; then
    FIRSTBOOT_DM=gdm
elif rpm -q sddm &>/dev/null; then
    FIRSTBOOT_DM=sddm
else
    FIRSTBOOT_DM=gdm
fi

first_existing_file() {
    local candidate
    for candidate in "$@"; do
        if [ -f "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

remove_regular_users() {
    # GNOME Initial Setup only runs when there are no local users with UID >= 1000.
    if [ ! -f /etc/passwd ]; then
        return 0
    fi
    while IFS=: read -r _pw_user _ _pw_uid _; do
        case "$_pw_uid" in
            ''|*[!0-9]*) continue ;;
        esac
        if [ "$_pw_uid" -ge 1000 ] && [ "$_pw_uid" -lt 65534 ]; then
            echo "Removing pre-created user '$_pw_user' (uid $_pw_uid) so GNOME initial setup can run..."
            userdel -r "$_pw_user" 2>/dev/null || userdel "$_pw_user" 2>/dev/null || true
        fi
    done < /etc/passwd
}

enable_gnome_initial_setup() {
    remove_regular_users

    install -d /var/lib/AccountsService/users
    cat > /var/lib/AccountsService/users/root <<'EOF'
[User]
SystemAccount=true
EOF

    install -d /etc/gdm
    cat > /etc/gdm/custom.conf <<'EOF'
# GDM configuration storage

[daemon]
InitialSetupEnable=True
#WaylandEnable=false

[security]

[xdmcp]

[chooser]

[debug]
#Enable=true
EOF
    rm -f /etc/gdm/custom.conf.d/10-firstboot-autologin.conf
    rm -f /root/.config/autostart/lapis-firstboot-setup.desktop
    rm -f /usr/local/bin/lapis-firstboot-setup
    rm -f /var/lib/lapis-firstboot/needs-setup /etc/lapis-firstboot-dm

    # GNOME uses gnome-initial-setup. Mask Taidan if a leftover unit is present.
    systemctl disable --now taidan.service 2>/dev/null || true
    systemctl mask taidan.service 2>/dev/null || true

    passwd -l root
    install -d /etc/sudoers.d
    cat > /etc/sudoers.d/wheel <<'EOF'
%wheel ALL=(ALL) ALL
EOF
    chmod 440 /etc/sudoers.d/wheel
}

# GNOME: native gnome-initial-setup via GDM (same as openSUSE-lapis).
# Root stays locked on every variant. Plasma and Cutefish autologin an
# unprivileged temporary setup account (lapis-setup) whose sole privilege is a
# scoped root helper that creates the real account, removes lapis-setup, and
# reboots.
if [ "$FIRSTBOOT_DM" = gdm ] && rpm -q gnome-initial-setup &>/dev/null; then
    enable_gnome_initial_setup
    exit 0
fi

install -d /usr/local/libexec
install -Dm755 /dev/stdin /usr/local/libexec/lapis-firstboot-apply <<'APPLY_EOF'
#!/bin/sh
set -eu

STATE_DIR=/var/lib/lapis-firstboot
SENTINEL="$STATE_DIR/needs-setup"
SETUP_USER=lapis-setup
DEFAULT_SHELL="/bin/bash"
LAPIS_FIRSTBOOT_DM="$(cat /etc/lapis-firstboot-dm 2>/dev/null || printf '%s' sddm)"

[ "$(id -u)" -eq 0 ] || exit 1
[ -f "$SENTINEL" ] || exit 0

if [ "${1:-}" = "--abort" ]; then
    case "$LAPIS_FIRSTBOOT_DM" in
        plasmalogin) systemctl restart --no-block plasmalogin.service ;;
        sddm) systemctl restart --no-block sddm.service ;;
        gdm) systemctl restart --no-block gdm.service ;;
    esac
    exit 0
fi

IFS= read -r username || exit 1
IFS= read -r fullname || exit 1
IFS= read -r hostname || exit 1
IFS= read -r password || exit 1

printf '%s' "$username" | grep -Eq '^[a-z_][a-z0-9_-]*$' || exit 1
[ "$username" != "root" ] && [ "$username" != "$SETUP_USER" ] || exit 1
! id "$username" >/dev/null 2>&1 || exit 1
if [ -n "$fullname" ] && printf '%s' "$fullname" | LC_ALL=C grep -q '[[:cntrl:]:]'; then
    exit 1
fi
printf '%s' "$hostname" | grep -Eq '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$' || exit 1
[ -n "$password" ] || exit 1

if [ -n "$fullname" ]; then
    useradd -m -G wheel -s "$DEFAULT_SHELL" -c "$fullname" "$username"
else
    useradd -m -G wheel -s "$DEFAULT_SHELL" "$username"
fi

printf '%s:%s\n' "$username" "$password" | chpasswd
passwd -l root
printf '%s\n' "$hostname" > /etc/hostname
cat > /etc/hosts <<HOSTS
127.0.0.1 localhost
::1 localhost
127.0.1.1 $hostname.localdomain $hostname
HOSTS

case "$LAPIS_FIRSTBOOT_DM" in
    plasmalogin) rm -f /etc/plasmalogin.conf.d/10-firstboot-autologin.conf /etc/plasmalogin.conf.d/05-default-session.conf ;;
    sddm) rm -f /etc/sddm.conf.d/10-firstboot-autologin.conf ;;
    gdm) rm -f /etc/gdm/custom.conf.d/10-firstboot-autologin.conf ;;
esac

rm -f /etc/sudoers.d/99-lapis-firstboot "$SENTINEL" /etc/lapis-firstboot-dm
rm -f "/home/$SETUP_USER/.config/autostart/lapis-firstboot-setup.desktop"
usermod -L -e 1 -s /usr/sbin/nologin "$SETUP_USER" 2>/dev/null || true

cat > /etc/systemd/system/lapis-firstboot-cleanup.service <<'CLEANUP_EOF'
[Unit]
Description=Remove temporary Lapis first-boot setup account
After=local-fs.target

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'userdel -r lapis-setup 2>/dev/null || true; rm -rf /var/lib/lapis-firstboot /usr/local/bin/lapis-firstboot-setup /usr/local/libexec/lapis-firstboot-apply /etc/systemd/system/multi-user.target.wants/lapis-firstboot-cleanup.service /etc/systemd/system/lapis-firstboot-cleanup.service'

[Install]
WantedBy=multi-user.target
CLEANUP_EOF
mkdir -p /etc/systemd/system/multi-user.target.wants
ln -sf ../lapis-firstboot-cleanup.service /etc/systemd/system/multi-user.target.wants/lapis-firstboot-cleanup.service

systemctl reboot
APPLY_EOF

install -Dm755 /dev/stdin /usr/local/bin/lapis-firstboot-setup <<'SETUP_EOF'
#!/bin/sh
set -eu

TITLE="Fedora Lapis Setup"
STATE_DIR=/var/lib/lapis-firstboot
SENTINEL="$STATE_DIR/needs-setup"
LOCK_FILE="${XDG_RUNTIME_DIR:-/tmp}/lapis-firstboot.lock"
DEFAULT_HOSTNAME="lapis"
LAPIS_FIRSTBOOT_DM="$(cat /etc/lapis-firstboot-dm 2>/dev/null || printf '%s' gdm)"

[ -f "$SENTINEL" ] || exit 0

exec 9>"$LOCK_FILE"
holding_lock=0
abort_setup_desktop() {
    if [ "$holding_lock" != 1 ] || [ ! -f "$SENTINEL" ]; then
        return 0
    fi
    sudo -n /usr/local/libexec/lapis-firstboot-apply --abort || true
}
trap abort_setup_desktop EXIT
flock -n 9 || exit 0
holding_lock=1

dialog_backend() {
    case "$LAPIS_FIRSTBOOT_DM" in
        plasmalogin|sddm)
            if command -v kdialog >/dev/null 2>&1; then
                printf '%s\n' kdialog
                return 0
            fi
            if command -v zenity >/dev/null 2>&1; then
                printf '%s\n' zenity
                return 0
            fi
            ;;
        *)
            if command -v zenity >/dev/null 2>&1; then
                printf '%s\n' zenity
                return 0
            fi
            if command -v kdialog >/dev/null 2>&1; then
                printf '%s\n' kdialog
                return 0
            fi
            ;;
    esac
    return 1
}

prompt_info() {
    message="$1"
    case "$(dialog_backend)" in
        zenity) zenity --info --title "$TITLE" --text "$message" >/dev/null 2>&1 || return 1 ;;
        kdialog) kdialog --title "$TITLE" --msgbox "$message" >/dev/null 2>&1 || return 1 ;;
    esac
}

prompt_error() {
    message="$1"
    case "$(dialog_backend)" in
        zenity) zenity --error --title "$TITLE" --text "$message" >/dev/null 2>&1 || true ;;
        kdialog) kdialog --title "$TITLE" --error "$message" >/dev/null 2>&1 || true ;;
    esac
}

trim_whitespace() {
    printf '%s' "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

prompt_required_text() {
    prompt="$1"
    default_value="${2:-}"
    while :; do
        case "$(dialog_backend)" in
            zenity) answer="$(zenity --entry --title "$TITLE" --text "$prompt" --entry-text "$default_value" 2>/dev/null)" || return 1 ;;
            kdialog) answer="$(kdialog --title "$TITLE" --inputbox "$prompt" "$default_value" 2>/dev/null)" || return 1 ;;
        esac
        answer="$(trim_whitespace "$answer")"
        if [ -n "$answer" ]; then printf '%s\n' "$answer"; return 0; fi
        prompt_error "This field cannot be empty."
    done
}

prompt_optional_text() {
    prompt="$1"
    default_value="${2:-}"
    case "$(dialog_backend)" in
        zenity) answer="$(zenity --entry --title "$TITLE" --text "$prompt" --entry-text "$default_value" 2>/dev/null)" || return 1 ;;
        kdialog) answer="$(kdialog --title "$TITLE" --inputbox "$prompt" "$default_value" 2>/dev/null)" || return 1 ;;
    esac
    trim_whitespace "$answer"
}

prompt_password() {
    prompt="$1"
    while :; do
        case "$(dialog_backend)" in
            zenity) password="$(zenity --entry --title "$TITLE" --text "$prompt" --hide-text 2>/dev/null)" || return 1 ;;
            kdialog) password="$(kdialog --title "$TITLE" --password "$prompt" 2>/dev/null)" || return 1 ;;
        esac
        [ -n "$password" ] || { prompt_error "Password cannot be empty."; continue; }
        case "$(dialog_backend)" in
            zenity) confirmation="$(zenity --entry --title "$TITLE" --text "Confirm the password." --hide-text 2>/dev/null)" || return 1 ;;
            kdialog) confirmation="$(kdialog --title "$TITLE" --password "Confirm the password." 2>/dev/null)" || return 1 ;;
        esac
        [ "$password" = "$confirmation" ] || { prompt_error "Passwords do not match. Please try again."; continue; }
        printf '%s\n' "$password"
        return 0
    done
}

valid_fullname() {
    if printf '%s' "$1" | LC_ALL=C grep -q '[[:cntrl:]:]'; then
        return 1
    fi
    return 0
}
valid_username() { printf '%s' "$1" | grep -Eq '^[a-z_][a-z0-9_-]*[$]?$'; }
valid_hostname() { printf '%s' "$1" | grep -Eq '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$'; }

dialog_backend >/dev/null || { echo "lapis-firstboot-setup: zenity or kdialog is required." >&2; holding_lock=0; exit 1; }

while :; do
    prompt_info "Welcome to Fedora for Lenovo Yoga Tab Plus.

This first-boot setup will create your user account, set the hostname, and then reboot into the normal login screen." || { sleep 1; continue; }
    fullname="$(prompt_optional_text 'Full name (optional):' '')" || { sleep 1; continue; }
    if [ -n "$fullname" ] && ! valid_fullname "$fullname"; then
        prompt_error "Full name cannot contain ':' or control characters."
        continue
    fi
    username="$(prompt_required_text 'Username:' '')" || { sleep 1; continue; }
    username="$(printf '%s' "$username" | tr '[:upper:]' '[:lower:]')"
    valid_username "$username" || { prompt_error "Invalid username."; continue; }
    if [ "$username" = "root" ] || [ "$username" = "lapis-setup" ] || id "$username" >/dev/null 2>&1; then
        prompt_error "User '$username' is reserved or already exists."
        continue
    fi
    hostname="$(prompt_required_text 'Hostname:' "$DEFAULT_HOSTNAME")" || { sleep 1; continue; }
    hostname="$(printf '%s' "$hostname" | tr '[:upper:]' '[:lower:]')"
    valid_hostname "$hostname" || { prompt_error "Invalid hostname."; continue; }
    password="$(prompt_password "Password for $username:")" || { sleep 1; continue; }
    break
done

holding_lock=0
trap - EXIT

prompt_info "Setup complete.

User '$username' will be created, the hostname set to '$hostname', and the system will now reboot." || true

printf '%s\n%s\n%s\n%s\n' "$username" "$fullname" "$hostname" "$password" | \
    sudo -n /usr/local/libexec/lapis-firstboot-apply
SETUP_EOF

if ! id lapis-setup >/dev/null 2>&1; then
    useradd -m -s /bin/bash -c "Lapis First Boot Setup" lapis-setup
fi
passwd -l lapis-setup

case "$FIRSTBOOT_DM" in
    plasmalogin)
        SESSION_FILE="$(first_existing_file \
            /usr/share/wayland-sessions/plasmawayland.desktop \
            /usr/share/wayland-sessions/plasma.desktop \
            /usr/share/xsessions/plasma.desktop \
        )"
        SESSION_NAME="$(basename "$SESSION_FILE")"

        install -d /etc/plasmalogin.conf.d
        cat > /etc/plasmalogin.conf.d/05-default-session.conf <<EOF
[Sessions]
DefaultSession=$SESSION_NAME
EOF
        cat > /etc/plasmalogin.conf.d/10-firstboot-autologin.conf <<EOF
[Autologin]
User=lapis-setup
Session=$SESSION_NAME
Relogin=false
EOF
        ;;
    sddm)
        SESSION_FILE="$(first_existing_file \
            /usr/share/wayland-sessions/plasmawayland.desktop \
            /usr/share/wayland-sessions/plasma.desktop \
            /usr/share/xsessions/plasma.desktop \
        )"
        SESSION_NAME="$(basename "$SESSION_FILE" .desktop)"

        install -d /etc/sddm.conf.d
        cat > /etc/sddm.conf.d/10-firstboot-autologin.conf <<EOF
[Autologin]
User=lapis-setup
Session=$SESSION_NAME
Relogin=false
EOF
        ;;
    gdm)
        SESSION_FILE="$(first_existing_file \
            /usr/share/wayland-sessions/cutefish-wayland.desktop \
            /usr/share/wayland-sessions/gnome.desktop \
            /usr/share/xsessions/gnome.desktop \
            /usr/share/xsessions/gnome-xorg.desktop \
        )"
        SESSION_NAME="$(basename "$SESSION_FILE" .desktop)"

        install -d /etc/gdm/custom.conf.d
        cat > /etc/gdm/custom.conf.d/10-firstboot-autologin.conf <<EOF
[daemon]
AutomaticLoginEnable=True
AutomaticLogin=lapis-setup
DefaultSession=$SESSION_NAME
EOF
        ;;
    *)
        echo "Unknown display manager: $FIRSTBOOT_DM" >&2
        exit 1
        ;;
esac

printf '%s\n' "$FIRSTBOOT_DM" > /etc/lapis-firstboot-dm

install -d -m 755 /home/lapis-setup/.config/autostart
chown lapis-setup:lapis-setup /home/lapis-setup/.config /home/lapis-setup/.config/autostart
install -Dm644 /dev/stdin /home/lapis-setup/.config/autostart/lapis-firstboot-setup.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=Fedora Lapis First Boot Setup
Exec=sh -lc 'sleep 1; exec /usr/local/bin/lapis-firstboot-setup'
NoDisplay=true
EOF

install -d /var/lib/lapis-firstboot
: > /var/lib/lapis-firstboot/needs-setup

passwd -l root

install -d /etc/sudoers.d
cat > /etc/sudoers.d/wheel <<'EOF'
%wheel ALL=(ALL) ALL
EOF
chmod 440 /etc/sudoers.d/wheel

cat > /etc/sudoers.d/99-lapis-firstboot <<'EOF'
lapis-setup ALL=(root) NOPASSWD: /usr/local/libexec/lapis-firstboot-apply, /usr/local/libexec/lapis-firstboot-apply --abort
EOF
chmod 440 /etc/sudoers.d/99-lapis-firstboot
