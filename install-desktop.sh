#!/usr/bin/env bash
#
# install-desktop.sh — put a "Reset Plex" icon on a workstation's desktop.
# It is a thin client: the backend runs on mini (see ./install.sh), this only
# opens the dashboard or pokes its HTTP API.
#
# Installs, all under $HOME, no sudo:
#
#   ~/.config/resetplex-gui/desktop-env                 the dashboard URL
#   ~/.local/share/icons/.../resetplex-gui.svg          the icon
#   ~/.local/share/applications/resetplex-gui.desktop   app-grid launcher
#   ~/Desktop/resetplex-gui.desktop                     the desktop icon
#   ~/.local/bin/resetplex-gui                          CLI shortcut (symlink)
#
# Left-click opens the dashboard; right-click -> "Reset Plex now" runs a reset
# without opening a window.
#
#   ./install-desktop.sh                       default URL http://mini:81/
#   ./install-desktop.sh --url http://10.0.0.111:81/
#   ./uninstall.sh                             remove it
#
set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
APP_ID="resetplex-gui"
URL="http://mini:81/"

C_OK=""; C_INFO=""; C_WARN=""; C_ERR=""; C_RESET=""
if [ -t 1 ]; then
    C_RESET=$'\033[0m'; C_INFO=$'\033[0;36m'; C_OK=$'\033[0;32m'
    C_WARN=$'\033[0;33m'; C_ERR=$'\033[0;31m'
fi
info() { printf '%s==>%s %s\n' "$C_INFO" "$C_RESET" "$*"; }
ok()   { printf '%s  ok%s %s\n' "$C_OK"   "$C_RESET" "$*"; }
warn() { printf '%swarn%s %s\n' "$C_WARN" "$C_RESET" "$*"; }
die()  { printf '%s err%s %s\n' "$C_ERR"  "$C_RESET" "$*" >&2; exit 1; }

usage() { sed -n '2,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
    case "$1" in
        --url)     URL="${2:?--url needs a value}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *)         die "unknown option: $1 (try --help)" ;;
    esac
done

case "$URL" in
    http://*|https://*) ;;
    *) die "--url must start with http:// or https:// (got '$URL')" ;;
esac
case "$URL" in
    */) ;;
    *)  URL="$URL/" ;;
esac

[ -f "$REPO_DIR/bin/${APP_ID}-launch" ] || die "bin/${APP_ID}-launch is missing"
[ -f "$REPO_DIR/icons/${APP_ID}.svg" ] || die "icons/${APP_ID}.svg is missing"

DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
CONF_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
APP_DIR="$DATA_HOME/applications"
ICON_DIR="$DATA_HOME/icons/hicolor/scalable/apps"
CONF_DIR="$CONF_HOME/$APP_ID"
BIN_DIR="$HOME/.local/bin"

if command -v xdg-user-dir >/dev/null 2>&1; then
    DESKTOP_DIR="$(xdg-user-dir DESKTOP)"
else
    DESKTOP_DIR="$HOME/Desktop"
fi
[ -n "$DESKTOP_DIR" ] || DESKTOP_DIR="$HOME/Desktop"

mkdir -p "$APP_DIR" "$ICON_DIR" "$CONF_DIR" "$BIN_DIR" "$DESKTOP_DIR"

LAUNCHER="$REPO_DIR/bin/${APP_ID}-launch"
chmod +x "$LAUNCHER"

# ----------------------------------------------------------------- config

info "writing $CONF_DIR/desktop-env"
cat > "$CONF_DIR/desktop-env" <<EOF
# Where the resetplex-gui backend answers. Read by $LAUNCHER.
RESETPLEX_URL=$URL
EOF
ok "dashboard URL: $URL"

# ------------------------------------------------------------------- icon

info "installing icon"
install -m 0644 "$REPO_DIR/icons/${APP_ID}.svg" "$ICON_DIR/${APP_ID}.svg"
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
    gtk-update-icon-cache -f -t "$DATA_HOME/icons/hicolor" >/dev/null 2>&1 || true
fi
ok "$ICON_DIR/${APP_ID}.svg"

# --------------------------------------------------------------- launcher

ln -sfn "$LAUNCHER" "$BIN_DIR/$APP_ID"
ok "$BIN_DIR/$APP_ID -> $LAUNCHER"
case ":$PATH:" in
    *":$BIN_DIR:"*) ;;
    *) warn "$BIN_DIR is not on PATH, the 'resetplex-gui' command will not resolve" ;;
esac

# ----------------------------------------------------------- desktop entry

DESKTOP_FILE="$APP_DIR/${APP_ID}.desktop"
info "writing $DESKTOP_FILE"
cat > "$DESKTOP_FILE" <<EOF
[Desktop Entry]
Type=Application
Version=1.0
Name=Reset Plex
GenericName=Plex reset
Comment=Stop and start Plex on mini, then wait until it reports RUNNING
Icon=$APP_ID
Exec="$LAUNCHER" open
Terminal=false
Categories=Network;RemoteAccess;
Keywords=plex;reset;restart;mini;media;
StartupNotify=true
Actions=ResetNow;Status;

[Desktop Action ResetNow]
Name=Reset Plex now
Icon=$APP_ID
Exec="$LAUNCHER" reset

[Desktop Action Status]
Name=Open the dashboard
Icon=$APP_ID
Exec="$LAUNCHER" open
EOF
chmod 0755 "$DESKTOP_FILE"

if command -v desktop-file-validate >/dev/null 2>&1; then
    desktop-file-validate "$DESKTOP_FILE" \
        && ok "desktop entry validates" \
        || warn "desktop-file-validate complained (see above); the icon usually still works"
fi
if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "$APP_DIR" >/dev/null 2>&1 || true
fi

# ------------------------------------------------------------ desktop icon

DESKTOP_ICON="$DESKTOP_DIR/${APP_ID}.desktop"
info "placing the icon in $DESKTOP_DIR"
install -m 0755 "$DESKTOP_FILE" "$DESKTOP_ICON"

# GNOME 42+ (Desktop Icons NG) refuses to run a launcher that is not marked
# trusted; without this it shows up as a text file.
if command -v gio >/dev/null 2>&1; then
    if gio set "$DESKTOP_ICON" "metadata::trusted" true 2>/dev/null; then
        ok "marked trusted"
    else
        warn "could not mark it trusted — right-click it and choose 'Allow Launching'"
    fi
else
    warn "gio not found — right-click the icon and choose 'Allow Launching'"
fi
ok "$DESKTOP_ICON"

# ------------------------------------------------------------------ verify

if command -v curl >/dev/null 2>&1; then
    code="$(curl -sS -m 5 -o /dev/null -w '%{http_code}' "${URL}api/actions/resetplex/state" 2>/dev/null || echo 000)"
    if [ "$code" = "200" ]; then
        ok "backend answers at ${URL}api/actions/resetplex/state"
    else
        warn "${URL}api/actions/resetplex/state -> $code (run ./install.sh on mini)"
    fi
fi

printf '\n'
ok "installed"
cat <<EOF

  Desktop icon : $DESKTOP_ICON
  App grid     : search for "Reset Plex"
  Terminal     : resetplex-gui [open|reset]
  Dashboard    : $URL
  Settings     : $CONF_DIR/desktop-env
  Remove       : $REPO_DIR/uninstall.sh

If the desktop icon still looks like a plain file, right-click it and choose
"Allow Launching" (GNOME asks once per launcher).
EOF
