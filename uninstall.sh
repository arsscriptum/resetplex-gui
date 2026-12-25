#!/usr/bin/env bash
#
# uninstall.sh — undo install.sh (the backend on mini) and, if present,
# install-desktop.sh (the workstation icon). Removes only what they created.
# The repo itself and ~/.local/bin/resetplex.sh are left alone.
#
#   ./uninstall.sh                 remove whatever is installed here
#   ./uninstall.sh --keep-config   leave ~/.config/resetplex-gui/env in place
#
set -euo pipefail

APP_ID="resetplex-gui"
UNIT="${APP_ID}.service"
UNIT_PATH="/etc/systemd/system/$UNIT"
APACHE_CONF="/etc/apache2/conf-available/${APP_ID}.conf"
KEEP_CONFIG=0

while [ $# -gt 0 ]; do
    case "$1" in
        --keep-config) KEEP_CONFIG=1; shift ;;
        -h|--help) sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) printf 'unknown option: %s\n' "$1" >&2; exit 2 ;;
    esac
done

SUDO=""
[ "$(id -u)" -ne 0 ] && SUDO="sudo"

DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
CONF_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
if command -v xdg-user-dir >/dev/null 2>&1; then
    DESKTOP_DIR="$(xdg-user-dir DESKTOP)"
else
    DESKTOP_DIR="$HOME/Desktop"
fi
[ -n "$DESKTOP_DIR" ] || DESKTOP_DIR="$HOME/Desktop"

# ----------------------------------------------------- backend (this host)

if [ -f "$UNIT_PATH" ]; then
    $SUDO systemctl disable --now "$UNIT" >/dev/null 2>&1 || true
    $SUDO rm -fv "$UNIT_PATH"
    $SUDO systemctl daemon-reload || true
fi

# An older install used a systemd *user* unit; clean that up too.
if [ -f "$CONF_HOME/systemd/user/$UNIT" ]; then
    if command -v systemctl >/dev/null 2>&1 && [ -n "${XDG_RUNTIME_DIR:-}" ]; then
        systemctl --user disable --now "$UNIT" >/dev/null 2>&1 || true
    fi
    rm -fv "$CONF_HOME/systemd/user/$UNIT"
    systemctl --user daemon-reload >/dev/null 2>&1 || true
fi

if [ -f "$APACHE_CONF" ]; then
    $SUDO a2disconf "$APP_ID" >/dev/null 2>&1 || true
    $SUDO rm -fv "$APACHE_CONF"
    if $SUDO apache2ctl configtest >/dev/null 2>&1; then
        $SUDO systemctl reload apache2 || true
    fi
fi

# ------------------------------------------------- desktop icon (optional)

rm -fv "$DESKTOP_DIR/${APP_ID}.desktop" \
       "$DATA_HOME/applications/${APP_ID}.desktop" \
       "$DATA_HOME/icons/hicolor/scalable/apps/${APP_ID}.svg" \
       "$HOME/.local/bin/$APP_ID" 2>/dev/null || true

command -v update-desktop-database >/dev/null 2>&1 \
    && update-desktop-database "$DATA_HOME/applications" >/dev/null 2>&1 || true
command -v gtk-update-icon-cache >/dev/null 2>&1 \
    && gtk-update-icon-cache -f -t "$DATA_HOME/icons/hicolor" >/dev/null 2>&1 || true

# ----------------------------------------------------------------- config

if [ "$KEEP_CONFIG" -eq 0 ]; then
    rm -fv "$CONF_HOME/$APP_ID/env" 2>/dev/null || true
    rmdir "$CONF_HOME/$APP_ID" 2>/dev/null || true
fi

printf 'removed.\n'
