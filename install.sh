#!/usr/bin/env bash
#
# install.sh — put a "Reset Plex" icon on the GNOME desktop.
#
# Installs, all under $HOME, nothing with sudo:
#
#   ~/.config/resetplex-gui/env                         port/host/ssh target
#   ~/.local/share/icons/.../resetplex-gui.svg          the icon
#   ~/.local/share/applications/resetplex-gui.desktop   app-grid launcher
#   ~/Desktop/resetplex-gui.desktop                     the desktop icon
#   ~/.local/bin/resetplex-gui                          CLI shortcut (symlink)
#   ~/.config/systemd/user/resetplex-gui.service        the backend, enabled
#
# The icon opens the UI (starting the backend first if it is down).
# Right-click it -> "Reset Plex now" to run a reset without opening a window.
#
#   ./install.sh                     defaults (port 8099, ssh host mini)
#   ./install.sh --port 9000
#   ./install.sh --ssh-host mini --host 127.0.0.1
#   ./install.sh --no-service        skip the systemd unit
#   ./uninstall.sh                   remove it all
#
set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
APP_ID="resetplex-gui"
UNIT="${APP_ID}.service"

PORT=8099
LISTEN_HOST="0.0.0.0"
SSH_HOST="mini"
WITH_SERVICE=1

C_OK=""; C_INFO=""; C_WARN=""; C_ERR=""; C_RESET=""
if [ -t 1 ]; then
    C_RESET=$'\033[0m'; C_INFO=$'\033[0;36m'; C_OK=$'\033[0;32m'
    C_WARN=$'\033[0;33m'; C_ERR=$'\033[0;31m'
fi
info() { printf '%s==>%s %s\n' "$C_INFO" "$C_RESET" "$*"; }
ok()   { printf '%s  ok%s %s\n' "$C_OK"   "$C_RESET" "$*"; }
warn() { printf '%swarn%s %s\n' "$C_WARN" "$C_RESET" "$*"; }
die()  { printf '%s err%s %s\n' "$C_ERR"  "$C_RESET" "$*" >&2; exit 1; }

usage() { sed -n '2,28p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
    case "$1" in
        --port)      PORT="${2:?--port needs a value}"; shift 2 ;;
        --host)      LISTEN_HOST="${2:?--host needs a value}"; shift 2 ;;
        --ssh-host)  SSH_HOST="${2:?--ssh-host needs a value}"; shift 2 ;;
        --no-service) WITH_SERVICE=0; shift ;;
        -h|--help)   usage; exit 0 ;;
        *)           die "unknown option: $1 (try --help)" ;;
    esac
done

case "$PORT" in
    ''|*[!0-9]*) die "--port must be a number, got '$PORT'" ;;
esac

# ------------------------------------------------------------- preflight

[ -f "$REPO_DIR/server.js" ] || die "server.js not found next to install.sh"
[ -f "$REPO_DIR/bin/${APP_ID}-launch" ] || die "bin/${APP_ID}-launch is missing"
[ -f "$REPO_DIR/icons/${APP_ID}.svg" ] || die "icons/${APP_ID}.svg is missing"

NODE_BIN="$(command -v node || true)"
[ -n "$NODE_BIN" ] || die "node not found on PATH — install Node 18+ first"

NODE_MAJOR="$("$NODE_BIN" -p 'process.versions.node.split(".")[0]')"
[ "$NODE_MAJOR" -ge 18 ] || die "node 18+ required, found $("$NODE_BIN" -v)"
ok "node $("$NODE_BIN" -v) at $NODE_BIN"

DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
CONF_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
APP_DIR="$DATA_HOME/applications"
ICON_DIR="$DATA_HOME/icons/hicolor/scalable/apps"
UNIT_DIR="$CONF_HOME/systemd/user"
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

info "writing $CONF_DIR/env"
cat > "$CONF_DIR/env" <<EOF
# resetplex-gui settings — read by the systemd user unit AND by the launcher.
# Change a value here, then: systemctl --user restart $UNIT
PORT=$PORT
HOST=$LISTEN_HOST
RESETPLEX_SSH_HOST=$SSH_HOST
EOF
ok "port $PORT, listening on $LISTEN_HOST, ssh target $SSH_HOST"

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
Comment=Stop and start Plex on $SSH_HOST, then wait until it reports RUNNING
Icon=$APP_ID
Exec="$LAUNCHER" open
Terminal=false
Categories=Network;RemoteAccess;
Keywords=plex;reset;restart;$SSH_HOST;media;
StartupNotify=true
Actions=ResetNow;Status;

[Desktop Action ResetNow]
Name=Reset Plex now
Icon=$APP_ID
Exec="$LAUNCHER" reset

[Desktop Action Status]
Name=Open the log window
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

# ---------------------------------------------------------------- service

have_user_systemd() {
    command -v systemctl >/dev/null 2>&1 \
        && [ -n "${XDG_RUNTIME_DIR:-}" ] \
        && [ -S "${XDG_RUNTIME_DIR}/systemd/private" ]
}

