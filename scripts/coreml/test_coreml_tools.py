#!/usr/bin/env python3
"""Tests for make_manifest.py and check_report.py (no Core ML needed): python3 -m unittest scripts/coreml/test_coreml_tools.py"""
import hashlib, json, os, subprocess, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import make_manifest, check_report


class ManifestTests(unittest.TestCase):
    def pack(self, root):
        for name in make_manifest.PACKAGES:
            os.makedirs(os.path.join(root, f"{name}.mlpackage", "Data"))
            open(os.path.join(root, f"{name}.mlpackage", "Manifest.json"), "w").write(name)
            open(os.path.join(root, f"{name}.mlpackage", "Data", "weight.bin"), "wb").write(name.encode() * 100)
        open(os.path.join(root, "unrelated.txt"), "w").write("not listed")

    def test_manifest_lists_every_package_file_with_size_and_hash(self):
        with tempfile.TemporaryDirectory() as root:
            self.pack(root)
            manifest = make_manifest.build(root)
            paths = [e["path"] for e in manifest["files"]]
            self.assertEqual(len(paths), 6)
            self.assertNotIn("unrelated.txt", paths)
            entry = next(e for e in manifest["files"] if e["path"] == "encoder.mlpackage/Data/weight.bin")
            self.assertEqual(entry["size"], 700)
            self.assertEqual(entry["sha256"], hashlib.sha256(b"encoder" * 100).hexdigest())

    def test_fingerprint_ignores_order_and_follows_content(self):
        with tempfile.TemporaryDirectory() as root:
            self.pack(root)
            manifest = make_manifest.build(root)
            shuffled = json.loads(json.dumps({"schema": 1, "files": list(reversed(manifest["files"]))}))
            self.assertEqual(make_manifest.fingerprint(manifest), make_manifest.fingerprint(shuffled))
            manifest["files"][0]["sha256"] = "0" * 64
            self.assertNotEqual(make_manifest.fingerprint(manifest), make_manifest.fingerprint(shuffled))

    def test_missing_package_is_an_error(self):
        with tempfile.TemporaryDirectory() as root:
            self.pack(root)
            os.rename(os.path.join(root, "vocos.mlpackage"), os.path.join(root, "gone"))
            with self.assertRaises(SystemExit): make_manifest.build(root)

    def test_command_line_writes_the_file(self):
        with tempfile.TemporaryDirectory() as root:
            self.pack(root)
            subprocess.run([sys.executable, os.path.join(HERE, "make_manifest.py"), root], check=True, capture_output=True)
            data = json.load(open(os.path.join(root, make_manifest.NAME)))
            self.assertEqual(data["schema"], 1)


class ReportTests(unittest.TestCase):
    good = {"probes": {"encoder.b64.CPU_ONLY.merged": "ok"}, "units": {"CPU_ONLY": {"total_seconds_second_pass": 1.5, "per_sentence": []}}, "plan": {"encoder": {"CPU": 3}}}

    def test_complete_report_passes(self):
        self.assertEqual(check_report.problems(self.good), [])

    def test_a_crash_signal_is_a_problem(self):
        bad = json.loads(json.dumps(self.good)); bad["probes"]["decoder.b256.ALL.merged"] = "crash signal 11"
        self.assertTrue(any("crash signal 11" in p for p in check_report.problems(bad)))

    def test_a_unit_without_result_is_a_problem(self):
        bad = json.loads(json.dumps(self.good)); bad["units"]["ALL"] = {"error": "merged: exit code -11"}
        self.assertTrue(any("ALL" in p and "-11" in p for p in check_report.problems(bad)))

    def test_plan_error_and_empty_report_are_problems(self):
        bad = json.loads(json.dumps(self.good)); bad["plan"] = {"error": "exit code -11"}
        self.assertTrue(any("compute plan" in p for p in check_report.problems(bad)))
        self.assertTrue(check_report.problems({}))

    def test_missing_report_file_exits_2(self):
        r = subprocess.run([sys.executable, os.path.join(HERE, "check_report.py"), "/nonexistent/report.json"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 2)


if __name__ == "__main__": unittest.main()
