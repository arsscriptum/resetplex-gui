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