# RESETPLEX

Your dashboard already plans "click actions (web UI, SSH)" per host, so this is the SSH action on the `mini` card. Run the SSH server-side in the Node backend and stream output back over SSE. The reset takes up to ~120s (the poll loop), so a plain synchronous request would risk a browser/proxy timeout; SSE gives live output and a clean completion signal.

Since the script does `[ -t 1 ]` and ssh without a pty gives no TTY, output comes back plain (no ANSI), so it drops straight into a `<pre>`.

With the forced command, the server runs `resetplex.sh` regardless of what the client sends, so the Node side does not even need to pass the path.

## 1. Backend route (Express, SSE)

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

## 2. Frontend (the icon)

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