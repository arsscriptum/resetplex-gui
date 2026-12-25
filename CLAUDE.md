To reset my plex server (hosted on server mini), I locally run 'resetplex' in my shell
the remote script is  ~/.local/bin/resetplex.sh (see below)

I want to have an icon in my UI that will do this (instead of spawning a shell)

-------------------------------------------------------------------------

LOCALLY
--------

resetplex() {
    ssh mini '~/.local/bin/resetplex.sh'


--------------------------------------------------------------------------


REMOTE: ~/.local/bin/resetplex.sh
----------------------------------

#!/usr/bin/env bash
#
# resetplex.sh
# Stops Plex, starts it again, then waits until plexstatus.sh reports RUNNING.
#
# Readiness is delegated to ~/.local/bin/plexstatus.sh so there is one source
# of truth for "is Plex up": exit 0 means container running and HTTP 200 on
# /identity. resetplex only drives stop/start and the poll loop.
#

set -u

# Colors
if [ -t 1 ]; then
    C_RESET="$(printf '\033[0m')"
    C_INFO="$(printf '\033[0;36m')"
    C_OK="$(printf '\033[0;32m')"
    C_WARN="$(printf '\033[0;33m')"
    C_ERR="$(printf '\033[0;31m')"
    C_TIME="$(printf '\033[0;90m')"
else
    C_RESET=""; C_INFO=""; C_OK=""; C_WARN=""; C_ERR=""; C_TIME=""
fi

BIN_DIR="$HOME/.local/bin"
STOP_SCRIPT="$BIN_DIR/stopplex.sh"
START_SCRIPT="$BIN_DIR/startplex.sh"
STATUS_SCRIPT="$BIN_DIR/plexstatus.sh"
POLL_INTERVAL=2       # seconds between readiness checks
POLL_TIMEOUT=120      # give up after this many seconds

log() {
    # $1 = color, $2 = level, rest = message
    local color level msg ts
    color="$1"; level="$2"; shift 2; msg="$*"
    ts="$(date '+%H:%M:%S')"
    printf '%s[%s]%s %s%-5s%s %s\n' \
        "$C_TIME" "$ts" "$C_RESET" "$color" "$level" "$C_RESET" "$msg"
}

log_info() { log "$C_INFO" "INFO"  "$@"; }
log_ok()   { log "$C_OK"   "OK"    "$@"; }
log_warn() { log "$C_WARN" "WARN"  "$@"; }
log_err()  { log "$C_ERR"  "ERROR" "$@"; }

# Fractional-second monotonic timestamp
now() { date +%s.%N; }

elapsed() {
    # $1 = start time from now()
    awk -v s="$1" -v e="$(now)" 'BEGIN { printf "%.2f", e - s }'
}

run_step() {
    # $1 = script path, $2 = human label
    local script label start dur rc
    script="$1"; label="$2"

    if [ ! -f "$script" ]; then
        log_err "$label: $script not found"
        return 1
    fi

    log_info "$label: running $script"
    start="$(now)"
    bash "$script"
    rc=$?
    dur="$(elapsed "$start")"

    if [ "$rc" -eq 0 ]; then
        log_ok "$label: done in ${dur}s"
    else
        log_err "$label: exited with code $rc after ${dur}s"
    fi
    return "$rc"
}

wait_for_plex() {
    # Poll plexstatus.sh quietly until it reports RUNNING (exit 0).
    local start waited rc
    start="$(now)"

    log_info "waiting for Plex to come up (timeout ${POLL_TIMEOUT}s)"

    while :; do
        # Suppress the status banner during polling; only the exit code matters.
        bash "$STATUS_SCRIPT" >/dev/null 2>&1
        rc=$?
        if [ "$rc" -eq 0 ]; then
            log_ok "Plex reports RUNNING after $(elapsed "$start")s"
            return 0
        fi

        waited="$(elapsed "$start")"
        if awk -v w="$waited" -v t="$POLL_TIMEOUT" 'BEGIN { exit !(w >= t) }'; then
            log_err "Plex not RUNNING within ${POLL_TIMEOUT}s (last state id $rc)"
            return 1
        fi

        sleep "$POLL_INTERVAL"
    done
}

resetplex() {
    local total_start

    if [ ! -f "$STATUS_SCRIPT" ]; then
        log_err "$STATUS_SCRIPT not found, cannot verify readiness"
        return 1
    fi

    total_start="$(now)"
    log_info "=== resetplex start ==="

    run_step "$STOP_SCRIPT" "stop"   || { log_err "aborting, stop failed"; return 1; }
    run_step "$START_SCRIPT" "start" || { log_err "aborting, start failed"; return 1; }

    wait_for_plex || { log_err "Plex did not come up"; return 1; }

    log_ok "=== resetplex complete in $(elapsed "$total_start")s ==="

    # Show the full status banner once, now that it is up.
    echo
    bash "$STATUS_SCRIPT"
    return 0
}

# Run when executed directly, not when sourced
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
    resetplex
    exit $?
fi


------------------------------------------------------------------------------------------
REPLY
------------------------------------------------------------------------------------------


Your dashboard already plans "click actions (web UI, SSH)" per host, so this is the SSH action on the `mini` card. Run the SSH server-side in the Node backend and stream output back over SSE. The reset takes up to ~120s (the poll loop), so a plain synchronous request would risk a browser/proxy timeout; SSE gives live output and a clean completion signal.

Since the script does `[ -t 1 ]` and ssh without a pty gives no TTY, output comes back plain (no ANSI), so it drops straight into a `<pre>`.

## 1. SSH prep on the dashboard host

Do this as the user the Node process runs as (if Node runs under systemd with a service user, use that user's home, or the key will not be found).

```bash
# key for the dashboard, no passphrase
ssh-keygen -t ed25519 -f ~/.ssh/id_resetplex -N '' -C 'lan-dashboard->mini'

# pin mini's host key so BatchMode does not fail on first connect
ssh-keyscan -H 10.0.0.111 mini.local >> ~/.ssh/known_hosts
```

`~/.ssh/config` on the dashboard host:

```
Host mini
    HostName 10.0.0.111
    User <mini-user>
    IdentityFile ~/.ssh/id_resetplex
    IdentitiesOnly yes
```

On `mini`, lock the key to the reset script only (forced command, so the key cannot be used for a general shell):

```
# ~/.ssh/authorized_keys on mini
command="~/.local/bin/resetplex.sh",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty ssh-ed25519 AAAA...your_pub_key... lan-dashboard->mini
```

With the forced command, the server runs `resetplex.sh` regardless of what the client sends, so the Node side does not even need to pass the path.

## 2. Backend route (Express, SSE)

```js
const { spawn } = require('child_process');

let resetRunning = false;

app.get('/api/actions/resetplex', (req, res) => {
    if (resetRunning) {
        res.writeHead(409, { 'Content-Type': 'text/plain' });
        res.end('reset already running');
        return;
    }
    resetRunning = true;

    res.writeHead(200, {
        'Content-Type': 'text/event-stream',
        'Cache-Control': 'no-cache',
        'Connection': 'keep-alive',
        'X-Accel-Buffering': 'no'   // if proxied through nginx
    });

    let clientGone = false;
    req.on('close', () => { clientGone = true; });  // do NOT kill the child: let the reset finish

    const send = (event, data) => {
        if (clientGone) return;
        res.write('event: ' + event + '\n');
        res.write('data: ' + JSON.stringify(data) + '\n\n');
    };

    // forced command on mini runs resetplex.sh; args here are belt-and-suspenders
    const child = spawn('ssh', [
        '-T',
        '-o', 'BatchMode=yes',
        '-o', 'ConnectTimeout=5',
        'mini'
    ]);

    let buf = '';
    const onData = (chunk) => {
        buf += chunk.toString('utf8');
        let i;
        while ((i = buf.indexOf('\n')) >= 0) {
            send('line', buf.slice(0, i));
            buf = buf.slice(i + 1);
        }
    };
    child.stdout.on('data', onData);
    child.stderr.on('data', onData);

    child.on('close', (code) => {
        if (buf.length) send('line', buf);
        send('done', { code: code });
        if (!clientGone) res.end();
        resetRunning = false;
    });

    child.on('error', (err) => {
        send('line', 'spawn error: ' + err.message);
        send('done', { code: -1 });
        if (!clientGone) res.end();
        resetRunning = false;
    });
});
```

The `resetRunning` lock stops a double-click from launching two overlapping stop/start sequences. The child is intentionally not killed on client disconnect, so closing the tab mid-reset still lets Plex finish coming back up.

## 3. Frontend (the icon)

```html
<button id="btn-resetplex" class="action" title="Reset Plex" aria-label="Reset Plex">&#x27F3;</button>
<pre id="resetplex-log" hidden></pre>
```

```js
const btn = document.getElementById('btn-resetplex');
const log = document.getElementById('resetplex-log');

btn.addEventListener('click', () => {
    btn.disabled = true;
    btn.classList.remove('ok', 'err');
    btn.classList.add('spin');
    log.hidden = false;
    log.textContent = '';

    const es = new EventSource('/api/actions/resetplex');

    es.addEventListener('line', (e) => {
        log.textContent += JSON.parse(e.data) + '\n';
        log.scrollTop = log.scrollHeight;
    });

    es.addEventListener('done', (e) => {
        const code = JSON.parse(e.data).code;
        es.close();
        btn.disabled = false;
        btn.classList.remove('spin');
        btn.classList.add(code === 0 ? 'ok' : 'err');
    });

    es.onerror = () => {   // covers the 409 and transport drops
        es.close();
        btn.disabled = false;
        btn.classList.remove('spin');
        btn.classList.add('err');
    };
});
```

`EventSource` is GET-only, which is why the route is a GET. On a LAN dashboard that is fine; if you later want CSRF protection, switch to a POST that returns a job id, then GET the SSE stream for that id.

Minimal CSS for the states:

```css
.action.spin { animation: spin 1s linear infinite; }
.action.ok   { color: #2ecc71; }
.action.err  { color: #e74c3c; }
@keyframes spin { to { transform: rotate(360deg); } }
```



------------------------------------------------------------------------------------------
NOTES
------------------------------------------------------------------------------------------


I dont want to change SSH config. I already have a authorized_key setup. `ssh mini` provides a shell.



------------------------------------------------------------------------------------------
CLAUDE
------------------------------------------------------------------------------------------

I just want to have the system setup.