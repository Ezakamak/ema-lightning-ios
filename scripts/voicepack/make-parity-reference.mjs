// SPDX-License-Identifier: Apache-2.0
// Records what the shipped JavaScript voices (App/Resources/EMA/alt) produce, as the reference for their native Swift ports
// in Packages/EMANativeCore (AlternativeVoiceParityTests).
//   node scripts/voicepack/make-parity-reference.mjs --text    -> tests/fixtures/alt-voice-text-parity.json (committed)
//   node scripts/voicepack/make-parity-reference.mjs --check   -> fails if the committed file no longer matches the JavaScript
//   node scripts/voicepack/make-parity-reference.mjs --audio   -> build/alt-parity/*.f32 + index.json (not committed)
//     The Enpe graphs are INT8 and ONNX Runtime's WebAssembly and native kernels round differently (39-54 dB per step),
//     which the flow steps amplify. So the Enpe JavaScript runs here on the native runtime as well, to compare the port and
//     not the kernels:  npm i --prefix build/ort-node --ignore-scripts onnxruntime-node@1.30.0
// Needs the pinned packs: scripts/voicepack/fetch_antalia.py --samples and scripts/voicepack/fetch_enpe.py.
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const assets = path.join(root, 'App/Resources/EMA');
const packs = { antalia: path.join(root, 'build/antalia-pack'), enpe: path.join(root, 'build/enpe-pack') };
const fixture = path.join(root, 'tests/fixtures/alt-voice-text-parity.json');
const load = (name) => import(pathToFileURL(path.join(assets, name)).href);
const read = (dir, name) => { const b = fs.readFileSync(path.join(dir, name)); return b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength); };
const enpe = await load('alt/enpe-engine.js');
const frontend = await (await load('alt/antalia-frontend.js')).loadFrontendFromBytes(read(packs.antalia, 'frontend-data.json.gz'));
const { splitModelText } = await load('alt/antalia-engine.js');

