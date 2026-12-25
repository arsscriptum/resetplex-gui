#!/usr/bin/env bash
#
# uninstall.sh — undo install.sh. Removes only what it installed, under $HOME.
# The repo itself, your ssh config and anything on mini are left alone.
#
#   ./uninstall.sh            remove the icon, launcher and service
#   ./uninstall.sh --keep-config   leave ~/.config/resetplex-gui/env in place
#
set -euo pipefail

APP_ID="resetplex-gui"
UNIT="${APP_ID}.service"
KEEP_CONFIG=0

while [ $# -gt 0 ]; do
    case "$1" in
        --keep-config) KEEP_CONFIG=1; shift ;;
        -h|--help) sed -n '2,9p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) printf 'unknown option: %s\n' "$1" >&2; exit 2 ;;
    esac
done

DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
CONF_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
if command -v xdg-user-dir >/dev/null 2>&1; then
    DESKTOP_DIR="$(xdg-user-dir DESKTOP)"
else
    DESKTOP_DIR="$HOME/Desktop"
fi
[ -n "$DESKTOP_DIR" ] || DESKTOP_DIR="$HOME/Desktop"

if command -v systemctl >/dev/null 2>&1 && [ -n "${XDG_RUNTIME_DIR:-}" ]; then
    systemctl --user disable --now "$UNIT" >/dev/null 2>&1 || true
fi

rm -fv "$CONF_HOME/systemd/user/$UNIT" \
       "$DESKTOP_DIR/${APP_ID}.desktop" \
       "$DATA_HOME/applications/${APP_ID}.desktop" \
       "$DATA_HOME/icons/hicolor/scalable/apps/${APP_ID}.svg" \
       "$HOME/.local/bin/$APP_ID"

if [ "$KEEP_CONFIG" -eq 0 ]; then
    rm -fv "$CONF_HOME/$APP_ID/env"
    rmdir "$CONF_HOME/$APP_ID" 2>/dev/null || true
fi

if command -v systemctl >/dev/null 2>&1 && [ -n "${XDG_RUNTIME_DIR:-}" ]; then
    systemctl --user daemon-reload || true
fi
command -v update-desktop-database >/dev/null 2>&1 \
    && update-desktop-database "$DATA_HOME/applications" >/dev/null 2>&1 || true
command -v gtk-update-icon-cache >/dev/null 2>&1 \
    && gtk-update-icon-cache -f -t "$DATA_HOME/icons/hicolor" >/dev/null 2>&1 || true

printf 'removed. Linger (loginctl disable-linger %s) was left as it was.\n' "$USER"
