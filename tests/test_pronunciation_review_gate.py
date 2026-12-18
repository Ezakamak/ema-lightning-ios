import importlib.util, pathlib, unittest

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

if __name__ == "__main__":
    unittest.main()