const handwritten = String.raw`Merhaba dünya.
merhaba bugün hava nasıl bence çok güzel ama yarın yağmur yağacakmış
günaydın
Harika
Bu akşam bize geliyor musun
kağıt mekan rüzgar hikayesi lazım, zeka ve dükkan
Dr. Ayşe Yılmaz, Prof. Dr. Mehmet Öz ve Av. Can Bey geldi; vb. konular görüşüldü.
Saat 14:30'da 3 kişi, 09:05'te 12 kişi, 23:59:59'da kimse yoktu.
Toplam 1.250,75 TL, 3 taksit. %25 indirim, %3,5 faiz, 50% kâr.
₺1.250,50 ödedi, $25.99 verdi, 100 USD, 15,5 €, £20
0532 123 45 67 numarasını veya +90 212 555 44 33'ü arayın.
TR12 3456 7890 1234 5678 9012 34 numaralı IBAN'a gönderin.
15.10.2026 tarihinde, 2026-10-15 günü, 15/10/2026, 32.13.2026
info@example.com adresine yaz, https://www.patientdesk.ai/tr/fiyat sayfasına bak.
II. Selim ve IV. Murat, XX. Yüzyıl, Kanuni Sultan Süleyman I. Dünya Savaşı
Günde 2x1 tablet, 5 mg/kg, 120/80 mmHg, 3x4 metre, 90 km/sa, 45 m2, 10 cm3
A Rh+ kan, 0 Rh(-) kan, HbA1c 6,5, H. pylori, pH 7,4, H2O
TBMM, SGK, TRT, NATO, CEO, FBI, OK, İETT ve YÖK toplandı.
BU METİN TAMAMEN BÜYÜK HARFLERLE YAZILMIŞTIR VE OKUNMASI GEREKİR
iPhone 15 Pro'yu MacBook'a bağladım. WhatsApp'tan yazdı, YouTube'da izledi, ChatGPT'ye sordu.
Instagram, ınstagram, İnstagram, NIKE, Nıke, Spotify'da
meeting'e katıldım, deadline yaklaşıyor, feedback verdim, check-in yaptık
D vitamini, B 12 vitamini, C ve D vitamini, A. Yılmaz, E, O, I
1/2, 3/4, 7/24, 15/20, 100/250
-5 derece, −12°C, 25 °C, 3 + 4 = 7
3-5 gün, 10:00-12:30, 2023-24 sezonu, 2020-2024, Pzt-Cum, Pazartesi - Cuma
1. sınıf, 2. kat, 3.lük, 21'inci, 5inci, 100. yıl
Atatürk Mah. Cumhuriyet Cad. Gül Sok. No: 15 D: 4 Kadıköy/İstanbul
34 ABC 123 plakalı araç, A4 kağıt, B2B satış, 5G, 4K
sn. Yılmaz, Sn. Kaya, 5 sn, 10 dk, 3 sa, 250 ml, 1,5 L, 16 GB RAM
😀 Harika bir gün! 🎉🎉 #mutluluk **kalın** __alt__ • madde → sonuç & devamı
"Tırnak içinde" ‘tek tırnak’ “çift” «köşeli» (parantez) [köşeli]
İstanbul'da 5'te, 3'üncü, 10'dan 15'e, 20'si, 4'ün, 1'i
1000000 kişi, 1.000.000 kişi, 1 milyon, 1.234.567.890,12 lira, 999999999999 adet
0,5 0.25 007 00 0 01 0001 5,05
on beş buçuk; yarım. ne dersin? tamam! peki...
Uluslararası ilişkiler: ABD-Çin, Türkiye-AB (2024).
www.trthaber.com ve hurriyet.com.tr/gundem adresleri
s. 45, Tel: 0216 111 22 33, no:5, No. 7
X-ray, x ray, e-Devlet, e-mail, Wi-Fi, USB-C
a
B
ğ
...
?!
12345678901234567890
çok uzun bir cümle yazıyorum ki bölme kuralları çalışsın ve model bu cümleyi parçalara ayırsın çünkü yüz altmış beş karakterden uzun olan cümleler önce virgülden sonra boşluktan bölünüyor ve hiçbir sözcük ortadan kesilmiyor diye umuyoruz bakalım öyle mi
Birinci bölüm, ikinci bölüm, üçüncü bölüm; dördüncü bölüm: beşinci bölüm, altıncı bölüm, yedinci bölüm, sekizinci bölüm, dokuzuncu bölüm, onuncu bölüm, on birinci bölüm, on ikinci bölüm, on üçüncü bölüm, on dördüncü bölüm, on beşinci bölüm, on altıncı bölüm, on yedinci bölüm, on sekizinci bölüm, on dokuzuncu bölüm, yirminci bölüm.
Bildirim: Ahmet'ten 3 yeni mesaj, 2 dk önce. Pil %87, şarj oluyor
Düğme, Gönder. Seçmek için çift dokunun.
Ayarlar, sekme, 4/5, seçili
Toplam 1.250,75 TL ödedim. 1.000.000 kişi geldi; 1,250.75 ve 1,000,000 da yazılır.
Elma, armut vb. aldık. Kalem vb. Sonra gittik. Kod 1234567890123. Hepsi vb.
Saat 14.30'da, saat 9:05, 12.05.2026'da, 2. Dünya Savaşı, yıl 2020. Sonra 21'inci
5kg elma, 1,5L su, 10,00 TL, 5 milyon TL'ye, 100 TL'lik, $25.99'a, 1.2.3, 192.168.1.1, 1,2,3
T.C. Ankara, M.Ö. 300, M. S. 5, Öğr. Gör. Can, Dr. Öğr. Üyesi Ali, 5 sn. bekle, 10 dk. Bitti, Sınav. Geldi
1453. Sok. No: 5, Gül sok. no:3, Fişi sok. Sonra, Atatürk Bulv. Lale Apt. Kat 2, M.Kemal, A.B.D. gitti, A.Ş. kuruldu, E. coli, Dr. H. Can
II. Selim, IV. Murat, XXIX. madde, V. Murat, V. Hugo, X. bölüm, XXXVIII. Olimpiyat, Bölüm III. Bitti II.
2 x 3x4, 5 cm x 10 cm, 1920×1080, a × b, 3 kg. aldı, 3 kg. Aldı, 5 µg/kg/dk, 100 TL/kg, ₺50/m², 10 m/s, 100 km/sa'e, 80–90 km/h, -5 km/sa, 12,5 km/saat, 5 kg/Ankara
kaç km/sa, m2 fiyatı, kaç GB'lık, 220V, 1.500 W, 45°, 98,6 °F, 5 m, 5 l, 3 gr, 5 mm², 2 dk/gün, 5 kgx
0 Rh +, AB Rh(-), Rh-negatif, Rh faktörü, A+ sınıf, C++ dili, 18+, a + b, x=5, Ali & Veli, R&B
Ali.Veli+test@Mail-Site.com.tr'ye yaz! @kullanici_1 için INFO@ORNEK.COM. http://a.xyz/b?c=1&d=2#e, www.site.org/. Trendyol.com'dan, geldi.com.trx, ornek.io? s. 5-7, Tel. 0532
Uzun   boşluk  5   kg ve 12345678901234567890123456789012345678901234567890 sayı`.split('\n');

