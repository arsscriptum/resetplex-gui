#!/usr/bin/env node
'use strict';
//
// resetplex-gui
// Tiny zero-dependency HTTP server that exposes `resetplex.sh` as a one-click
// action, streaming its output back over SSE.
//
//   GET /                             -> the standalone UI
//   GET /api/actions/resetplex        -> SSE stream (starts a run, or attaches
//                                       to the one already in flight)
//   GET /api/actions/resetplex/state  -> JSON snapshot of current/last run
//
// This runs ON mini, next to Plex, and executes ~/.local/bin/resetplex.sh
// LOCALLY — no ssh hop. The dashboard (apache, port 81) reverse-proxies
// /api/actions/ here, so the page and the API share an origin.
//
// Readiness and the stop/start sequence live entirely in resetplex.sh; this
// server only drives the script and relays its output.
//

const http = require('node:http');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawn } = require('node:child_process');

const PORT = Number(process.env.PORT || 8099);
// Default to loopback: apache fronts this on :81. Set HOST=0.0.0.0 to also
// reach it directly on :8099 from the LAN.
const HOST = process.env.HOST || '127.0.0.1';
const HOME = process.env.HOME || os.homedir();
const SCRIPT = process.env.RESETPLEX_SCRIPT || path.join(HOME, '.local/bin/resetplex.sh');
// Run through a LOGIN shell: docker is /snap/bin/docker, and /snap/bin only
// lands on PATH via /etc/profile.d/apps-bin-path.sh, which a login shell
// sources. Under systemd (or a bare non-interactive shell) PATH has no
// /snap/bin, so plexstatus.sh never finds docker, never reports RUNNING, and
// resetplex.sh sits out its full 120s poll timeout before failing.
const CMD = process.env.RESETPLEX_CMD || `"${SCRIPT}"`;
// Empty = no CORS header. Set to an origin (or *) only if the page is served
// from somewhere this server does not share an origin with; note that a
// cross-site GET fires the reset either way, CORS only governs reading the
// reply.
const CORS_ORIGIN = process.env.RESETPLEX_CORS_ORIGIN || '';
const PUBLIC_DIR = path.join(__dirname, 'public');
const MAX_LINES = 2000;          // ring buffer, so a long run cannot grow unbounded
const HEARTBEAT_MS = 15000;      // keeps idle proxies from dropping the stream

// ---------------------------------------------------------------- run state

// One run at a time. Kept after it finishes so a page opened later can show
// the last result.
let run = null;

function broadcast(r, event, data) {
    const frame = `event: ${event}\ndata: ${JSON.stringify(data)}\n\n`;
    for (const res of r.clients) {
        try { res.write(frame); } catch { /* client vanished mid-write */ }
    }
}

function finish(r, code) {
    if (r.finished) return;
    r.finished = true;
    r.code = code;
    r.endedAt = Date.now();
    broadcast(r, 'done', { id: r.id, code });
    for (const res of r.clients) {
        try { res.end(); } catch { /* already gone */ }
    }
    r.clients.clear();
    log(`run ${r.id} finished, exit ${code}`);
}

function startRun() {
    const r = {
        id: Date.now().toString(36),
        startedAt: Date.now(),
        endedAt: null,
        lines: [],
        finished: false,
        code: null,
        clients: new Set(),
    };
    run = r;

    // Local execution: the script lives on this host. `bash -lc` for the PATH
    // reason above; stdin closed so nothing can block waiting on it.
    // detached: its own process group, so a Ctrl-C in the terminal that
    // started this server does not take the half-finished reset with it.
    const child = spawn('bash', ['-lc', CMD], {
        cwd: HOME,
        detached: true,
        stdio: ['ignore', 'pipe', 'pipe'],
    });

    r.child = child;
    log(`run ${r.id} started: bash -lc ${CMD} (pid ${child.pid})`);

    const push = (line) => {
        r.lines.push(line);
        if (r.lines.length > MAX_LINES) r.lines.shift();
        broadcast(r, 'line', line);
    };

    let buf = '';
    const onData = (chunk) => {
        buf += chunk.toString('utf8');
        let i;
        while ((i = buf.indexOf('\n')) >= 0) {
            push(buf.slice(0, i).replace(/\r$/, ''));
            buf = buf.slice(i + 1);
        }
    };
    child.stdout.on('data', onData);
    child.stderr.on('data', onData);

    child.on('error', (err) => {
        push(`spawn error: ${err.message}`);
        finish(r, -1);
    });

    child.on('close', (code, signal) => {
        if (buf.length) push(buf);
        if (code === null) push(`resetplex.sh terminated by signal ${signal}`);
        finish(r, code === null ? -1 : code);
    });

    return r;
}

function snapshot() {
    if (!run) return { running: false, id: null, code: null, lines: [] };
    return {
        running: !run.finished,
        id: run.id,
        code: run.code,
        startedAt: run.startedAt,
        endedAt: run.endedAt,
        lines: run.lines.slice(),
    };
}

