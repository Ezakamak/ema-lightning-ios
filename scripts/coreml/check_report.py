#!/usr/bin/env python3
"""Reads coreml-report.json written by enpe_coreml.py and exits non-zero when Core ML could not be measured on this machine.

Without this check a crash inside Core ML (the macOS runner VM segfaults when it loads the models) is only recorded in the report and the job
would still look green. Exit codes: 0 = every compute choice ran and the compute plan was read, 1 = anything else (printed), 2 = no report.
"""
import json, sys


def problems(report):
    found = []
    for key, result in (report.get("probes") or {}).items():
        if result != "ok": found.append(f"probe {key}: {result}")
    for unit, entry in (report.get("units") or {}).items():
        if not isinstance(entry, dict) or "error" in entry or entry.get("total_seconds_second_pass") is None and "per_sentence" not in entry:
            found.append(f"compute unit {unit}: {entry.get('error', 'no result') if isinstance(entry, dict) else entry}")
    plan = report.get("plan") or {}
    if "error" in plan: found.append(f"compute plan: {plan['error']}")
    if not report.get("units"): found.append("no compute-unit results at all")
    return found


def main():
    if len(sys.argv) != 2: raise SystemExit(__doc__)
    try: report = json.load(open(sys.argv[1]))
    except (OSError, ValueError) as e:
        print(f"::error::no readable Core ML report ({e}); the measurement did not run to the end"); return 2
    found = problems(report)
    for line in found: print(f"::error::Core ML ölçülemedi: {line}")
    if not found: print("Core ML measurement complete: every probe, compute unit and the compute plan reported a result.")
    return 1 if found else 0


if __name__ == "__main__": sys.exit(main())
