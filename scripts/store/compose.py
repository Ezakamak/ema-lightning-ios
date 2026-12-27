#!/usr/bin/env python3
"""Sets the App Store pictures: a caption and a real screenshot of the app, nothing else.

    compose.py <folder with raw screenshots> <output folder> [--only iphone]

The screenshots are not retouched. Chrome renders the page, Pillow removes the alpha channel (App Store Connect refuses it)."""
import argparse
import base64
import html
import json
import shutil
import subprocess
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
# App Store Connect display type -> pixels of the finished picture. Portrait only.
SIZES = {
    "iphone": {"APP_IPHONE_67": (1290, 2796), "APP_IPHONE_61": (1206, 2622)},
    "ipad": {"APP_IPAD_PRO_3GEN_129": (2064, 2752)},
}
GROUNDS = {
    "crimson": {"back": "#B3122A", "text": "#FFFFFF", "line": "#FFE1E4"},
    "paper": {"back": "#F4F1EC", "text": "#111113", "line": "#5B5A60"},
    "ink": {"back": "#111113", "text": "#FFFFFF", "line": "#B4B3BA"},
}


def data_url(path, kind):
    return f"data:{kind};base64," + base64.b64encode(path.read_bytes()).decode()


def page(item, shot, size, family):
    ground, (width, height) = GROUNDS[item["ground"]], size
    unit = width / 1000 if family == "iphone" else width / 1300
    fonts = "".join(
        f"@font-face{{font-family:Caption;font-weight:600;src:url({data_url(HERE / 'fonts' / name, 'font/woff2')});unicode-range:{ranges}}}"
        for name, ranges in (("source-serif-4-latin-600-normal.woff2", "U+0000-00FF,U+2000-206F"), ("source-serif-4-latin-ext-600-normal.woff2", "U+0100-02BA")))
    title = "<br>".join(html.escape(part) for part in item["title"].split("\n"))
    device = 770 if family == "iphone" else 900
    return f"""<!doctype html><html lang="tr"><meta charset="utf-8"><style>{fonts}
*{{margin:0;box-sizing:border-box}}
body{{width:{width}px;height:{height}px;overflow:hidden;background:{ground['back']};color:{ground['text']};font-family:Caption;font-weight:600;font-synthesis:none;
 display:flex;flex-direction:column;align-items:center}}
header{{width:{device * unit}px;padding-top:{118 * unit}px}}
h1{{font-weight:600;font-size:{112 * unit}px;line-height:1.02;letter-spacing:-.022em}}
p{{margin-top:{34 * unit}px;font-size:{37 * unit}px;line-height:1.3;color:{ground['line']}}}
.phone{{margin-top:{74 * unit}px;width:{device * unit}px;padding:{13 * unit}px;background:#0A0A0B;border-radius:{(118 if family == 'iphone' else 46) * unit}px;
 box-shadow:0 0 0 {2 * unit}px {'#3A3A40' if item['ground'] == 'ink' else '#0A0A0B'}}}
.phone img{{display:block;width:100%;border-radius:{(105 if family == 'iphone' else 33) * unit}px}}
</style><header><h1>{title}</h1><p>{html.escape(item['line'])}</p></header><div class="phone"><img src="{data_url(shot, 'image/png')}"></div></html>"""


def chrome():
    for name in ("google-chrome", "chromium", "chromium-browser", "/opt/pw-browsers/chromium"):
        found = shutil.which(name)
        if found:
            return found
    raise SystemExit("Chrome is needed to set the pictures")


def main():
    from PIL import Image
    parser = argparse.ArgumentParser()
    parser.add_argument("shots", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--only", choices=SIZES)
    options = parser.parse_args()
    plan, browser = json.loads((HERE / "pictures.json").read_text()), chrome()
    for family, items in plan.items():
        if options.only and family != options.only:
            continue
        for item in items:
            shot = options.shots / family / f"{item['shot']}.png"
            for display, size in SIZES[family].items():
                target = options.output / display / f"{item['file']}.png"
                target.parent.mkdir(parents=True, exist_ok=True)
                with tempfile.TemporaryDirectory() as folder:
                    source, raw = Path(folder) / "page.html", Path(folder) / "raw.png"
                    source.write_text(page(item, shot, size, family), encoding="utf-8")
                    subprocess.run([browser, "--headless", "--no-sandbox", "--disable-gpu", "--hide-scrollbars", "--force-device-scale-factor=1",
                                    f"--window-size={size[0]},{size[1]}", f"--screenshot={raw}", source.as_uri()], check=True, capture_output=True)
                    with Image.open(raw) as image:
                        if image.size != size:
                            raise SystemExit(f"{target}: {image.size} instead of {size}")
                        image.convert("RGB").save(target, optimize=True)
                print(target)


if __name__ == "__main__":
    main()