// ------------------------------------------------------------------ routing

function cors(headers) {
    if (CORS_ORIGIN) headers['Access-Control-Allow-Origin'] = CORS_ORIGIN;
    return headers;
}

function attach(req, res) {
    // Start a run, or join the one already in flight (a refresh mid-reset
    // should watch the same reset, not launch a second one).
    const r = run && !run.finished ? run : startRun();

    res.writeHead(200, cors({
        'Content-Type': 'text/event-stream; charset=utf-8',
        'Cache-Control': 'no-cache, no-transform',
        'Connection': 'keep-alive',
        'X-Accel-Buffering': 'no',   // nginx; apache streams chunked as-is
    }));
    res.write(': connected\n\n');
    res.write(`event: run\ndata: ${JSON.stringify({ id: r.id, startedAt: r.startedAt })}\n\n`);

    // Replay what the run has produced so far, then follow it live.
    for (const line of r.lines) {
        res.write(`event: line\ndata: ${JSON.stringify(line)}\n\n`);
    }

    if (r.finished) {
        res.write(`event: done\ndata: ${JSON.stringify({ id: r.id, code: r.code })}\n\n`);
        res.end();
        return;
    }

    r.clients.add(res);
    const beat = setInterval(() => {
        try { res.write(': ping\n\n'); } catch { /* closing */ }
    }, HEARTBEAT_MS);

    // The child is deliberately NOT killed here: closing the tab mid-reset
    // still lets Plex finish coming back up.
    const drop = () => {
        clearInterval(beat);
        r.clients.delete(res);
    };
    req.on('close', drop);
    res.on('close', drop);
}

const MIME = {
    '.html': 'text/html; charset=utf-8',
    '.js': 'text/javascript; charset=utf-8',
    '.css': 'text/css; charset=utf-8',
    '.svg': 'image/svg+xml',
    '.ico': 'image/x-icon',
    '.png': 'image/png',
    '.json': 'application/json; charset=utf-8',
};

function serveStatic(req, res, urlPath) {
    const rel = urlPath === '/' ? 'index.html' : decodeURIComponent(urlPath).replace(/^\/+/, '');
    const file = path.resolve(PUBLIC_DIR, rel);
    if (file !== PUBLIC_DIR && !file.startsWith(PUBLIC_DIR + path.sep)) {
        res.writeHead(403, { 'Content-Type': 'text/plain' });
        res.end('forbidden');
        return;
    }
    fs.readFile(file, (err, body) => {
        if (err) {
            res.writeHead(404, { 'Content-Type': 'text/plain' });
            res.end('not found');
            return;
        }
        res.writeHead(200, {
            'Content-Type': MIME[path.extname(file).toLowerCase()] || 'application/octet-stream',
            'Cache-Control': 'no-cache',
        });
        res.end(body);
    });
}

function json(res, code, body) {
    const text = JSON.stringify(body);
    res.writeHead(code, cors({
        'Content-Type': 'application/json; charset=utf-8',
        'Cache-Control': 'no-cache',
    }));
    res.end(text);
}

const server = http.createServer((req, res) => {
    const urlPath = (req.url || '/').split('?')[0];

    if (urlPath === '/api/actions/resetplex/state') {
        if (req.method !== 'GET') return json(res, 405, { error: 'method not allowed' });
        return json(res, 200, snapshot());
    }

    if (urlPath === '/api/actions/resetplex') {
        // EventSource is GET-only, which is why this is a GET.
        if (req.method !== 'GET') return json(res, 405, { error: 'method not allowed' });
        return attach(req, res);
    }

    if (req.method !== 'GET' && req.method !== 'HEAD') {
        return json(res, 405, { error: 'method not allowed' });
    }
    return serveStatic(req, res, urlPath);
});

function log(msg) {
    process.stdout.write(`[${new Date().toISOString()}] ${msg}\n`);
}

if (!fs.existsSync(SCRIPT)) {
    // Not fatal: the script may appear later, and the failure is visible in
    // the log pane anyway. Say so loudly at startup though.
    log(`WARNING: ${SCRIPT} does not exist — a reset will fail until it does`);
}

server.listen(PORT, HOST, () => {
    log(`resetplex-gui listening on http://${HOST}:${PORT}  (runs locally: ${CMD})`);
});

for (const sig of ['SIGINT', 'SIGTERM']) {
    process.on(sig, () => {
        log(`${sig} received, shutting down`);
        if (run && !run.finished && run.child) {
            // The reset is a stop/start sequence; killing it half-way would
            // leave Plex down, so it is not signalled here. (systemd still
            // reaps the cgroup on `systemctl stop`; KillMode=mixed in the
            // unit gives it TimeoutStopSec to finish first.)
            log(`run ${run.id} (pid ${run.child.pid}) left running`);
            run.child.unref();
        }
        server.close(() => process.exit(0));
        setTimeout(() => process.exit(0), 2000).unref();
    });
}
