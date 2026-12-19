import csv, importlib.util, json, pathlib, tempfile, unittest

spec = importlib.util.spec_from_file_location("gate", pathlib.Path(__file__).resolve().parent.parent / "scripts/pronunciation-review-gate.py")
gate = importlib.util.module_from_spec(spec); spec.loader.exec_module(gate)

CAND = [{"word": "Designed", "candidate_pronunciation": "dizaynd", "status": "needs_review", "quality_class": "automatic", "confidence": 0.75},
        {"word": "Ada", "candidate_pronunciation": "eydı", "status": "rejected", "quality_class": "turkish_collision", "confidence": 0.5},
        {"word": "Active", "candidate_pronunciation": "ektiv", "status": "needs_review", "quality_class": "automatic", "confidence": 0.7}]
GOOD = {"word": "designed", "pronunciation": "dizaynd", "reviewer": "A. Person", "method": "listening", "verdict": "approve", "date": "2026-12-18"}

class Gate(unittest.TestCase):
    def run_gate(self, reviews, active=frozenset()):
        return gate.evaluate(CAND, reviews, set(active))

    def test_no_reviews_means_nothing_approved(self):
        approved, rejected, problems = self.run_gate([])
        self.assertEqual((approved, rejected, problems), ([], [], []))

    def test_human_listening_review_is_accepted(self):
        approved, _, problems = self.run_gate([GOOD])
        self.assertEqual(len(approved), 1); self.assertEqual(problems, [])

    def test_automation_and_anonymous_reviews_are_ignored(self):
        for bad in ({**GOOD, "method": "ai"}, {**GOOD, "reviewer": ""}, {**GOOD, "verdict": "maybe"}):
            approved, _, problems = self.run_gate([bad])
            self.assertEqual(approved, []); self.assertTrue(problems)

    def test_changed_pronunciation_and_collisions_and_active_rules_are_ignored(self):
        for bad in ({**GOOD, "pronunciation": "başka"}, {**GOOD, "word": "Ada", "pronunciation": "eydı"}):
            approved, _, problems = self.run_gate([bad])
            self.assertEqual(approved, []); self.assertTrue(problems)
        approved, _, problems = self.run_gate([{**GOOD, "word": "Active", "pronunciation": "ektiv"}], active={"active"})
        self.assertEqual(approved, []); self.assertTrue(problems)

    def test_worklist_excludes_collisions_reviewed_and_active_and_orders_technical_first(self):
        cands = [dict(c) for c in CAND] + [{"word": "Kernel", "candidate_pronunciation": "kırnıl", "status": "needs_review", "quality_class": "multiple_variants", "category_candidate": "Teknik terim", "confidence": 0.5}]
        queue = gate.worklist(cands, {"designed"}, {"active"})
        self.assertEqual([c["word"] for c in queue], ["Kernel"])
        queue = gate.worklist(cands, set(), {"active"})
        self.assertEqual([c["word"] for c in queue], ["Kernel", "Designed"])

    def test_real_data_has_no_human_approvals_and_valid_statuses(self):
        approved, rejected, problems = gate.evaluate(gate.load_candidates(), gate.load_reviews(), set())
        self.assertEqual(problems, [])
        self.assertEqual(len(approved), 0)  # update when real listening reviews are added

HEADER = ["word", "candidate_pronunciation", "alternatives", "category", "source_language", "warnings", "verdict(approve/reject)", "reviewer", "date", "listened(yes)", "note"]


class ImportCSV(unittest.TestCase):
    def write(self, rows):
        directory = tempfile.mkdtemp()
        path = pathlib.Path(directory) / "filled.csv"
        with open(path, "w", encoding="utf-8", newline="") as handle:
            writer = csv.writer(handle); writer.writerow(HEADER)
            for row in rows: writer.writerow(row)
        return path, pathlib.Path(directory) / "reviews.jsonl"

    def row(self, **kw):
        base = {"word": "Designed", "pron": "dizaynd", "verdict": "approve", "reviewer": "A. Person", "date": "2026-12-18", "listened": "yes", "note": ""}
        base.update(kw)
        return [base["word"], base["pron"], "", "", "en", "", base["verdict"], base["reviewer"], base["date"], base["listened"], base["note"]]

    def test_attested_row_becomes_a_listening_record(self):
        path, reviews = self.write([self.row(), ["Active", "ektiv", "", "", "en", "", "", "", "", "", ""]])
        self.assertEqual(gate.import_csv(path, reviews, CAND, set()), 0)
        records = [json.loads(l) for l in reviews.read_text(encoding="utf-8").splitlines()]
        self.assertEqual(len(records), 1)
        self.assertEqual((records[0]["method"], records[0]["reviewer"], records[0]["verdict"]), ("listening", "A. Person", "approve"))
        approved, _, problems = gate.evaluate(CAND, gate.load_reviews(reviews), set())
        self.assertEqual((len(approved), problems), (1, []))

    def test_unattested_rows_write_nothing(self):
        for bad in (self.row(listened=""), self.row(listened="no"), self.row(reviewer=""), self.row(date="18.12.2026"), self.row(verdict="belki")):
            path, reviews = self.write([bad])
            self.assertEqual(gate.import_csv(path, reviews, CAND, set()), 1)
            self.assertFalse(reviews.exists(), bad)

    def test_changed_pronunciation_is_not_imported(self):
        path, reviews = self.write([self.row(pron="başka")])
        self.assertEqual(gate.import_csv(path, reviews, CAND, set()), 1)
        self.assertFalse(reviews.exists())

    def test_worklist_csv_has_the_attestation_column_and_no_prefilled_verdicts(self):
        cands = [dict(c) for c in CAND]
        directory = tempfile.mkdtemp(); out = pathlib.Path(directory) / "queue.csv"
        # same writer as the CLI: header must match what import expects
        self.assertEqual(gate.main(["--worklist", str(out), "5", "--reviews", str(pathlib.Path(directory) / "none.jsonl")]), 0)
        rows = list(csv.DictReader(open(out, encoding="utf-8", newline="")))
        self.assertTrue(rows and "listened(yes)" in rows[0])
        self.assertTrue(all(not r["verdict(approve/reject)"] and not r["reviewer"] and not r["listened(yes)"] for r in rows))


if __name__ == "__main__":
    unittest.main()
