# resetplex-gui

One-click Plex reset for the LAN dashboard: an icon that runs
`~/.local/bin/resetplex.sh` on **mini** over SSH and streams its output into the
page, instead of spawning a shell and typing `resetplex`.

Zero dependencies — plain `node:http`, no Express, no `npm install`.

```
server.js                     HTTP + SSE backend (spawns ssh)
public/index.html             the page (icon, status line, log pane)
public/resetplex-front.js     the icon's behaviour
public/resetplex-front.css    styles, including the spinner/ok/err states
resetplex-gui.service         optional systemd *user* unit
```

## Run it

```bash
npm start                     # or: node server.js
# -> http://<this-host>:8099
```

Environment overrides:

| Variable | Default | Meaning |
| --- | --- | --- |
| `PORT` | `8099` | listen port |
| `HOST` | `0.0.0.0` | listen address — set `127.0.0.1` if the dashboard is on this host |
| `RESETPLEX_SSH_HOST` | `mini` | ssh target, resolved through your existing `~/.ssh/config` |
| `RESETPLEX_REMOTE_CMD` | `bash -lc "~/.local/bin/resetplex.sh"` | what to run on the target |

As a service (user unit, so ssh runs as `gp` with the existing keys):

```bash
cp resetplex-gui.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now resetplex-gui
loginctl enable-linger gp     # survive logout
```

## The login-shell wrapper (important)

`docker` on mini is `/snap/bin/docker`, and `/snap/bin` is added to PATH by
`/etc/profile.d/apps-bin-path.sh` — a **login** shell only. sshd hands a
non-interactive command the bare `/etc/environment` PATH, and Ubuntu's
`~/.bashrc` returns early when non-interactive, so nothing puts it back:

```console
$ ssh mini '~/.local/bin/plexstatus.sh'
[03:23:25] INFO  === plex status check (wait up to 15s) ===
/home/gp/.local/bin/plexstatus.sh: line 82: docker: command not found
...
$ ssh mini 'bash -lc "~/.local/bin/plexstatus.sh"'
[03:23:41] OK    result ........ RUNNING (state id 0) in 0.41s
```

Without the wrapper every `plexstatus.sh` probe fails, so `resetplex.sh` burns
its full 120s poll timeout and then reports failure even when Plex came back
up fine. This affects the `resetplex` shell function in `~/.bashrc` too — worth
fixing there as well:

```bash
resetplex() {
    ssh mini 'bash -lc "~/.local/bin/resetplex.sh"'
}
```

## API

| Route | Purpose |
| --- | --- |
| `GET /api/actions/resetplex` | SSE stream. Starts a run, or **attaches** to the one already in flight. Events: `run`, `line`, `done` (`{code}`), plus `: ping` heartbeats every 15s. |
| `GET /api/actions/resetplex/state` | JSON snapshot: `{running, id, code, startedAt, endedAt, lines[]}` |

`EventSource` is GET-only, which is why the stream is a GET. On a LAN dashboard
that is fine; for CSRF protection later, make starting a run a POST that returns
a job id and keep the GET purely for streaming.

Behaviour worth knowing:

- **One run at a time.** A second click, a second tab, or a reload mid-reset
  joins the running reset (replaying its output so far) rather than launching an
  overlapping stop/start.
- **Disconnect does not cancel.** Closing the tab, or stopping this server,
  leaves the reset on mini running to completion.
- **The last run is remembered**, so opening the page afterwards shows how it
  ended instead of a blank log.
- Output is plain text: `ssh -T` gives no TTY, so `resetplex.sh`'s `[ -t 1 ]`
  check skips the ANSI colors and it drops straight into a `<pre>`.
- Line buffer is capped at 2000 lines.

## SSH

Nothing to set up — it uses the `mini` entry already in `~/.ssh/config` and the
`authorized_keys` entry already on mini. The server passes
`-o BatchMode=yes -o ConnectTimeout=5`, so a missing key fails fast and visibly
in the log pane instead of hanging on a password prompt.

The endpoint is unauthenticated: anyone who can reach `HOST:PORT` can reset
Plex. That is the same trust level as the rest of the LAN dashboard; bind to
`127.0.0.1` if you only ever hit it from this machine.

## Embedding in the dashboard

The markup, script and stylesheet are self-contained and keep the dashboard's
class names (`.action`, `.spin`, `.ok`, `.err`) and ids (`btn-resetplex`,
`resetplex-log`), so the card's innards drop into an existing page as-is:

```html
<button id="btn-resetplex" class="action" title="Reset Plex" aria-label="Reset Plex">&#x27F3;</button>
<p id="resetplex-status" class="status"></p>
<pre id="resetplex-log" hidden></pre>
```

Point the dashboard at this server's `/api/actions/resetplex`, or mount the two
routes from `server.js` into the dashboard's own backend.
