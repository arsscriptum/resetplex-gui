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