/** Seeded sentences that mix the constructs above, so the ports are compared on combinations nobody wrote by hand. */
function generated(count) {
  let a = 20261222;
  const rnd = () => { a = (a + 0x6D2B79F5) >>> 0; let t = Math.imul(a ^ (a >>> 15), a | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
  const pick = (list) => list[Math.floor(rnd() * list.length)], n = (max) => Math.floor(rnd() * max);
  const word = () => pick(handwritten[n(handwritten.length)].split(/\s+/));
  const make = [
    () => `${n(32)}.${n(14)}.${1900 + n(150)}`, () => `${n(26)}:${String(n(60)).padStart(2, '0')}`, () => `${n(26)}.${String(n(60)).padStart(2, '0')}'da`,
    () => `%${n(101)}`, () => `${n(1000)},${n(100)}`, () => `${n(1000)}.${String(n(1000)).padStart(3, '0')} TL`, () => `${pick(['₺', '$', '€', '£'])}${n(9999)}`,
    () => `${n(3000)}. ${pick(['kat', 'Yıl', 'madde', 'Ankara'])}`, () => `${n(200)} ${pick(['km', 'kg', 'mg', 'GB', 'm2', 'dk', 'sn', 'cc', 'lt', 'm'])}`,
    () => `${n(12)}/${n(12)}`, () => `${n(40)}-${n(40)}`, () => `${n(50)}x${n(9)}`, () => `${n(1000)}'${pick(['e', 'te', 'den', 'ün', 'üncü', 'yi', 'nin', 'lik'])}`,
    () => pick(['Dr.', 'Prof.', 'Av.', 'vb.', 'vs.', 'örn.', 'No.', 'Sn.', 'Mah.', 'bkz.', 'Doç.']), () => pick(['TBMM', 'SGK', 'CNN', 'PTT', 'KDV', 'NTV', 'ODTÜ', 'AFAD', 'TÜBİTAK']),
    () => pick(['Google', 'Facebook', 'laptop', 'update', 'Netflix', 'software', 'computer', 'online', 'the', 'and', 'email', 'iCloud', 'PowerPoint', 'LinkedIn', 'JavaScript']) + pick(['', '\'da', '\'ı', '’ın', '\'dan']),
    () => pick(['III.', 'V.', 'IX', 'XIV.', 'Selim II', 'II. Mahmut']), () => String.fromCodePoint(pick([0x1F600, 0x2764, 0x2022, 0x2192, 0x26A0, 0x2705])),
    () => pick(['(', ')', '"', '/', ' - ', ' – ', '&', '+', '=', '*', '...', ';', ':']), () => pick('ABCÇDEFGĞHIİJKLMNOÖPRSŞTUÜVYZQWX'.split('')) + pick(['', '.', ',', ' 3']),
  ];
  return Array.from({ length: count }, () => {
    const parts = Array.from({ length: 2 + n(14) }, () => (rnd() < 0.55 ? word() : pick(make)()));
    return parts.join(' ') + pick(['', '.', '?', '!', ',', '...']);
  });
}
const samples = JSON.parse(fs.readFileSync(path.join(packs.antalia, 'reference/samples.json'), 'utf8')).samples.map((s) => s.text);

function textCases() {
  const warn = console.warn; console.warn = () => {};
  const cases = [...handwritten, ...samples, ...generated(1200)].map((text) => {
    const model = frontend.modelText(text);
    return { text, enpe: enpe.EnpeEngine.prototype.prepare.call({}, text, []), antalia: model, chunks: splitModelText(model) };
  });
  console.warn = warn;
  return '{"cases":[\n' + cases.map((c) => JSON.stringify(c)).join(',\n') + '\n]}\n';
}

const mode = process.argv[2];
if (mode === '--text') { fs.writeFileSync(fixture, textCases()); console.log(fixture); }
else if (mode === '--check') {
  if (fs.readFileSync(fixture, 'utf8') !== textCases()) { console.error('alt-voice-text-parity.json is out of date: run with --text and review the difference'); process.exit(1); }
  console.log('alt-voice-text-parity.json matches the shipped JavaScript.');
} else if (mode === '--audio') {
  const ort = await load('runtime/ort.wasm.min.mjs');
  ort.env.wasm.numThreads = 1; ort.env.wasm.proxy = false; ort.env.wasm.wasmPaths = path.join(assets, 'runtime') + '/';
  const out = path.join(root, 'build/alt-parity');
  fs.mkdirSync(out, { recursive: true });
  const index = [];
  const save = (id, voice, text, speed, audio) => {
    fs.writeFileSync(path.join(out, id + '.f32'), Buffer.from(audio.buffer, audio.byteOffset, audio.byteLength));
    index.push({ id, voice, text, speed, samples: audio.length });
    console.log(id, (audio.length / 48000).toFixed(2) + ' s');
  };
  const texts = ['Merhaba, bugün hava çok güzel.', 'Saat 14:30. Toplam 1.250 lira ödedim, teşekkürler!', 'Gönder'];
  const native = createRequire(path.join(root, 'build/ort-node/package.json'))('onnxruntime-node');
  const cpu = { Tensor: native.Tensor, InferenceSession: { create: (b, o) => native.InferenceSession.create(b, { ...o, executionProviders: ['cpu'] }) } };
  const engine = await enpe.EnpeEngine.load(cpu, JSON.parse(fs.readFileSync(path.join(packs.enpe, 'config.json'), 'utf8')), async (n) => read(packs.enpe, n));
  for (const [i, voice, speed] of [[0, 'kadin_1', 1], [1, 'erkek_3', 1], [2, 'kadin_2', 1], [0, 'erkek_5', 1.5]])
    save(`enpe-${voice}-${i}`, voice, texts[i], speed, await engine.synthesize(engine.prepare(texts[i]), voice, { speed, seed: 42 }));
  const pipeline = await load('alt/antalia-pipeline.js');
  const antalia = await pipeline.loadAntalia(ort, async (n) => read(packs.antalia, n));
  for (const [i, text] of [...texts, 'Özel öğrenciler ırmağın kenarında oturdu.'].entries())
    save(`antalia-${i}`, 'antalia_erkek', text, 1, (await pipeline.renderAntalia(antalia, text, { seed: 42 })).audio);
  save('antalia-fast', 'antalia_erkek', texts[1], 1.5, (await pipeline.renderAntalia(antalia, texts[1], { seed: 42, speed: 0.95 * 1.5 })).audio);
  fs.writeFileSync(path.join(out, 'index.json'), JSON.stringify({ seed: 42, cases: index }, null, 1));
} else { console.error('usage: --text | --check | --audio'); process.exit(2); }