port_open() { (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; }

# A `node server.js` started by hand from this repo (npm start in a terminal
# that has since closed) keeps the port and makes the unit crash-loop on
# EADDRINUSE — while the port still answers, so everything looks fine. Retire
# any such process first: same repo, same user, so it is this very app.
stop_stray_servers() {
    local pid cwd stopped=0 unit_main
    command -v pgrep >/dev/null 2>&1 || return 0

    unit_main=""
    if have_user_systemd; then
        unit_main="$(systemctl --user show "$UNIT" -p MainPID --value 2>/dev/null || true)"
    fi

    for pid in $(pgrep -u "$USER" -f 'server\.js' 2>/dev/null || true); do
        [ "$pid" = "$$" ] && continue
        [ -n "$unit_main" ] && [ "$pid" = "$unit_main" ] && continue
        cwd="$(readlink -f "/proc/$pid/cwd" 2>/dev/null || true)"
        [ "$cwd" = "$REPO_DIR" ] || continue
        warn "stopping a stray resetplex-gui started outside systemd (pid $pid)"
        kill "$pid" 2>/dev/null || continue
        for _ in 1 2 3 4 5 6 7 8 9 10; do
            kill -0 "$pid" 2>/dev/null || break
            sleep 0.2
        done
        kill -9 "$pid" 2>/dev/null || true
        stopped=1
    done
    [ "$stopped" -eq 1 ] && sleep 0.3
    return 0
}

report_port_conflict() {
    warn "port $PORT is held by something that is not this service:"
    if command -v ss >/dev/null 2>&1; then
        ss -ltnp 2>/dev/null | awk -v p=":$PORT\$" '$4 ~ p { print "     " $0 }'
    fi
    warn "pick another port:  $REPO_DIR/install.sh --port <free-port>"
}

if [ "$WITH_SERVICE" -eq 1 ]; then
    mkdir -p "$UNIT_DIR"
    info "writing $UNIT_DIR/$UNIT"
    cat > "$UNIT_DIR/$UNIT" <<EOF
# Generated by $REPO_DIR/install.sh — edits here are overwritten on reinstall.
# A *user* unit on purpose: ssh then runs as $USER with the existing key and
# ~/.ssh/config, so no new key and no authorized_keys change on $SSH_HOST.
[Unit]
Description=resetplex-gui (one-click Plex reset for $SSH_HOST)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=$REPO_DIR
EnvironmentFile=$CONF_DIR/env
ExecStart=$NODE_BIN $REPO_DIR/server.js
Restart=on-failure
RestartSec=3

[Install]
WantedBy=default.target
EOF

    if have_user_systemd; then
        systemctl --user daemon-reload
        systemctl --user enable "$UNIT" >/dev/null
        systemctl --user stop "$UNIT" >/dev/null 2>&1 || true
        stop_stray_servers
        systemctl --user reset-failed "$UNIT" >/dev/null 2>&1 || true
        systemctl --user start "$UNIT"

        if command -v loginctl >/dev/null 2>&1; then
            if [ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null || echo no)" = "yes" ]; then
                ok "linger already on"
            elif loginctl enable-linger "$USER" 2>/dev/null; then
                ok "linger enabled (survives logout)"
            else
                warn "could not enable linger; run: sudo loginctl enable-linger $USER"
            fi
        fi

        # Confirm the UNIT is up and serving, not merely that the port
        # answers — a stranger on the port would otherwise read as success.
        bound=0
        for _ in $(seq 1 40); do
            if [ "$(systemctl --user is-active "$UNIT" 2>/dev/null)" = "active" ] \
               && port_open; then
                bound=1
                break
            fi
            sleep 0.25
        done

        if [ "$bound" -eq 1 ]; then
            ok "enabled, started, listening on 127.0.0.1:$PORT"
        else
            warn "$UNIT did not come up:"
            systemctl --user status "$UNIT" --no-pager -l 2>&1 \
                | sed -n '1,6p;/EADDRINUSE/p' | sed 's/^/     /'
            port_open && report_port_conflict
            warn "full log: journalctl --user -u $UNIT -n 50"
        fi
    else
        warn "no user systemd session here; from a desktop login run:"
        warn "  systemctl --user daemon-reload && systemctl --user enable --now $UNIT"
    fi
else
    info "skipping the systemd unit (--no-service)"
    warn "start the backend yourself: PORT=$PORT node $REPO_DIR/server.js"
fi

# ----------------------------------------------------------------- summary

printf '\n'
ok "installed"
cat <<EOF

  Desktop icon : $DESKTOP_ICON
  App grid     : search for "Reset Plex"
  Terminal     : resetplex-gui [open|reset]
  UI           : http://127.0.0.1:$PORT/
  Settings     : $CONF_DIR/env
  Logs         : journalctl --user -u $UNIT -f
  Remove       : $REPO_DIR/uninstall.sh

If the desktop icon still looks like a plain file, right-click it and choose
"Allow Launching" (GNOME asks once per launcher).
EOF
