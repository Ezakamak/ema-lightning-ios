# Telaffuz yayın runbook'u (HAZIRLIK — çalıştırılmadı, üretim yetkisi değildir)

Bu belge komutları ve sırayı hazırlar. **Hiçbir Cloudflare komutu bu oturumda çalıştırılmadı**; canlı dağıtım, D1 import veya Worker deploy
için sahibinin açık onayı gerekir. Diğer Cloudflare projelerine, alan adlarına ve Wager/Casino kaynaklarına dokunulmaz.
Ayrıntılar: [PRONUNCIATION-V2.tr.md](PRONUNCIATION-V2.tr.md), `cloudflare/pronunciation-api/README.md`.

## 0. Girdi yalnızca insan dinlemesinden gelir
1. `python3 scripts/pronunciation-review-gate.py --worklist build/queue.csv 300` — dinleme kuyruğu (öncelik sırası yalnızca emek sırasıdır).
2. İnsan dinler ve CSV'deki satırları doldurur: `verdict(approve/reject)`, `reviewer` (adı), `date` (YYYY-AA-GG) ve **`listened(yes)` = yes** (kişi gerçekten dinledi). Doldurulmuş CSV `python3 scripts/pronunciation-review-gate.py --import-csv build/queue.csv` ile `data/pronunciation/reviews.jsonl` kayıtlarına (`method: "listening"`) dönüşür; bu işlem **yalnızca** dört alanı da dolu satırları alır, eksik/yanlış satır varsa hiçbir şey yazmaz. Otomatik/AI kaydı kabul edilmez; bu betik kimsenin yerine dinlemez.
3. `python3 scripts/pronunciation-review-gate.py --report` sıfır problem vermeli; `--emit-batch build/batch.json 500` onaylı kayıtları üretir.
4. Batch, gözden geçirilmiş seed'e (`scripts/prepare-pronunciation-seed.mjs` çıktısı) eklenir; Türkçe bağlam/çakışma/lisans kontrolü (CMUdict BSD-benzeri, `data/pronunciation/CMUDICT-LICENSE`) ayrıca işaretlenir.

## 1. Yerel ve CI doğrulaması (kaynak yeterli, sahte kanıt değil)
```sh
cd cloudflare/pronunciation-api && npm ci && npm test        # Miniflare D1: 13 test (2026-12-18 yerelde geçti)
node ../../tests/test-pronunciation-scale.mjs
```
`pronunciation.yml` (workflow_dispatch) aynı kontrolleri ve Swift senkronizasyon testlerini koşar.

## 2. İzole staging (üretim D1'e DOKUNMADAN)
```sh
npx wrangler d1 create ema_pronunciations_staging            # yeni, ayrı veritabanı; id'yi yeni bir staging wrangler dosyasına yaz
node scripts/release-v2.js ../../build/reviewed-seed.json <VERSION> ../../build/staging-v2.sql > ../../build/manifest-v2.json
npx wrangler d1 migrations apply ema_pronunciations_staging --remote -c wrangler.staging.jsonc
npx wrangler d1 execute ema_pronunciations_staging --remote -c wrangler.staging.jsonc --file ../../build/staging-v2.sql
npx wrangler deploy -c wrangler.staging.jsonc                 # workers_dev, route YOK, üretim route'u/hesap kaynakları değişmez
```
`wrangler.staging.jsonc` (yeni dosya, üretim dosyası kopyası): farklı `name`, farklı `database_id`, `routes` kaldırılmış, rate-limit `namespace_id` farklı.
Doğrulama: manifest → parçalar → hash; `ETag`/304; eksik parça yayını trigger'ı reddediyor mu; iOS simülatörü staging URL'sine yönlendirilerek `PronunciationSyncTests`.

## 3. Üretim (YALNIZCA sahibinin yazılı onayından sonra)
Ön koşul: `npx wrangler whoami` hesap `f675233e…` , D1 `ema_pronunciations`, route `speak.ekatech.net/api/v1/*` doğrulanır; dar kapsamlı token (D1 Edit, Workers Scripts Edit, Workers Routes Edit).
```sh
npx wrangler d1 export ema_pronunciations --remote --output ../../build/prod-backup-$(date +%F).sql     # geri alma yedeği
npx wrangler d1 migrations apply ema_pronunciations --remote                                             # yalnızca ek (additive) migration
npx wrangler d1 execute ema_pronunciations --remote --file ../../build/staging-v2.sql                    # parçalar + release (stable'a bağlamaz)
npx wrangler deploy --dry-run && npm run deploy
node scripts/smoke.js                                                                                   # canlı smoke
# staging doğrulandıktan sonra tek atomik pointer: release-v2.js'in promoteSQL(<VERSION>) çıktısı
```
## 4. Geri alma
- Pointer'ı eski sürüme **geri çevirme** (istemciler daha yüksek sürümü almışsa downgrade koruması reddeder).
- Doğru yol: eski onaylı içeriği **daha yüksek yeni sürüm** olarak yayınla (`release-v2.js` ile), sonra `promoteSQL`.
- Worker hatasında: önceki Worker sürümüne `npx wrangler rollback`; D1 parçaları değişmezdir, geri alma gerekmez.
- Felaket: yukarıdaki `d1 export` yedeği, yeni bir D1'e import edilerek incelenir; üretim veritabanı silinmez.
## 5. Bu belgenin sınırları
Komutların staging/üretim sırası ve `wrangler.staging.jsonc` dosyası hazırlık önerisidir; hiçbiri çalıştırılıp doğrulanmadı. 40.000 aday körlemesine etkinleştirilmez; yayın kümeleri yalnızca insan onaylı kayıtlardan oluşur.
