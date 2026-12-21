"""Optional voices (Enpe, Antalia) through the real bridge and Worker files in a browser, as the app's WKWebView runs them:
progress events during synthesis, separate normalisation/synthesis stages, and the WebAssembly preflight.

Needs the downloaded, hash-verified packs:
  python3 scripts/voicepack/fetch_antalia.py              (build/antalia-pack)
  python3 scripts/voicepack/fetch_enpe.py                 (build/enpe-pack)
  python3 tests/test_alt_voices_browser.py
"""
from pathlib import Path
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
import threading, shutil, sys
from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / 'App/Resources/EMA'
PACKS = {'models-enpe': ROOT / 'build/enpe-pack', 'models-antalia': ROOT / 'build/antalia-pack'}
for name, folder in PACKS.items():
    if not folder.is_dir():
        sys.exit(f'{folder} yok: önce paketi indir (bkz. dosya başı).')

class Handler(SimpleHTTPRequestHandler):
    """Serves the bundled EMA folder and, like LoopbackAssetServer's overlays, the packs below models-enpe/ and models-antalia/."""
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(ASSETS), **kwargs)
    def translate_path(self, path):
        clean = path.split('?', 1)[0].lstrip('/')
        head, _, rest = clean.partition('/')
        if head in PACKS:
            return str(PACKS[head] / rest)
        return super().translate_path(path)
    def log_message(self, *args): pass
    def end_headers(self):
        self.send_header('Content-Security-Policy', "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self'; worker-src 'self'; connect-src 'self'")
        super().end_headers()

server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
origin = f'http://127.0.0.1:{server.server_port}'
TEXT = ('Merhaba. Bugün hava çok güzel. Akşam yürüyüşe çıkalım mı? Sahil yolunda yürürken denizin sesini dinleriz. '
        'Sonra küçük bir kafede oturur, sıcak bir çay içeriz. Hafta sonu için de bir plan yapalım; belki şehir dışına çıkarız, '
        'belki de evde kitap okuyarak dinleniriz. Senin fikrin nedir, hangisini istersin?')  # > 300 characters: several Antalia chunks
try:
    with sync_playwright() as p:
        browser = p.chromium.launch(executable_path=shutil.which('chromium') or p.chromium.executable_path, args=['--no-sandbox'])
        context = browser.new_context(service_workers='block')
        external = []
        def route_handler(route):
            if route.request.url.startswith(origin + '/'): route.continue_()
            else: external.append(route.request.url); route.abort()
        context.route('**/*', route_handler)
        for worker, voice in [('alt/enpe-worker.js', 'kadin_1'), ('alt/antalia-worker.js', 'antalia_erkek')]:
            page = context.new_page()
            page.add_init_script("window.emaTestEvents = []; window.addEventListener('ema-diagnostic', e => window.emaTestEvents.push(e.detail));")
            page.goto(origin + '/index.html')
            page.wait_for_function('window.emaReady === true')
            result = page.evaluate('arg => window.synthesize(arg.text, crypto.randomUUID(), {workerFile: arg.file, timeoutMs: 600000})',
                                   {'text': TEXT, 'file': f'{worker}?voice={voice}'})
            assert result['sampleRate'] == 48000 and result['samples'] > 48000 and result['rms'] > 1e-4, (voice, result['samples'])
            events = page.evaluate('window.emaTestEvents')
            order = [(e.get('stage'), e.get('status') or e.get('kind')) for e in events if e.get('stage') in ('normalization', 'synthesis')]
            # The synthesis must run under its own stage (Antalia rendered everything under "normalization" before),
            # and every sentence/chunk reports progress while it runs.
            assert order.index(('normalization', 'success')) < order.index(('synthesis', 'running')) < order.index(('synthesis', 'progress')), (voice, order)
            assert order.index(('synthesis', 'progress')) < order.index(('synthesis', 'success')), (voice, order)
            progress = [e['detail'] for e in events if e.get('kind') == 'progress']
            assert len(progress) >= 2, (voice, progress)
            print(f'{voice}: {result["samples"] / 48000:.2f} s ses, ilerleme olayları: {progress}', flush=True)
            page.close()
        assert not external, external
        browser.close()
finally:
    server.shutdown()
print('Alternative voices through bridge + Worker: progress events and stage order passed.')
