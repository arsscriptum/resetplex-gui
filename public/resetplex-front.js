'use strict';
//
// The reset icon: opens the SSE stream, streams resetplex.sh output into the
// <pre>, and reflects stop/start/ready in the button + status line.
//

(function () {
    const ENDPOINT = '/api/actions/resetplex';
    const btn = document.getElementById('btn-resetplex');
    const log = document.getElementById('resetplex-log');
    const status = document.getElementById('resetplex-status');

    let es = null;

    function setStatus(text, cls) {
        if (!status) return;
        status.textContent = text;
        status.className = 'status' + (cls ? ' ' + cls : '');
    }

    function append(line) {
        const atBottom = log.scrollHeight - log.scrollTop - log.clientHeight < 40;
        log.hidden = false;
        log.textContent += line + '\n';
        if (atBottom) log.scrollTop = log.scrollHeight;
    }

    function busy() {
        btn.disabled = true;
        btn.classList.remove('ok', 'err');
        btn.classList.add('spin');
        setStatus('Resetting…', 'busy');
    }

    function settle(code) {
        btn.disabled = false;
        btn.classList.remove('spin');
        btn.classList.add(code === 0 ? 'ok' : 'err');
        setStatus(code === 0 ? 'Plex is running' : 'Reset failed (exit ' + code + ')',
                  code === 0 ? 'ok' : 'err');
    }

    function listen() {
        busy();
        es = new EventSource(ENDPOINT);

        es.addEventListener('line', (e) => append(JSON.parse(e.data)));

        es.addEventListener('done', (e) => {
            const code = JSON.parse(e.data).code;
            es.close();
            es = null;
            settle(code);
        });

        es.onerror = () => {
            // Transport dropped (server restart, network blip). The reset on
            // mini keeps going; the state endpoint tells us where it ended up.
            if (!es) return;
            es.close();
            es = null;
            setStatus('Lost the stream, checking…', 'busy');
            setTimeout(resync, 1500);
        };
    }

    function resync() {
        fetch(ENDPOINT + '/state', { cache: 'no-store' })
            .then((r) => r.json())
            .then((s) => {
                if (s.running) { attachRunning(s); return; }
                if (s.id === null) { btn.disabled = false; btn.classList.remove('spin'); setStatus('Ready'); return; }
                log.hidden = s.lines.length === 0;
                log.textContent = s.lines.join('\n') + (s.lines.length ? '\n' : '');
                log.scrollTop = log.scrollHeight;
                settle(s.code);
            })
            .catch(() => {
                btn.disabled = false;
                btn.classList.remove('spin');
                btn.classList.add('err');
                setStatus('Backend unreachable', 'err');
            });
    }

    function attachRunning(s) {
        // A reset is already in flight (another tab, or this page was
        // reloaded mid-reset): follow it instead of starting another.
        log.textContent = '';
        log.hidden = true;
        listen();
    }

    btn.addEventListener('click', () => {
        if (es) return;
        log.textContent = '';
        log.hidden = true;
        listen();
    });

    // On load, show the last run or join one in progress.
    resync();
})();
