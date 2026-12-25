# resetplex-gui

One-click Plex reset for the LAN dashboard: a ⟳ icon on the dashboard card
that runs `~/.local/bin/resetplex.sh` and streams its output into the page,
instead of spawning a shell and typing `resetplex`.

**The backend runs on mini**, the same host as Plex and the apache dashboard,
and executes the script **locally — no ssh hop**. Apache (port 81) reverse
proxies `/api/actions/resetplex` to it, so the page and the API share an
origin and the browser needs no CORS, no second port, no mixed content.

```
                 http://mini:81/                  127.0.0.1:8099
  browser  ──────────────────────────►  apache  ──────────────────►  node
            GET /api/actions/resetplex   (proxy)   server.js
                                                      │ bash -lc
                                                      ▼
                                            ~/.local/bin/resetplex.sh
                                               stopplex → startplex
                                               → poll plexstatus
```

Zero dependencies — plain `node:http`, no Express, no `npm install`.

```
server.js                     HTTP + SSE backend (runs the script locally)
public/index.html             standalone page (icon, status line, log pane)
public/resetplex-front.js     the icon's behaviour
public/resetplex-front.css    styles, including the spinner/ok/err states
resetplex-gui.service         the systemd system unit (reference copy)
install.sh                    installs the backend + apache proxy ON MINI
install-desktop.sh            optional desktop icon on a workstation
uninstall.sh                  removes either/both
```

## Install (on mini)

```bash
git clone git@github.com:arsscriptum/resetplex-gui.git ~/dev/resetplex-gui
cd ~/dev/resetplex-gui
./install.sh
```

That writes:

| Path | What |
| --- | --- |
| `~/.config/resetplex-gui/env` | port, listen address, script path |
| `/etc/systemd/system/resetplex-gui.service` | the backend, enabled and started |
| `/etc/apache2/conf-available/resetplex-gui.conf` | `/api/actions/resetplex` → `127.0.0.1:8099` |

Only the two `/etc` files need sudo. Options: `--port`, `--host`, `--script`,
`--user`, `--no-apache`, `--no-service`.

Afterwards:

```bash
systemctl status resetplex-gui
journalctl -u resetplex-gui -f
curl -s http://127.0.0.1:81/api/actions/resetplex/state   # {"running":false,...}
```

### Why a *system* unit

mini has no graphical login session, so a `--user` unit would need
`loginctl enable-linger` and would still be tied to the session. The unit runs
`User=gp`, which keeps the script running as the owner of
`~/.local/bin/resetplex.sh` and keeps its `docker` group membership.

### The login-shell wrapper (important)

`docker` on mini is `/snap/bin/docker`, and `/snap/bin` is put on PATH by
`/etc/profile.d/apps-bin-path.sh` — a **login** shell only. A systemd service
gets a bare PATH, so the server runs the script through `bash -lc`:

```console
$ env -i bash -c '~/.local/bin/plexstatus.sh'
/home/gp/.local/bin/plexstatus.sh: line 82: docker: command not found
$ bash -lc '~/.local/bin/plexstatus.sh'
[03:23:41] OK    result ........ RUNNING (state id 0) in 0.41s
```

Without it every `plexstatus.sh` probe fails, so `resetplex.sh` burns its full
120s poll timeout and reports failure even when Plex came back up fine. (The
same applies to the `resetplex` shell function in `~/.bashrc`.)

## Run it by hand

```bash
npm start                     # or: node server.js
# -> http://127.0.0.1:8099
```

Environment overrides:

| Variable | Default | Meaning |
| --- | --- | --- |
| `PORT` | `8099` | listen port |
| `HOST` | `127.0.0.1` | listen address — `0.0.0.0` to reach :8099 from the LAN too |
| `RESETPLEX_SCRIPT` | `$HOME/.local/bin/resetplex.sh` | the script to run |
| `RESETPLEX_CMD` | `"$RESETPLEX_SCRIPT"` | full command line, if you need something else |
| `RESETPLEX_CORS_ORIGIN` | *(unset)* | `Access-Control-Allow-Origin` for the API; only needed if the page is not served through the apache proxy |

## API

| Route | Purpose |
| --- | --- |
| `GET /api/actions/resetplex` | SSE stream. Starts a run, or **attaches** to the one already in flight. Events: `run`, `line`, `done` (`{code}`), plus `: ping` heartbeats every 15s. |
| `GET /api/actions/resetplex/state` | JSON snapshot: `{running, id, code, startedAt, endedAt, lines[]}` |

`EventSource` is GET-only, which is why the stream is a GET. On a LAN
dashboard that is fine; for CSRF protection later, make starting a run a POST
that returns a job id and keep the GET purely for streaming.

Behaviour worth knowing:

- **One run at a time.** A second click, a second tab, or a reload mid-reset
  joins the running reset (replaying its output so far) rather than launching
  an overlapping stop/start.
- **Disconnect does not cancel.** Closing the tab leaves the reset running to
  completion. The script is spawned detached, and the unit uses
  `KillMode=mixed` with `TimeoutStopSec=150` so even `systemctl stop` gives a
  reset in flight time to finish instead of leaving Plex down.
- **The last run is remembered**, so opening the page afterwards shows how it
  ended instead of a blank log.
- Output is plain text: with no TTY, `resetplex.sh`'s `[ -t 1 ]` check skips
  the ANSI colors and it drops straight into a `<pre>`.
- Line buffer is capped at 2000 lines.

## Apache

`install.sh` writes `/etc/apache2/conf-available/resetplex-gui.conf`, enables
`proxy` + `proxy_http`, `a2enconf`s it and reloads:

```apache
<IfModule mod_proxy.c>
    ProxyPass        /api/actions/resetplex http://127.0.0.1:8099/api/actions/resetplex
    ProxyPassReverse /api/actions/resetplex http://127.0.0.1:8099/api/actions/resetplex
    <Location /api/actions/resetplex>
        SetEnv no-gzip 1
        SetEnv dont-vary 1
    </Location>
</IfModule>
```

`no-gzip` keeps mod_deflate off the event stream. A reset takes up to ~120s,
well inside apache's default `Timeout`/`ProxyTimeout` of 300s. The prefix also
covers `/api/actions/resetplex/state`.

The endpoint is unauthenticated: anyone who can reach the dashboard can reset
Plex. That is the same trust level as the rest of the LAN dashboard. The
backend itself binds to `127.0.0.1` by default, so apache is the only way in.

## Embedding in the dashboard

The dashboard card is the same markup the standalone page uses, with the
dashboard's class names (`.action`, `.spin`, `.ok`, `.err`) and ids
(`btn-resetplex`, `resetplex-log`):

```html
<div class="item">
  <div>
    <h2>Plex <span class="host">mini</span></h2>
    <p id="resetplex-status" class="status">Ready</p>
  </div>
  <button id="btn-resetplex" class="action" title="Reset Plex" aria-label="Reset Plex">&#x27F3;</button>
  <pre id="resetplex-log" hidden aria-live="polite"></pre>
</div>
```

plus `public/resetplex-front.js`, which talks to `/api/actions/resetplex` on
the page's own origin. The click handler must live **inside** that script's
IIFE — a handler added outside it cannot see `es`, `log` or `listen()`.

## Desktop icon (optional, on a workstation)

```bash
./install-desktop.sh --url http://mini:81/
```

Left-click opens the dashboard; right-click → "Reset Plex now" fires a reset
over HTTP and raises a notification when it ends. Nothing runs locally: the
reset happens on mini either way.
