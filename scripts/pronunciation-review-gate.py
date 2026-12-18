#!/usr/bin/env python3
"""Gate for staged pronunciation releases.

Candidates in data/pronunciation/candidates.jsonl.gz are machine-generated review hints (CMUdict, English).
Nothing is promoted from them automatically. A candidate may enter a release batch only when a *human listening*
record exists in data/pronunciation/reviews.jsonl:

  {"word": "...", "pronunciation": "...", "reviewer": "<person>", "method": "listening",
   "verdict": "approve" | "reject", "date": "YYYY-MM-DD", "note": "..."}

Records written by automation, without a reviewer name, or whose pronunciation differs from the candidate are ignored
and reported. Usage:
  pronunciation-review-gate.py --report                 # counts + problems, exit 1 on invariant violations
  pronunciation-review-gate.py --emit-batch out.json 500  # approved, still-valid entries (at most N) for release-v2
  pronunciation-review-gate.py --worklist out.csv 300     # next N candidates to LISTEN to (a queue, not an approval)
  pronunciation-review-gate.py --import-csv filled.csv    # turn rows a PERSON filled in (verdict, reviewer, date, listened=yes)
                                                          # into reviews.jsonl records; refuses anything unattested

The worklist order is a heuristic for reviewer effort only (technical terms first, single-variant readings before
multi-variant ones, shorter words first, no Turkish collisions, nothing already reviewed). It says nothing about
correctness; every row needs a human listening verdict written to reviews.jsonl.
"""
import argparse, collections, gzip, json, pathlib, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CANDIDATES = ROOT / "data/pronunciation/candidates.jsonl.gz"
REVIEWS = ROOT / "data/pronunciation/reviews.jsonl"
ACTIVE = ROOT / "App/Resources/EMA/pronunciations.json"
ALLOWED_VERDICTS = {"approve", "reject"}


def key(word):  # NFC + Turkish-aware lowercase is handled by the service; here an ASCII-stable comparison key
    import unicodedata
    return unicodedata.normalize("NFC", word).casefold()


def load_candidates(path=CANDIDATES):
    with gzip.open(path, "rt", encoding="utf-8") as handle:
        return [json.loads(line) for line in handle if line.strip()]


def load_reviews(path=REVIEWS):
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def evaluate(candidates, reviews, active_words):
    problems, approved, rejected = [], [], []
    by_word = {}
    for c in candidates:
        if c.get("status") not in {"needs_review", "rejected"}:
            problems.append(f"candidate {c.get('word')!r} has unexpected status {c.get('status')!r}")
        if c.get("quality_class") == "automatic" and c.get("confidence", 0) >= 1:
            problems.append(f"candidate {c['word']!r} claims perfect automatic confidence")
        by_word[key(c["word"])] = c
    seen = set()
    for r in reviews:
        w = key(r.get("word", ""))
        cand = by_word.get(w)
        if cand is None:
            problems.append(f"review for unknown candidate {r.get('word')!r}")
        elif r.get("method") != "listening" or not str(r.get("reviewer", "")).strip():
            problems.append(f"review for {r['word']!r} ignored: needs method=listening and a named reviewer")
        elif r.get("verdict") not in ALLOWED_VERDICTS:
            problems.append(f"review for {r['word']!r} ignored: bad verdict")
        elif r.get("pronunciation") != cand["candidate_pronunciation"] and r.get("verdict") == "approve":
            problems.append(f"review for {r['word']!r} ignored: pronunciation differs from the candidate (re-review the new text)")
        elif cand.get("quality_class") == "turkish_collision" and r.get("verdict") == "approve":
            problems.append(f"review for {r['word']!r} ignored: Turkish collision candidates cannot be approved here")
        elif w in active_words:
            problems.append(f"review for {r['word']!r} ignored: already an active rule (edit the reviewed seed instead)")
        elif w in seen:
            problems.append(f"duplicate review for {r['word']!r}")
        else:
            seen.add(w)
            (approved if r["verdict"] == "approve" else rejected).append(r)
    return approved, rejected, problems


def worklist(candidates, reviewed, active_words):
    """Listening-queue order: technical terms, then single-variant, then shorter words. Reviewer effort only."""
    pool = [c for c in candidates
            if c.get("status") == "needs_review" and c.get("quality_class") != "turkish_collision"
            and key(c["word"]) not in reviewed and key(c["word"]) not in active_words]
    return sorted(pool, key=lambda c: (c.get("category_candidate") != "Teknik terim", c.get("quality_class") == "multiple_variants", len(c["word"]), key(c["word"])))


