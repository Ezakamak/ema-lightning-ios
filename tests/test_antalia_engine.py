"""Optional Antalia-2 Mini voice on the real bundled engine path: bridge.js -> module Worker (alt/antalia-worker.js) ->
onnxruntime-web WASM, models served from /models-antalia/ exactly like the app's loopback overlay (only the pinned file names),
every other network request blocked. Prerequisite: python3 scripts/voicepack/fetch_antalia.py   (verified files in build/antalia-pack)
Usage: python3 tests/test_antalia_engine.py [pack-dir]"""
from pathlib import Path
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
import threading, json, base64, wave, io, os, sys, shutil, time
from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / 'App/Resources/EMA'
PACK = Path(sys.argv[1] if len(sys.argv) > 1 else os.environ.get('ANTALIA_PACK_DIR', ROOT / 'build/antalia-pack')).resolve()
ALLOWED = {f['name'] for f in json.loads((ROOT / 'scripts/voicepack/antalia-pack.json').read_text())['files']}
if not all((PACK / n).is_file() for n in ALLOWED):
    sys.exit(f'Antalia paketi eksik: {PACK}\nÖnce: python3 scripts/voicepack/fetch_antalia.py')

class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(ASSETS), **kwargs)
    def log_message(self, *args): pass
    def translate_path(self, path):
        clean = path.split('?')[0]
        if clean.startswith('/models-antalia/'):
            name = clean[len('/models-antalia/'):]
            return str(PACK / name) if name in ALLOWED else str(PACK / '__not_allowed__')
        return super().translate_path(path)
    def end_headers(self):
        self.send_header('Content-Security-Policy', "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self'; worker-src 'self'; connect-src 'self'")
        super().end_headers()

def browser_rss_mb():
    """(busiest process, sum of all) RSS in MB over the Chromium processes started by this test (same method as the Enpe measurement)."""
    sizes = []
    for entry in os.listdir('/proc'):
        if not entry.isdigit(): continue
        try:
            cmd = Path(f'/proc/{entry}/cmdline').read_bytes().split(b'\0')[0]
            if b'chrom' not in cmd and b'headless_shell' not in cmd: continue
            for line in Path(f'/proc/{entry}/status').read_text().splitlines():
                if line.startswith('VmRSS:'): sizes.append(int(line.split()[1]) / 1024)
        except Exception:
            pass
    return (max(sizes, default=0), sum(sizes))

server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
origin = f'http://127.0.0.1:{server.server_port}'
out = ROOT / 'build/antalia-engine'
out.mkdir(parents=True, exist_ok=True)
peak = [0.0, 0.0]; stop = threading.Event()
try:
    with sync_playwright() as p:
        browser = p.chromium.launch(executable_path=shutil.which('chromium') or p.chromium.executable_path, args=['--no-sandbox'])
        def sampler():
            while not stop.is_set():
                busiest, total = browser_rss_mb()
                peak[0] = max(peak[0], busiest); peak[1] = max(peak[1], total)
                time.sleep(0.2)
        context = browser.new_context(service_workers='block')
        external = []
        def route_handler(route):
            if route.request.url.startswith(origin + '/'): route.continue_()
            else: external.append(route.request.url); route.abort()
        context.route('**/*', route_handler)
        page = context.new_page()
        page.on('pageerror', lambda e: print('browser error:', e, flush=True))
        page.add_init_script("window.emaTestEvents = []; window.addEventListener('ema-diagnostic', e => window.emaTestEvents.push(e.detail));")
        page.goto(origin + '/index.html')
        page.wait_for_function('window.emaReady === true')
        worker = 'alt/antalia-worker.js?voice=antalia_erkek'
        cases = ['Merhaba dünya.', 'Randevunuz 14 Ekim Salı günü saat 15:30\'da, Dr. Ayşe Yılmaz ile.', 'Toplam tutar 1.250,75 TL. Ödemeyi 3 taksitle yapabilirsiniz.']
        threading.Thread(target=sampler, daemon=True).start()
        for i, text in enumerate(cases):
            t0 = time.time()
            result = page.evaluate('arg => window.synthesize(arg.text, crypto.randomUUID(), {workerFile: arg.worker, timeoutMs: 120000, bootTimeoutMs: 20000, pronunciations: []})', {'text': text, 'worker': worker})
            wall = time.time() - t0
            audio = base64.b64decode(result.pop('wav'))
            with wave.open(io.BytesIO(audio)) as wav:
                assert wav.getframerate() == 48000 and wav.getnchannels() == 1 and wav.getsampwidth() == 2
                assert wav.getnframes() == result['samples'] > 4800 and result['rms'] > 1e-3 and 0 < result['peak'] < 1
            assert not any(c.isdigit() for c in result['normalized']), result['normalized']
            (out / f'antalia-{i}.wav').write_bytes(audio)
            print(json.dumps({'input': text, 'seconds': round(result['samples'] / 48000, 2), 'wall_s': round(wall, 2), 'normalized': result['normalized']}, ensure_ascii=False), flush=True)
        events = page.evaluate('window.emaTestEvents')
        for stage in ['worker', 'runtime', 'normalizer', 'textModel', 'soundModel', 'normalization', 'synthesis', 'wav']:
            assert any(e.get('stage') == stage and e.get('status') == 'running' for e in events), stage
            assert any(e.get('stage') == stage and e.get('status') == 'success' for e in events), stage
        # A voice the worker does not know and a file that is not in the allow-list must fail loudly, never fall back silently.
        error = page.evaluate("""async () => { try { await window.synthesize('Merhaba.', crypto.randomUUID(), {workerFile: 'alt/antalia-worker.js?voice=baska', timeoutMs: 20000}); return ''; } catch (e) { return String(e.message); } }""")
        assert 'unknown voice' in error.lower(), error
        status = page.evaluate("async () => (await fetch('/models-antalia/evil.onnx')).status")
        assert status == 404, status
        # Cancellation must reject the request and leave the engine usable.
        assert page.evaluate("""async (worker) => { const p = window.synthesize('İptal edilecek uzun bir metin.', crypto.randomUUID(), {workerFile: worker}).then(() => false, () => true); window.cancelSynthesis(); return await p; }""", worker)
        recovered = page.evaluate('async (worker) => window.synthesize("Yeniden merhaba.", crypto.randomUUID(), {workerFile: worker})', worker)
        assert recovered['samples'] > 4800
        assert not external, external
        stop.set()
        print(f'Tepe bellek (Chromium RSS, Linux x86, WASM tek iş parçacığı; cihaz DEĞİL): en yoğun işlem {peak[0]:.0f} MB, tüm işlemler toplamı {peak[1]:.0f} MB')
        browser.close()
finally:
    server.shutdown()
print('Antalia: gerçek köprü + Worker + onnxruntime-web zinciri, WAV geçerliliği, ses/dosya izin listesi ve iptal sonrası toparlanma geçti.')
