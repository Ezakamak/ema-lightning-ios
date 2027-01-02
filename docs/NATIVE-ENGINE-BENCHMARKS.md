# Native engine benchmarks

The downloaded voices (memory, first audio, real-time factor, variants): `NEW-VOICES-2027-01.tr.md`, also Linux, not an iPhone.

**These are Linux x64 GitHub-runner CPU numbers. They are NOT iPhone/iPad measurements.** Physical device: BLOCKED (no device). The simulator is not a substitute either.

Source: `BenchmarkTests` (`Packages/EMANativeCore`), run by `native-speech-provider.yml`; raw JSON is the `native-linux-logs` artifact (`benchmark-linux.json`). Run 47541612456, ORT 1.30.0, CPU EP, FP32 models.

| Metric | Result |
|---|---|
| Model init (cold) | 637 ms |
| Cold start to first audio ("Merhaba") | 690 ms |
| First audio, short word ("Tamam"), p50 / p95 / p99 | 32 / 48 / 50 ms (15 runs) |
| First audio, sentence, p50 / p95 / p99 | 94 / 112 / 124 ms (15 runs) |
| First audio, paragraph, p50 / p95 / p99 | 141 / 152 / 152 ms (5 runs) |
| Synthesis real-time factor (wall / audio), p50 | 0.066 short, 0.071 sentence, 0.066 paragraph (about 15x faster than real time) |
| Resident memory | 31 MB before, 120 MB after cold load, 182 MB after the benchmark |
| Cancel call to silent render, p50 / max | 0.004 / 0.004 ms (10 runs) |

Caveats:
* p95/p99 with 5 to 15 runs are indicative only.
* RSS here includes the whole test process and the ONNX Runtime Linux build; the iOS extension memory limit is not publicly documented and has **not** been measured. 182 MB would be too large if the extension were limited to the 60 to 80 MB sometimes quoted; this is an open risk and must be measured on a device.
* The `underrun_frames` counter in the JSON is meaningless in this test because it drains the ring buffer faster than real time. The real-time-paced test (`ServiceTests`) records 0 underruns.
* A device with a much slower CPU can still be real-time capable (RTF 0.07 leaves a large margin), but that is an inference, not a measurement.

| Environment | Status |
|---|---|
| Linux x64 CI (CPU) | measured, above |
| iOS Simulator | NOT RUN |
| iPhone / iPad | BLOCKED |
