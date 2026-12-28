"""What the App Store picture upload may touch, and what is left when it fails. No Apple credentials, no network."""
import importlib.util
import struct
import tempfile
import unittest
import zlib
from pathlib import Path

spec = importlib.util.spec_from_file_location("upload", Path(__file__).resolve().parents[1] / "scripts/store/upload.py")
upload = importlib.util.module_from_spec(spec)
spec.loader.exec_module(upload)


def png(size, color=2):
    header = struct.pack(">IIBBBBB", *size, 8, color, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + struct.pack(">I", 13) + b"IHDR" + header + struct.pack(">I", zlib.crc32(b"IHDR" + header))


class FakeClient:
    state = "PREPARE_FOR_SUBMISSION"
    bundle = upload.BUNDLE_ID
    fail = False
    count = 1
    asset = b"x" * 2000

    def __init__(self):
        self.calls = []
        self.serial = 0

    def list(self, path, **filters):
        if path == "/apps":
            return [{"id": "app", "attributes": {"bundleId": self.bundle}}, {"id": "other", "attributes": {"bundleId": upload.BUNDLE_ID + ".test"}}]
        if path.endswith("/appStoreVersions"):
            assert path == "/apps/app/appStoreVersions" and filters["filter[versionString]"] == "1.4.1"
            return [{"id": "version", "attributes": {"appStoreState": self.state}}]
        if path.endswith("/appStoreVersionLocalizations"):
            return [{"id": "turkish", "attributes": {"locale": "tr"}},
                    {"id": "english", "attributes": {"locale": "en-US"}}]
        if path == "/appStoreVersionLocalizations/turkish/appScreenshotSets":
            return [{"id": "ipad", "attributes": {"screenshotDisplayType": "APP_IPAD_PRO_3GEN_129"}},
                    {"id": "small", "attributes": {"screenshotDisplayType": "APP_IPHONE_61"}},
                    {"id": "watch", "attributes": {"screenshotDisplayType": "APP_WATCH_ULTRA"}}]
        for name in ("ipad", "small", "large"):
            if path == f"/appScreenshotSets/{name}/appScreenshots":
                return [{"id": f"old-{name}-{n}", "attributes": {"fileName": f"{name}_{n}.png", "imageAsset": {
                    "templateUrl": "https://example.org/a/{w}x{h}bb.{f}", "width": 10, "height": 20}}} for n in range(self.count if name != "large" else 0)]
        raise AssertionError(path)

    def call(self, method, path, body=None):
        self.calls.append((method, path, body))
        if path == "/appScreenshotSets":
            return {"data": {"id": "large"}}
        if method == "POST":
            self.serial += 1
            return {"data": {"id": f"new-{self.serial}", "attributes": {"uploadOperations": [
                {"url": "https://example.org/put", "method": "PUT", "offset": 0, "length": 10, "requestHeaders": [{"name": "Content-Type", "value": "image/png"}]}]}}}
        if method == "GET":
            return {"data": {"attributes": {"assetDeliveryState": {"state": "FAILED" if self.fail else "COMPLETE"}}}}
        return {}

    def transfer(self, request):
        self.calls.append(("TRANSFER", request.full_url, dict(request.header_items())))
        return self.asset


class UploadScopeTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.root = Path(self.folder.name) / "pictures"
        for display, size in upload.SIZES.items():
            (self.root / display).mkdir(parents=True)
            for name in ("01.png", "02.png"):
                (self.root / display / name).write_bytes(png(size))

    def only(self, *displays):
        for folder in self.root.iterdir():
            if folder.name not in displays:
                for file in folder.iterdir():
                    file.unlink()
                folder.rmdir()

    def invoke(self, client):
        upload.upload(client, "1.4.1", upload.pictures(self.root))

    def changes(self, client):
        return [call for call in client.calls if call[0] in ("POST", "PATCH", "DELETE")]

    def test_only_exact_turkish_ipad_set_is_replaced(self):
        self.only("APP_IPAD_PRO_3GEN_129")
        client = FakeClient()
        self.invoke(client)
        deletes = [path for method, path, _ in client.calls if method == "DELETE"]
        self.assertEqual(deletes, ["/appScreenshots/old-ipad-0"])
        self.assertEqual(client.calls[-1][1], "/appScreenshotSets/ipad/relationships/appScreenshots")
        self.assertEqual([item["id"] for item in client.calls[-1][2]["data"]], ["new-1", "new-2"])
        for method, path, body in self.changes(client):
            self.assertTrue(path.startswith(("/appScreenshots", "/appScreenshotSets/ipad/")), path)
            self.assertNotIn("small", str(body))
            self.assertNotIn("english", str(body))
        complete = [i for i, (method, _, _) in enumerate(client.calls) if method == "GET"]
        delete = next(i for i, (method, _, _) in enumerate(client.calls) if method == "DELETE")
        self.assertGreater(delete, max(complete))

    def test_a_missing_set_is_created_for_the_turkish_page_and_others_stay(self):
        client = FakeClient()
        self.invoke(client)
        created = [body for method, path, body in client.calls if path == "/appScreenshotSets"]
        self.assertEqual(len(created), 1)
        self.assertEqual(created[0]["data"]["attributes"], {"screenshotDisplayType": "APP_IPHONE_67"})
        self.assertEqual(created[0]["data"]["relationships"]["appStoreVersionLocalization"]["data"]["id"], "turkish")
        self.assertEqual(sorted(path for method, path, _ in client.calls if method == "DELETE"), ["/appScreenshots/old-ipad-0", "/appScreenshots/old-small-0"])
        self.assertNotIn("watch", str(self.changes(client)))

    def test_processing_failure_preserves_originals(self):
        self.only("APP_IPAD_PRO_3GEN_129")
        client = FakeClient()
        client.fail = True
        with self.assertRaises(RuntimeError):
            self.invoke(client)
        self.assertEqual([p for m, p, _ in client.calls if m == "DELETE"], ["/appScreenshots/new-1", "/appScreenshots/new-2"])

    def test_live_version_has_no_mutations(self):
        client = FakeClient()
        client.state = "READY_FOR_SALE"
        with self.assertRaises(ValueError):
            self.invoke(client)
        self.assertEqual(self.changes(client), [])

    def test_another_app_has_no_mutations(self):
        client = FakeClient()
        client.bundle = "net.example.other"
        with self.assertRaises(ValueError):
            self.invoke(client)
        self.assertEqual(self.changes(client), [])

    def test_capacity_failure_has_no_mutations(self):
        self.only("APP_IPAD_PRO_3GEN_129")
        client = FakeClient()
        client.count = 9
        with self.assertRaises(ValueError):
            self.invoke(client)
        self.assertEqual(self.changes(client), [])

    def test_the_token_is_not_sent_to_the_upload_host(self):
        client = FakeClient()
        self.invoke(client)
        transfers = [headers for method, _, headers in client.calls if method == "TRANSFER"]
        self.assertEqual(len(transfers), 6)
        for headers in transfers:
            self.assertNotIn("authorization", {name.lower() for name in headers})

    def test_wrong_pictures_are_refused_before_the_first_request(self):
        (self.root / "APP_IPHONE_67/01.png").write_bytes(png((1284, 2778)))
        with self.assertRaises(ValueError):
            upload.pictures(self.root)
        (self.root / "APP_IPHONE_67/01.png").write_bytes(png(upload.SIZES["APP_IPHONE_67"], color=6))
        with self.assertRaises(ValueError):
            upload.pictures(self.root)
        (self.root / "APP_IPHONE_67/01.png").write_bytes(png(upload.SIZES["APP_IPHONE_67"]))
        (self.root / "APP_DESKTOP").mkdir()
        with self.assertRaises(ValueError):
            upload.pictures(self.root)

    def test_the_backup_saves_every_old_picture_and_changes_nothing(self):
        client = FakeClient()
        client.count = 4
        target = Path(self.folder.name) / "backup"
        self.assertEqual(upload.backup(client, "1.4.1", upload.pictures(self.root), target), 8)
        self.assertEqual(self.changes(client), [])
        self.assertEqual(sorted(p.name for p in (target / "APP_IPHONE_61").iterdir()), [f"{n + 1:02d}-small_{n}.png" for n in range(4)])
        self.assertIn(("TRANSFER", "https://example.org/a/10x20bb.png"), [call[:2] for call in client.calls])

    def test_a_backup_with_an_empty_picture_fails(self):
        client = FakeClient()
        client.asset = b""
        with self.assertRaises(ValueError):
            upload.backup(client, "1.4.1", upload.pictures(self.root), Path(self.folder.name) / "backup")


if __name__ == "__main__":
    unittest.main()
