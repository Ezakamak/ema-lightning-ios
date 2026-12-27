#!/usr/bin/env python3
"""Replaces the Turkish App Store pictures of one version that is being prepared. Nothing else is writable: no live version, no other
language, no text, no build, no submission.

    upload.py backup <pictures> <folder>   saves the pictures that would be replaced
    upload.py upload <pictures>            uploads, and removes the old ones after Apple has accepted all new ones

<pictures> holds one folder per display type with 01.png, 02.png … (see compose.py)."""
import hashlib
import json
import os
import struct
import sys
import time
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

API = "https://api.appstoreconnect.apple.com/v1"
BUNDLE_ID = "net.ekatech.ema-lightning-ios.627Y9N4Q6P"
EDITABLE = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED"}
SIZES = {"APP_IPHONE_67": (1290, 2796), "APP_IPHONE_61": (1206, 2622), "APP_IPAD_PRO_3GEN_129": (2064, 2752)}


def required(name):
    value = os.environ.get(name, "").strip()
    if not value:
        raise ValueError(f"Missing {name}")
    return value


class Client:
    def __init__(self):
        import jwt
        now = int(time.time())
        self.token = jwt.encode(
            {"iss": required("ASC_ISSUER_ID"), "iat": now, "exp": now + 1200, "aud": "appstoreconnect-v1"},
            required("ASC_PRIVATE_KEY"), algorithm="ES256", headers={"kid": required("ASC_KEY_ID"), "typ": "JWT"})

    def call(self, method, path, body=None):
        url = path if path.startswith(API + "/") else API + path
        if not url.startswith(API + "/"):
            raise ValueError("Unexpected API URL")
        data = json.dumps(body).encode() if body is not None else None
        request = Request(url, data=data, method=method, headers={
            "Authorization": "Bearer " + self.token, "Content-Type": "application/json"})
        try:
            with urlopen(request, timeout=60) as response:
                content = response.read()
                return json.loads(content) if content else {}
        except HTTPError as error:
            # Do not log auth headers, signed asset URLs or private key material.
            raise RuntimeError(f"ASC {method} failed with HTTP {error.code}") from None

    def list(self, path, **filters):
        url = path + "?" + urlencode({"limit": 200, **filters})
        result = []
        while url:
            page = self.call("GET", url)
            result.extend(page["data"])
            url = page.get("links", {}).get("next")
        return result

    def transfer(self, request):
        # A signed asset URL: never send the ASC bearer token to the upload host.
        with urlopen(request, timeout=120) as response:
            return response.read()


def resource(kind, attributes, **relationships):
    return {"data": {"type": kind, "attributes": attributes, "relationships": {
        key: {"data": {"type": value[0], "id": value[1]}} for key, value in relationships.items()}}}


def validate_png(path, size):
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n" or len(data) < 26:
        raise ValueError(f"Not a PNG: {path}")
    width, height, depth, color = struct.unpack(">IIBB", data[16:26])
    if (width, height, depth, color) != (*size, 8, 2):
        raise ValueError(f"Expected an opaque RGB PNG of {size[0]}×{size[1]}: {path} is {width}×{height}, depth {depth}, colour type {color}")


def pictures(root):
    """Display type -> files in order. Refuses anything unexpected before the first request."""
    found = {}
    for folder in sorted(p for p in Path(root).iterdir() if p.is_dir()):
        if folder.name not in SIZES:
            raise ValueError(f"Unknown display type {folder.name}")
        files = sorted(folder.glob("*.png"))
        if not 1 <= len(files) <= 5:
            raise ValueError(f"{folder.name}: {len(files)} pictures; one to five leave room to keep the old ones until the new ones are accepted")
        for path in files:
            validate_png(path, SIZES[folder.name])
        found[folder.name] = files
    if not found:
        raise ValueError("No pictures")
    return found


def turkish_page(client, version_string):
    apps = [a for a in client.list("/apps", **{"filter[bundleId]": BUNDLE_ID}) if a["attributes"]["bundleId"] == BUNDLE_ID]
    if len(apps) != 1:
        raise ValueError("EMA Lightning was not found in this account; nothing changed")
    versions = client.list(f'/apps/{apps[0]["id"]}/appStoreVersions', **{
        "filter[platform]": "IOS", "filter[versionString]": version_string})
    if len(versions) != 1 or versions[0]["attributes"]["appStoreState"] not in EDITABLE:
        raise ValueError("Choose an existing iOS version that is being prepared; no version will be created")
    locales = [loc for loc in client.list(f'/appStoreVersions/{versions[0]["id"]}/appStoreVersionLocalizations') if loc["attributes"]["locale"] == "tr"]
    if len(locales) != 1:
        raise ValueError("The selected version must already have a Turkish (tr) localization")
    return locales[0]["id"]


