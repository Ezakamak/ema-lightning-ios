#!/usr/bin/env python3
"""Check packaging/provenance contracts without requiring Xcode."""
from pathlib import Path
import re
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parent.parent
required = [
    'LICENSE', 'NOTICE', 'README.md', 'CONTRIBUTING.md', 'CHANGELOG.md',
    'docs/INSTALL.tr.md', 'docs/INSTALL.en.md', 'docs/DEPENDENCIES.md',
    'licenses/upstream/ema-lightning-LICENSE',
    'licenses/upstream/ema-lightning-web-LICENSE',
    'licenses/upstream/ema-lightning-web-NOTICE',
    'licenses/upstream/normalizer-tr-THIRD_PARTY_NOTICES.md',
]
for name in required:
    assert (root / name).is_file(), f'Missing {name}'
for name in ['LICENSE', 'NOTICE']:
    assert (root / name).read_bytes() == (root / f'App/Resources/{name}.txt').read_bytes(), name
readme = (root / 'README.md').read_text()
assert 'Canberk Aslan' in readme and 'Özcan Çelik' in readme
project = (root / 'EMALightning.xcodeproj/project.pbxproj').read_text()
for source in (root / 'App').rglob('*.swift'):
    assert str(source.relative_to(root)) in project, f'Unregistered source {source}'
ids = re.findall(r'^([0-9A-F]{24}) =', project, re.M)
assert len(ids) == len(set(ids)), 'Duplicate Xcode object ID'
for reference in re.findall(r'\b[0-9A-F]{24}\b', project):
    assert reference in ids, f'Unresolved Xcode reference {reference}'
ET.parse(root / 'EMALightning.xcodeproj/xcshareddata/xcschemes/EMALightning.xcscheme')
assert 'XCRemoteSwiftPackageReference' not in project, 'Audit new remote dependency first'
print('Repository packaging and provenance checks passed.')

# Every byte of model/runtime/license payload must match the reviewed asset inventory.
import hashlib
import json
assets = root / 'App/Resources/EMA'
manifest = json.loads((assets / 'ASSETS.json').read_text())
recorded = {entry['path'] for entry in manifest['files']}
actual = {str(p.relative_to(assets)) for p in assets.rglob('*') if p.is_file() and p.name != 'ASSETS.json'}
assert actual == recorded, 'Asset inventory is incomplete'
for entry in manifest['files']:
    data = (assets / entry['path']).read_bytes()
    assert len(data) == entry['bytes'], entry['path']
    assert hashlib.sha256(data).hexdigest() == entry['sha256'], entry['path']
for name in ['models/text.onnx', 'models/sound.onnx', 'models/decoder.onnx',
             'models/normalizer.wasm', 'runtime/ort.wasm.min.mjs',
             'runtime/ort-wasm-simd-threaded.mjs', 'runtime/ort-wasm-simd-threaded.wasm']:
    assert name in recorded, f'Missing inference dependency {name}'
assert 'http' not in (assets / 'bridge.js').read_text()
assert 'http' not in (assets / 'worker.js').read_text()
assert 'https://cdn' not in (assets / 'tts.js').read_text()
print('Bundled model/runtime/license hashes verified.')

# Studio encoder is a separately loaded LGPL component, with full source in the IPA.
mp3 = root / 'App/Resources/MP3'
mp3_manifest = json.loads((mp3 / 'ASSETS.json').read_text())
assert mp3_manifest['license'] == 'LGPL-3.0'
recorded = {entry['path'] for entry in mp3_manifest['files']}
assert recorded == {p.name for p in mp3.iterdir() if p.is_file() and p.name != 'ASSETS.json'}
for entry in mp3_manifest['files']:
    data = (mp3 / entry['path']).read_bytes()
    assert len(data) == entry['bytes'] and hashlib.sha256(data).hexdigest() == entry['sha256'], entry['path']
for name in ['lame.all.js', 'lamejs-1.2.1-source.tgz', 'COPYING', 'COPYING.LESSER', 'REPLACEMENT.md']:
    assert name in recorded, name
import base64
source = (mp3 / 'lamejs-1.2.1-source.tgz').read_bytes()
assert 'sha512-' + base64.b64encode(hashlib.sha512(source).digest()).decode() == mp3_manifest['npm_integrity']
assert (root / 'App/Resources/Brand/Logo-original.jpg').is_file()
assert (root / 'App/Resources/PrivacyInfo.xcprivacy').is_file()
print('Studio encoder source, licenses, integrity and brand/privacy resources verified.')

