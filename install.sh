#!/usr/bin/env bash
#
# install.sh — set up the resetplex-gui backend ON MINI (the host that runs
# Plex and the apache dashboard). Nothing here uses ssh: the backend runs
# ~/.local/bin/resetplex.sh locally.
#
# It installs:
#
#   ~/.config/resetplex-gui/env                 port / listen host / script
#   /etc/systemd/system/resetplex-gui.service   the backend, enabled + started
#   /etc/apache2/conf-available/resetplex-gui.conf
#                                               /api/actions/resetplex -> node
#
# The two /etc files need sudo; everything else is under $HOME.
#
#   ./install.sh                      defaults (port 8099, apache proxy on)
#   ./install.sh --port 9000
#   ./install.sh --no-apache          backend only, no reverse proxy
#   ./install.sh --no-service         write the files, do not touch systemd
#   ./install.sh --script /path/to/resetplex.sh
#   ./uninstall.sh                    remove it all
#
# For the desktop icon on a workstation (opens the dashboard, or fires a
# reset from a right-click menu), see ./install-desktop.sh instead.
#
set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
APP_ID="resetplex-gui"
UNIT="${APP_ID}.service"
UNIT_PATH="/etc/systemd/system/$UNIT"
APACHE_CONF="/etc/apache2/conf-available/${APP_ID}.conf"

PORT=8099
LISTEN_HOST="127.0.0.1"
SCRIPT_PATH="$HOME/.local/bin/resetplex.sh"
RUN_USER="$USER"
WITH_SERVICE=1
WITH_APACHE=1

C_OK=""; C_INFO=""; C_WARN=""; C_ERR=""; C_RESET=""
if [ -t 1 ]; then
    C_RESET=$'\033[0m'; C_INFO=$'\033[0;36m'; C_OK=$'\033[0;32m'
    C_WARN=$'\033[0;33m'; C_ERR=$'\033[0;31m'
fi
info() { printf '%s==>%s %s\n' "$C_INFO" "$C_RESET" "$*"; }
ok()   { printf '%s  ok%s %s\n' "$C_OK"   "$C_RESET" "$*"; }
warn() { printf '%swarn%s %s\n' "$C_WARN" "$C_RESET" "$*"; }
die()  { printf '%s err%s %s\n' "$C_ERR"  "$C_RESET" "$*" >&2; exit 1; }

usage() { sed -n '2,27p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
    case "$1" in
        --port)       PORT="${2:?--port needs a value}"; shift 2 ;;
        --host)       LISTEN_HOST="${2:?--host needs a value}"; shift 2 ;;
        --script)     SCRIPT_PATH="${2:?--script needs a value}"; shift 2 ;;
        --user)       RUN_USER="${2:?--user needs a value}"; shift 2 ;;
        --no-service) WITH_SERVICE=0; shift ;;
        --no-apache)  WITH_APACHE=0; shift ;;
        -h|--help)    usage; exit 0 ;;
        *)            die "unknown option: $1 (try --help)" ;;
    esac
done

case "$PORT" in
    ''|*[!0-9]*) die "--port must be a number, got '$PORT'" ;;
esac

# ------------------------------------------------------------- preflight

[ -f "$REPO_DIR/server.js" ] || die "server.js not found next to install.sh"

NODE_BIN="$(command -v node || true)"
[ -n "$NODE_BIN" ] || die "node not found on PATH — install Node 18+ first"
NODE_MAJOR="$("$NODE_BIN" -p 'process.versions.node.split(".")[0]')"
[ "$NODE_MAJOR" -ge 18 ] || die "node 18+ required, found $("$NODE_BIN" -v)"
ok "node $("$NODE_BIN" -v) at $NODE_BIN"

if [ -f "$SCRIPT_PATH" ]; then
    ok "reset script: $SCRIPT_PATH"
else
    warn "$SCRIPT_PATH not found — the button will fail until it exists"
fi

id "$RUN_USER" >/dev/null 2>&1 || die "no such user: $RUN_USER"
if ! id -nG "$RUN_USER" | tr ' ' '\n' | grep -qx docker; then
    warn "$RUN_USER is not in the docker group; stopplex/startplex will fail"
fi

