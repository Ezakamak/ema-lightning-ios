# Native engine benchmarks

Status: **NOT RUN on physical devices.** Simulator and CI numbers are not representative of an iPhone/iPad.

Methodology (to be filled by CI artifacts and device runs): cold start (model load + first audio), warm first-audio latency, p50/p95/p99 over repeated runs, real-time factor (synthesis time / audio duration), resident memory, cancellation latency (cancel call until render returns silence).

| Environment | Cold first audio | Warm first audio | RTF p50 | RTF p95 | Peak RSS | Cancel latency | Status |
|---|---|---|---|---|---|---|---|
| Linux x64 CI (CPU) | pending | pending | pending | pending | pending | pending | NOT RUN |
| iOS Simulator (macOS runner) | pending | pending | pending | pending | pending | pending | NOT RUN |
| iPhone (physical) | - | - | - | - | - | - | BLOCKED (no device) |