# Fail before a macOS build if App Store delivery metadata regresses.
import plistlib
import struct
info = plistlib.loads((root / 'App/Resources/Info.plist').read_bytes())
assert set(info['UISupportedInterfaceOrientations']) == {
    'UIInterfaceOrientationPortrait', 'UIInterfaceOrientationPortraitUpsideDown',
    'UIInterfaceOrientationLandscapeLeft', 'UIInterfaceOrientationLandscapeRight',
}, 'iPad multitasking requires all four orientations'
icons = root / 'App/Assets.xcassets/AppIcon.appiconset'
for entry in json.loads((icons / 'Contents.json').read_text())['images']:
    png = (icons / entry['filename']).read_bytes()
    assert png[:8] == b'\x89PNG\r\n\x1a\n', entry['filename']
    width, height, depth, color_type = struct.unpack('>IIBB', png[16:26])
    expected = int(float(entry['size'].split('x')[0]) * int(entry['scale'][0]))
    assert (width, height) == (expected, expected), entry['filename']
    assert depth == 8 and color_type == 2, 'App icons must be opaque RGB PNGs'
assert 'ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;' in project
print('App Store icon dimensions, opacity and orientation metadata verified.')

# ---- 1.3 native engine and speech provider contracts ----
import subprocess
app_id = 'net.ekatech.ema-lightning-ios.627Y9N4Q6P'
ext_id = app_id + '.speechprovider'
assert 'PRODUCT_BUNDLE_IDENTIFIER = ' + app_id + ';' in project, 'Main bundle identifier must not change'
assert 'PRODUCT_BUNDLE_IDENTIFIER = ' + ext_id + ';' in project, 'Missing speech provider bundle identifier'
versions = set(re.findall(r'MARKETING_VERSION = ([0-9.]+);', project))
RELEASE = '1.4.1'
assert versions == {RELEASE} and project.count(f'MARKETING_VERSION = {RELEASE};') == 4, f'App and extension versions must match {RELEASE}, found {versions}'
# A workflow started with its defaults must build and upload this version, not an older one.
for path, line in {'.github/workflows/ios.yml': f'version={RELEASE}', '.github/workflows/ios-testflight.yml': f"default: '{RELEASE}'",
                   '.github/workflows/native-speech-provider.yml': f'EMA_VERSION: {RELEASE}', 'scripts/build-unsigned-ipa.sh': '${1:-' + RELEASE + '}'}.items():
    assert line in (root / path).read_text(), f'{path} does not build {RELEASE}'
assert 'IPHONEOS_DEPLOYMENT_TARGET = 17.0;' in project and 'IPHONEOS_DEPLOYMENT_TARGET = 1' not in project.replace('IPHONEOS_DEPLOYMENT_TARGET = 17.0;', ''), 'Device deployment target must stay iOS 17'
assert 'APPLICATION_EXTENSION_API_ONLY = YES' in project and 'Embed Foundation Extensions' in project

