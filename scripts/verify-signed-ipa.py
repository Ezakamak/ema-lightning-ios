#!/usr/bin/env python3
"""Checks the signed IPA before it is uploaded: versions, identifiers, the shared App Group of app and extension, and the models.

Without the App Group the build uploads fine, but downloaded voices and the personal dictionary silently stop reaching VoiceOver.
Reads only; prints no signing material. usage: verify-signed-ipa.py <ipa> <version> <build>   (macOS: needs codesign)"""
import hashlib, json, plistlib, subprocess, sys, tempfile, zipfile
from pathlib import Path

ipa, version, build = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
APP = 'net.ekatech.ema-lightning-ios.627Y9N4Q6P'
GROUP = 'group.' + APP
root = Path(__file__).resolve().parent.parent
assets = {e['path']: e['sha256'] for e in json.loads((root / 'App/Resources/EMA/ASSETS.json').read_text())['files']}

with tempfile.TemporaryDirectory() as folder:
    # ditto keeps the symbolic links and permissions that codesign checks.
    subprocess.run(['ditto', '-x', '-k', str(ipa), folder], check=True)
    apps = list(Path(folder, 'Payload').glob('*.app'))
    assert len(apps) == 1, 'The IPA must hold exactly one app'
    app = apps[0]
    extension = app / 'PlugIns/EMASpeechProvider.appex'
    for bundle, identifier in [(app, APP), (extension, APP + '.speechprovider')]:
        info = plistlib.loads((bundle / 'Info.plist').read_bytes())
        assert info['CFBundleIdentifier'] == identifier, info['CFBundleIdentifier']
        assert info['CFBundleShortVersionString'] == version, (identifier, info['CFBundleShortVersionString'])
        assert info['CFBundleVersion'] == build, (identifier, info['CFBundleVersion'])
        subprocess.run(['codesign', '--verify', '--strict', str(bundle)], check=True)
        raw = subprocess.run(['codesign', '-d', '--entitlements', '-', '--xml', str(bundle)], check=True, capture_output=True).stdout
        entitlements = plistlib.loads(raw[raw.index(b'<?xml'):])
        assert GROUP in entitlements.get('com.apple.security.application-groups', []), f'{identifier} is signed without the App Group'
        print(f'{identifier}: {version} ({build}), signature valid, App Group present')
    for name in ['text.onnx', 'sound.onnx', 'decoder.onnx']:
        expected = assets['models/' + name]
        for copy in [app / 'EMA/models' / name, extension / name]:
            assert hashlib.sha256(copy.read_bytes()).hexdigest() == expected, f'{copy.name} differs in {copy.parent.name}'
    assert len(list((app / 'VoiceSamples').glob('*.m4a'))) == 19, 'Voice samples are missing'
    assert not list((app / 'EnpeCoreML').glob('*.mlpackage')) or '--allow-coreml' in sys.argv, 'Preview models are bundled'
print('Signed IPA verified.')