def csv_to_records(csv_path):
    """Rows a person filled in -> (records, skipped). Nothing is invented: a row needs a verdict, a named reviewer,
    an ISO date and an explicit listened=yes. Rows with no verdict are simply not reviewed yet."""
    import csv, datetime
    records, skipped = [], []
    with open(csv_path, encoding="utf-8", newline="") as handle:
        for number, row in enumerate(csv.DictReader(handle), start=2):
            verdict = (row.get("verdict(approve/reject)") or "").strip().lower()
            if not verdict:
                continue
            word = row.get("word", "")
            reviewer = (row.get("reviewer") or "").strip()
            date = (row.get("date") or "").strip()
            try:
                datetime.date.fromisoformat(date)
            except ValueError:
                skipped.append(f"line {number} {word!r}: date must be YYYY-MM-DD"); continue
            if verdict not in ALLOWED_VERDICTS:
                skipped.append(f"line {number} {word!r}: verdict must be approve or reject"); continue
            if not reviewer:
                skipped.append(f"line {number} {word!r}: reviewer name missing"); continue
            if (row.get("listened(yes)") or "").strip().lower() != "yes":
                skipped.append(f"line {number} {word!r}: listened(yes) must be 'yes' (a person listened to this)"); continue
            records.append({"word": word, "pronunciation": row.get("candidate_pronunciation", ""), "reviewer": reviewer, "method": "listening",
                            "verdict": verdict, "date": date, "note": (row.get("note") or "").strip()})
    return records, skipped


def import_csv(csv_path, reviews_path, candidates, active):
    records, skipped = csv_to_records(csv_path)
    for line in skipped:
        print("skipped:", line, file=sys.stderr)
    existing = load_reviews(reviews_path)
    _, _, before = evaluate(candidates, existing, active)
    _, _, after = evaluate(candidates, existing + records, active)
    new_problems = [p for p in after if p not in before]
    if new_problems or skipped:
        for p in new_problems:
            print("problem:", p, file=sys.stderr)
        print("nothing written: fix the rows above and import again", file=sys.stderr)
        return 1
    if records:
        with open(reviews_path, "a", encoding="utf-8") as handle:
            for record in records:
                handle.write(json.dumps(record, ensure_ascii=False) + "\n")
    print(f"imported {len(records)} human listening records into {reviews_path}")
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--report", action="store_true")
    ap.add_argument("--emit-batch", nargs=2, metavar=("OUT", "N"))
    ap.add_argument("--worklist", nargs=2, metavar=("OUT", "N"))
    ap.add_argument("--import-csv", metavar="CSV")
    ap.add_argument("--reviews", metavar="JSONL", default=str(REVIEWS), help="reviews file (tests use a temporary one)")
    args = ap.parse_args(argv)
    reviews_path = pathlib.Path(args.reviews)
    candidates = load_candidates()
    active = {key(r["word"]) for r in json.loads(ACTIVE.read_text(encoding="utf-8"))}
    if args.import_csv:
        return import_csv(args.import_csv, reviews_path, candidates, active)
    approved, rejected, problems = evaluate(candidates, load_reviews(reviews_path), active)
    stats = collections.Counter(c.get("status") for c in candidates)
    print(json.dumps({"candidates": len(candidates), "active_rules": len(active), "statuses": dict(stats),
                      "human_approved": len(approved), "human_rejected": len(rejected), "problems": len(problems)}, indent=2))
    for p in problems[:50]:
        print("problem:", p, file=sys.stderr)
    if args.emit_batch:
        out, n = args.emit_batch[0], int(args.emit_batch[1])
        batch = [{"word": r["word"], "pronunciation": r["pronunciation"], "reviewer": r["reviewer"], "date": r["date"]} for r in approved[:n]]
        pathlib.Path(out).write_text(json.dumps(batch, ensure_ascii=False, indent=1), encoding="utf-8")
        print(f"wrote {len(batch)} approved entries to {out}")
    if args.worklist:
        import csv
        out, n = args.worklist[0], int(args.worklist[1])
        done = {key(r["word"]) for r in approved + rejected}
        queue = worklist(candidates, done, active)[:n]
        with open(out, "w", encoding="utf-8", newline="") as handle:
            writer = csv.writer(handle)
            writer.writerow(["word", "candidate_pronunciation", "alternatives", "category", "source_language", "warnings", "verdict(approve/reject)", "reviewer", "date", "listened(yes)", "note"])
            for c in queue:
                writer.writerow([c["word"], c["candidate_pronunciation"], " | ".join(a["suggestion"] for a in c.get("alternatives", [])),
                                 c.get("category_candidate", ""), c.get("source_language", ""), "; ".join(c.get("warnings", [])), "", "", "", "", ""])
        print(f"wrote {len(queue)} review rows to {out}")
    return 1 if problems and args.report else 0


if __name__ == "__main__":
    sys.exit(main())