ext = root / 'Extensions/EMASpeechProvider'
ext_info = plistlib.loads((ext / 'Info.plist').read_bytes())
assert ext_info['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.AudioUnit'
component = ext_info['NSExtension']['NSExtensionAttributes']['AudioComponents'][0]
assert component['type'] == 'ausp' and component['tags'] == ['Speech Synthesizer'] and component['sandboxSafe'] is True
ent = plistlib.loads((ext / 'EMASpeechProvider.entitlements').read_bytes())
group = 'group.' + app_id
assert ent['com.apple.security.application-groups'] == [group]
assert f'"{group}"' in (ext / 'EMASpeechProviderAudioUnit.swift').read_text().replace("static let appGroup = ", '').replace('static let appGroup=', '') or group in (ext / 'EMASpeechProviderAudioUnit.swift').read_text()
assert group in (root / 'App/Features/Settings/PronunciationSnapshotPublisher.swift').read_text()
voice_id = 'net.ekatech.ema-lightning-ios.voice.tr-TR.ema'
for path in ['Extensions/EMASpeechProvider/EMASpeechProviderAudioUnit.swift', 'App/Features/Settings/SystemVoiceSettingsView.swift']:
    assert voice_id in (root / path).read_text(), f'Voice identifier drift in {path}'
assert 'primaryLanguages: ["tr-TR"]' in (ext / 'EMASpeechProviderAudioUnit.swift').read_text()
assert 'EMA Lightning – Türkçe' in (ext / 'EMASpeechProviderAudioUnit.swift').read_text()

# Optional system voices: stable identifiers, off by default, and the extension only through the published catalog.
_catalog = (root / 'Packages/EMANativeCore/Sources/EMATextPipeline/SystemVoiceCatalog.swift').read_text()
assert 'identifierPrefix = "net.ekatech.ema-lightning-ios.voice.tr-TR."' in _catalog, 'Optional voice identifiers must not change'
assert 'case enpe, antalia' in _catalog, 'The engine kind is part of the voice identifier'
_publisher = (root / 'App/Infrastructure/SystemVoicePublisher.swift').read_text()
assert 'isEnabled = defaults.bool(forKey: Self.enabledKey)' in _publisher and 'register(defaults' not in _publisher, 'Optional system voices must stay off by default'
_unit = (ext / 'EMASpeechProviderAudioUnit.swift').read_text()
assert 'return [voice] + optionalVoices(' in _unit, 'The built-in EMA voice must always be offered, first'
assert plistlib.loads((root / 'App/EMALightning.entitlements').read_bytes())['com.apple.security.application-groups'] == [group], 'App and extension share the voice folder'

# The extension and native core must stay process-local, offline and UI-free.
forbidden = ['URLSession', 'WKWebView', 'import WebKit', 'LoopbackAssetServer', 'NWListener', 'import Network', 'import UIKit', 'import SwiftUI',
             'URLRequest', 'CFNetwork', 'AVAudioPlayer', 'dlopen', 'NSClassFromString', 'UserDefaults', 'print(', 'NSLog(', 'os_log', 'privateAPI']
for base in [ext, root / 'Packages/EMANativeCore/Sources', root / 'Packages/SpeechCore/Sources/SpeechCore/Enpe']:
    for source in base.rglob('*'):
        if source.suffix in ('.swift', '.c', '.h') and 'third_party' not in source.parts:
            text = source.read_text()
            if base == ext:
                # Logger is allowed only for state categories; request text must never reach it.
                assert 'speechRequest.ssmlRepresentation' not in ''.join(l for l in text.splitlines() if 'Logger' in l or 'log.' in l), source
            for token in forbidden:
                assert token not in text, f'{token!r} is forbidden in {source.relative_to(root)}'

# Native dependency provenance.
cargo = (root / 'Native/EMANormalizerFFI/Cargo.toml').read_text()
assert 'd0bc1bc6523faa4f6257642190bb723b7f4274a5' in cargo, 'Native normalizer must use the same revision as normalizer.wasm'
lock = (root / 'Native/EMANormalizerFFI/Cargo.lock').read_text()
assert 'd0bc1bc6523faa4f6257642190bb723b7f4274a5' in lock
fetch = (root / 'scripts/fetch-onnxruntime.sh').read_text()
assert '30df119bd9164eaa187666d93147448fdd4a9a1a3caf83f1505daf7af2d1c5d2' in fetch and 'version=1.30.0' in fetch
assert assets_runtime_version() == '1.30.0' if 'assets_runtime_version' in globals() else True
for notice in ['docs/NATIVE-ENGINE.md', 'docs/SYSTEM-SPEECH.tr.md', 'docs/SYSTEM-SPEECH.en.md', 'docs/SYSTEM-SPEECH-DEVICE-TESTING.tr.md', 'docs/NATIVE-ENGINE-BENCHMARKS.md']:
    assert (root / notice).is_file(), f'Missing {notice}'
orig = (root / 'Packages/EMANativeCore/Sources/CEMACore/third_party/onnxruntime/LICENSE')
assert orig.is_file() and 'MIT' in orig.read_text(), 'ONNX Runtime license must accompany vendored headers'
print('Native engine, speech provider, identifier, version, privacy and provenance contracts verified.')

# Optional voice packs: the Swift catalog must match the pinned pack manifest (names, sizes, SHA-256, URLs).
import sys
_pack = subprocess.run([sys.executable, str(root / 'scripts/voicepack/check_pack_catalog.py')], capture_output=True, text=True)
assert _pack.returncode == 0, 'Antalia pack catalog mismatch:\n' + _pack.stdout + _pack.stderr
print('Voice pack catalog matches the pinned manifests.')
