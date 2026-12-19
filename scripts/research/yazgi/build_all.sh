#!/usr/bin/env bash
# Yazgı-TTS-1 -> ONNX (INT8) + Core ML dönüşüm hattı. Yinelenebilir; GitHub Actions gerektirmez.
# Kullanım:  YAZGI_WORK=/büyük/disk/yazgi ./build_all.sh
# Gereken disk ≈ 2,5 GB (HF dosyaları 613 MB + ONNX fp32 320 MB + nicemlenmiş paketler + Core ML). İş bitince `rm -rf $YAZGI_WORK`.
set -euo pipefail
cd "$(dirname "$0")"
export YAZGI_WORK="${YAZGI_WORK:-$PWD/work}"; export YAZGI_HF="${YAZGI_HF:-$YAZGI_WORK/hf}"
REV=87c89ad84556fb3f1c171f7f88a37ddc0f806b04          # erkamk/yazgi-tts-1 (sabitlenmiş revizyon)
BASE=https://huggingface.co/erkamk/yazgi-tts-1/resolve/$REV
mkdir -p "$YAZGI_HF/voices" "$YAZGI_HF/yazgi_tts"
fetch() { [ -s "$YAZGI_HF/$1" ] || curl -fsSL "$BASE/$1" -o "$YAZGI_HF/$1"; }
for f in config.json LICENSE NOTICE README.md; do fetch $f; done
for f in __init__ api codec fast frontend model text turkish_text synth; do fetch yazgi_tts/$f.py; done
for v in male-01 male-02 male-03 male-04 female-01 female-02 female-03 female-04; do fetch voices/$v.npz; done
fetch model.pt; fetch codec.pt
echo "ba8acbd3831062a5ed8a7bd0822fc21f6c97bbb9c7992df7afd20958a2fd3041  $YAZGI_HF/model.pt" | sha256sum -c -
echo "34bb58a62d31341a800ec57569036c044bb8882693a4990fa6675c1d0787c70b  $YAZGI_HF/codec.pt" | sha256sum -c -
[ -d "$YAZGI_WORK/venv" ] || { python3 -m venv "$YAZGI_WORK/venv"; "$YAZGI_WORK/venv/bin/pip" -q install torch --index-url https://download.pytorch.org/whl/cpu; "$YAZGI_WORK/venv/bin/pip" -q install -r requirements.txt; }
PY="$YAZGI_WORK/venv/bin/python"
$PY 01_inspect.py; $PY 03_export_onnx.py; $PY 04_parity_onnx.py; $PY 06_quantize.py
$PY 14_package.py "$YAZGI_WORK/out/onnx_int8" "$YAZGI_WORK/out/pkg_int8"
$PY 14_package.py "$YAZGI_WORK/out/onnx_int8_lm" "$YAZGI_WORK/out/pkg_int8_lm"
# ölçümler (isteğe bağlı, uzun): $PY 02_baseline_torch.py; $PY 05_bench_ort.py ...; $PY 07_quality.py ...; node 11_ortweb_node.mjs ...
if [ "${COREML:-1}" = 1 ]; then
  [ -d "$YAZGI_WORK/venv27" ] || { python3 -m venv "$YAZGI_WORK/venv27"; "$YAZGI_WORK/venv27/bin/pip" -q install torch==2.7.0 --index-url https://download.pytorch.org/whl/cpu; "$YAZGI_WORK/venv27/bin/pip" -q install -r requirements-coreml.txt; }
  "$YAZGI_WORK/venv27/bin/python" 09_coreml.py; "$YAZGI_WORK/venv27/bin/python" 10_coreml_pack.py
fi