need_sudo=0
[ "$WITH_SERVICE" -eq 1 ] && need_sudo=1
[ "$WITH_APACHE" -eq 1 ] && need_sudo=1
if [ "$need_sudo" -eq 1 ] && [ "$(id -u)" -ne 0 ]; then
    command -v sudo >/dev/null 2>&1 || die "sudo not found (needed for $UNIT_PATH)"
    if ! sudo -n true 2>/dev/null; then
        # No cached/passwordless sudo. Prompting only works with a terminal,
        # which `ssh mini ./install.sh` does not give us.
        [ -t 0 ] || die "sudo needs a password and there is no terminal (try: ssh -t mini '$REPO_DIR/install.sh')"
        sudo -v || die "sudo is required to write $UNIT_PATH and the apache conf"
    fi
fi
SUDO=""
[ "$(id -u)" -ne 0 ] && SUDO="sudo"

CONF_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
CONF_DIR="$CONF_HOME/$APP_ID"
mkdir -p "$CONF_DIR"

# ----------------------------------------------------------------- config

info "writing $CONF_DIR/env"
cat > "$CONF_DIR/env" <<EOF
# resetplex-gui settings — read by the systemd unit and by the launcher.
# Change a value here, then: sudo systemctl restart $UNIT
PORT=$PORT
HOST=$LISTEN_HOST
RESETPLEX_SCRIPT=$SCRIPT_PATH
EOF
ok "port $PORT, listening on $LISTEN_HOST"

# ---------------------------------------------------------------- service