def existing_sets(client, locale, wanted):
    sets = {}
    for item in client.list(f"/appStoreVersionLocalizations/{locale}/appScreenshotSets"):
        display = item["attributes"]["screenshotDisplayType"]
        if display in wanted:
            if display in sets:
                raise ValueError(f"Ambiguous screenshot set {display}")
            sets[display] = item["id"]
    return sets


def backup(client, version_string, found, target):
    locale = turkish_page(client, version_string)
    saved = 0
    for display, set_id in existing_sets(client, locale, found).items():
        for number, item in enumerate(client.list(f"/appScreenshotSets/{set_id}/appScreenshots"), start=1):
            image = item["attributes"].get("imageAsset") or {}
            url = image.get("templateUrl", "").replace("{w}", str(image.get("width"))).replace("{h}", str(image.get("height"))).replace("{f}", "png")
            if not url.startswith("https://"):
                raise ValueError(f"{display}: picture {number} cannot be saved; nothing changed")
            data = client.transfer(Request(url))
            if len(data) < 1000:
                raise ValueError(f"{display}: picture {number} came back empty; nothing changed")
            path = Path(target) / display / f'{number:02d}-{Path(item["attributes"]["fileName"]).name}'
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
            saved += 1
    print(f"Saved {saved} pictures of iOS {version_string}")
    return saved


def replace(client, set_id, paths):
    original = client.list(f"/appScreenshotSets/{set_id}/appScreenshots")
    # Keep old images until ALL replacements are processed. Apple allows 10 per set.
    if len(original) + len(paths) > 10:
        raise ValueError("Not enough room to keep the old pictures until the new ones are accepted; nothing deleted")
    staged, committed = [], False
    try:
        for path in paths:
            data = path.read_bytes()
            item = client.call("POST", "/appScreenshots", resource(
                "appScreenshots", {"fileName": path.name, "fileSize": len(data)},
                appScreenshotSet=("appScreenshotSets", set_id)))["data"]
            screenshot_id = item["id"]
            staged.append(screenshot_id)
            for operation in item["attributes"]["uploadOperations"]:
                if not operation["url"].startswith("https://"):
                    raise ValueError("Upload operation must use HTTPS")
                offset, length = operation["offset"], operation["length"]
                client.transfer(Request(operation["url"], data=data[offset:offset + length], method=operation["method"],
                                        headers={h["name"]: h["value"] for h in operation["requestHeaders"]}))
            client.call("PATCH", f"/appScreenshots/{screenshot_id}", {"data": {
                "type": "appScreenshots", "id": screenshot_id, "attributes": {
                    "uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
        for screenshot_id, path in zip(staged, paths):
            for _ in range(60):
                state = client.call("GET", f"/appScreenshots/{screenshot_id}")["data"]["attributes"]["assetDeliveryState"]["state"]
                if state == "COMPLETE":
                    break
                if state == "FAILED":
                    raise RuntimeError(f"Apple rejected {path.name}")
                time.sleep(3)
            else:
                raise TimeoutError(f"Apple processing timed out for {path.name}")
        # All IDs below came from the exact Turkish set, never another language or display type.
        committed = True
        for old in original:
            client.call("DELETE", f'/appScreenshots/{old["id"]}')
        client.call("PATCH", f"/appScreenshotSets/{set_id}/relationships/appScreenshots", {
            "data": [{"type": "appScreenshots", "id": sid} for sid in staged]})
    finally:
        if not committed:
            for sid in staged:
                try:
                    client.call("DELETE", f"/appScreenshots/{sid}")
                except Exception:
                    print("Could not remove a picture that was being uploaded; look at the set in App Store Connect before trying again")


def upload(client, version_string, found):
    locale = turkish_page(client, version_string)
    sets = existing_sets(client, locale, found)
    for display, paths in found.items():
        if display not in sets:
            created = client.call("POST", "/appScreenshotSets", resource(
                "appScreenshotSets", {"screenshotDisplayType": display},
                appStoreVersionLocalization=("appStoreVersionLocalizations", locale)))
            sets[display] = created["data"]["id"]
        replace(client, sets[display], paths)
        print(f"{display}: {len(paths)} pictures in iOS {version_string}")
    print("No build, text or submission was touched")


def main(arguments):
    if len(arguments) not in (2, 3) or arguments[0] not in ("backup", "upload") or (arguments[0] == "backup") != (len(arguments) == 3):
        raise SystemExit(__doc__)
    found, version_string = pictures(arguments[1]), required("ASC_APP_VERSION")
    if arguments[0] == "backup":
        backup(Client(), version_string, found, arguments[2])
    else:
        upload(Client(), version_string, found)


if __name__ == "__main__":
    main(sys.argv[1:])