port_open() { (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; }

# A `node server.js` started by hand from this repo (npm start in a terminal
# that has since closed) keeps the port and makes the unit crash-loop on
# EADDRINUSE — while the port still answers, so everything looks fine. Retire
# any such process first: same repo, so it is this very app.
stop_stray_servers() {
    local pid cwd stopped=0 unit_main
    command -v pgrep >/dev/null 2>&1 || return 0

    unit_main="$(systemctl show "$UNIT" -p MainPID --value 2>/dev/null || true)"

    for pid in $(pgrep -f 'server\.js' 2>/dev/null || true); do
        [ "$pid" = "$$" ] && continue
        [ -n "$unit_main" ] && [ "$pid" = "$unit_main" ] && continue
        cwd="$($SUDO readlink -f "/proc/$pid/cwd" 2>/dev/null || true)"
        [ "$cwd" = "$REPO_DIR" ] || continue
        warn "stopping a stray $APP_ID started outside systemd (pid $pid)"
        $SUDO kill "$pid" 2>/dev/null || continue
        for _ in 1 2 3 4 5 6 7 8 9 10; do
            kill -0 "$pid" 2>/dev/null || break
            sleep 0.2
        done
        $SUDO kill -9 "$pid" 2>/dev/null || true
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

RUN_GROUP="$(id -gn "$RUN_USER")"
RUN_HOME="$(getent passwd "$RUN_USER" | cut -d: -f6)"
[ -n "$RUN_HOME" ] || RUN_HOME="$HOME"

info "writing $UNIT_PATH"
$SUDO tee "$UNIT_PATH" >/dev/null <<EOF
# Generated by $REPO_DIR/install.sh — edits here are overwritten on reinstall.
# A SYSTEM unit: mini has no graphical login session, so a --user unit would
# need linger and would still be tied to the session. User=$RUN_USER keeps the
# script running as the owner of $SCRIPT_PATH, with its docker group.
[Unit]
Description=resetplex-gui (one-click Plex reset backend)
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=simple
User=$RUN_USER
Group=$RUN_GROUP
WorkingDirectory=$RUN_HOME
EnvironmentFile=-$CONF_DIR/env
ExecStart=$NODE_BIN $REPO_DIR/server.js
Restart=on-failure
RestartSec=3
# Only node is signalled on stop; a reset in flight gets TimeoutStopSec to
# finish before the cgroup is reaped, so Plex is never left stopped.
KillMode=mixed
TimeoutStopSec=150

[Install]
WantedBy=multi-user.target
EOF
ok "$UNIT_PATH"

if [ "$WITH_SERVICE" -eq 1 ]; then
    $SUDO systemctl daemon-reload
    $SUDO systemctl enable "$UNIT" >/dev/null
    $SUDO systemctl stop "$UNIT" >/dev/null 2>&1 || true
    stop_stray_servers
    $SUDO systemctl reset-failed "$UNIT" >/dev/null 2>&1 || true
    $SUDO systemctl start "$UNIT"

    # Confirm the UNIT is up and serving, not merely that the port answers —
    # a stranger on the port would otherwise read as success.
    bound=0
    for _ in $(seq 1 40); do
        if [ "$(systemctl is-active "$UNIT" 2>/dev/null)" = "active" ] && port_open; then
            bound=1
            break
        fi
        sleep 0.25
    done

    if [ "$bound" -eq 1 ]; then
        ok "enabled, started, listening on $LISTEN_HOST:$PORT"
    else
        warn "$UNIT did not come up:"
        systemctl status "$UNIT" --no-pager -l 2>&1 \
            | sed -n '1,6p;/EADDRINUSE/p' | sed 's/^/     /'
        port_open && report_port_conflict
        warn "full log: journalctl -u $UNIT -n 50"
    fi
else
    info "skipping systemctl (--no-service)"
    warn "enable it yourself: sudo systemctl daemon-reload && sudo systemctl enable --now $UNIT"
fi

# ------------------------------------------------------------ apache proxy

if [ "$WITH_APACHE" -eq 1 ]; then
    if ! command -v apache2ctl >/dev/null 2>&1; then
        warn "apache2ctl not found — skipping the reverse proxy"
        WITH_APACHE=0
    fi
fi

if [ "$WITH_APACHE" -eq 1 ]; then
    info "writing $APACHE_CONF"
    $SUDO tee "$APACHE_CONF" >/dev/null <<EOF
# Generated by $REPO_DIR/install.sh — edits here are overwritten on reinstall.
#
# The dashboard page asks for /api/actions/resetplex on its own origin
# (http://mini:81). Hand that prefix to the node backend on $LISTEN_HOST:$PORT,
# which runs ~/.local/bin/resetplex.sh locally. /api/actions/resetplex/state
# is covered too: ProxyPass matches on prefix.
<IfModule mod_proxy.c>
    ProxyPass        /api/actions/resetplex http://$LISTEN_HOST:$PORT/api/actions/resetplex
    ProxyPassReverse /api/actions/resetplex http://$LISTEN_HOST:$PORT/api/actions/resetplex

    <Location /api/actions/resetplex>
        # Server-Sent Events: never compress, never buffer. A reset takes up
        # to ~120s (resetplex.sh's poll loop), well inside apache's 300s
        # Timeout / ProxyTimeout.
        SetEnv no-gzip 1
        SetEnv dont-vary 1
    </Location>
</IfModule>
EOF
    ok "$APACHE_CONF"

    $SUDO a2enmod proxy proxy_http >/dev/null 2>&1 || warn "a2enmod proxy proxy_http failed"
    $SUDO a2enconf "$APP_ID" >/dev/null 2>&1 || warn "a2enconf $APP_ID failed"

    if $SUDO apache2ctl configtest >/dev/null 2>&1; then
        ok "apache config test passed"
        if $SUDO systemctl reload apache2; then
            ok "apache reloaded"
        else
            warn "could not reload apache — do it by hand: sudo systemctl reload apache2"
        fi
    else
        warn "apache configtest FAILED, not reloading:"
        $SUDO apache2ctl configtest 2>&1 | sed 's/^/     /'
    fi
else
    info "skipping the apache reverse proxy"
fi

# ------------------------------------------------------------------ verify

info "checking the API"
probe() {
    # $1 = url
    if command -v curl >/dev/null 2>&1; then
        curl -sS -m 5 -o /dev/null -w '%{http_code}' "$1" 2>/dev/null || echo "000"
    else
        echo "skip"
    fi
}

direct="$(probe "http://127.0.0.1:$PORT/api/actions/resetplex/state")"
case "$direct" in
    200)  ok   "backend      http://127.0.0.1:$PORT/api/actions/resetplex/state -> 200" ;;
    skip) warn "curl not found, skipped the backend check" ;;
    *)    warn "backend      http://127.0.0.1:$PORT/api/actions/resetplex/state -> $direct" ;;
esac

if [ "$WITH_APACHE" -eq 1 ]; then
    through="$(probe "http://127.0.0.1:81/api/actions/resetplex/state")"
    case "$through" in
        200)  ok   "via apache   http://127.0.0.1:81/api/actions/resetplex/state -> 200" ;;
        skip) ;;
        *)    warn "via apache   http://127.0.0.1:81/api/actions/resetplex/state -> $through" ;;
    esac
fi

# ----------------------------------------------------------------- summary

printf '\n'
ok "installed"
cat <<EOF

  Dashboard    : http://$(hostname):81/           (the Plex card's ⟳ button)
  Standalone   : http://127.0.0.1:$PORT/          (this repo's own page)
  Runs         : $SCRIPT_PATH  (locally, no ssh)
  Settings     : $CONF_DIR/env
  Service      : sudo systemctl status $UNIT
  Logs         : journalctl -u $UNIT -f
  Remove       : $REPO_DIR/uninstall.sh
EOF
