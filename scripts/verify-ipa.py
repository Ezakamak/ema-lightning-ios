#!/usr/bin/env python3
"""Verify that the IPA contains the exact offline model/runtime/license payload."""
import hashlib
import json
import plistlib
from pathlib import Path
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1]) as archive:
    assert archive.testzip() is None
    prefix = 'Payload/EMALightning.app/'
    assert not any('_CodeSignature/' in p or p.endswith('embedded.mobileprovision') for p in archive.namelist())
    manifest = json.loads(archive.read(prefix + 'EMA/ASSETS.json'))
    for entry in manifest['files']:
        data = archive.read(prefix + 'EMA/' + entry['path'])
        assert len(data) == entry['bytes'], entry['path']
        assert hashlib.sha256(data).hexdigest() == entry['sha256'], entry['path']
    for name in ['LICENSE', 'NOTICE']:
        assert archive.read(prefix + name + '.txt') == Path(name).read_bytes()
    info = plistlib.loads(archive.read(prefix + 'Info.plist'))
    assert info['NSAppTransportSecurity']['NSAllowsLocalNetworking'] is True
    assert not info['NSAppTransportSecurity'].get('NSAllowsArbitraryLoads', False)
    print(f"Verified {len(manifest['files'])} bundled model/runtime/license assets in unsigned IPA.")

    mp3 = json.loads(archive.read(prefix + 'MP3/ASSETS.json'))
    for entry in mp3['files']:
        data = archive.read(prefix + 'MP3/' + entry['path'])
        assert len(data) == entry['bytes'] and hashlib.sha256(data).hexdigest() == entry['sha256'], entry['path']
    assert archive.read(prefix + 'Brand/Logo-original.jpg') == Path('App/Resources/Brand/Logo-original.jpg').read_bytes()
    assert any(p.startswith(prefix + 'AppIcon') and p.endswith('.png') for p in archive.namelist()), 'Missing application icon'
    privacy = plistlib.loads(archive.read(prefix + 'PrivacyInfo.xcprivacy'))
    assert privacy['NSPrivacyTracking'] is False
    assert 'audio' in info['UIBackgroundModes']
    print(f"Verified {len(mp3['files'])} MP3 encoder/source/license assets, original logo, icon and privacy manifest.")

    # ---- 1.3: speech provider extension ----
    expected_version = sys.argv[2] if len(sys.argv) > 2 else None
    ext = prefix + 'PlugIns/EMASpeechProvider.appex/'
    names = archive.namelist()
    assert ext + 'Info.plist' in names, 'Missing PlugIns/EMASpeechProvider.appex'
    ext_info = plistlib.loads(archive.read(ext + 'Info.plist'))
    assert ext_info['CFBundleIdentifier'] == info['CFBundleIdentifier'] + '.speechprovider'
    assert ext_info['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.AudioUnit-Speech'  # what Apple's own speech synthesizers declare
    comp = ext_info['NSExtension']['NSExtensionAttributes']['AudioComponents'][0]
    assert comp['type'] == 'ausp' and comp['sandboxSafe'] is True
    assert ext_info['CFBundleShortVersionString'] == info['CFBundleShortVersionString'], 'Extension/app version mismatch'
    assert ext_info['CFBundleVersion'] == info['CFBundleVersion'], 'Extension/app build mismatch'
    if expected_version:
        assert info['CFBundleShortVersionString'] == expected_version, info['CFBundleShortVersionString']
    assert not any(('_CodeSignature/' in n) or n.endswith('embedded.mobileprovision') for n in names)
    ext_privacy = plistlib.loads(archive.read(ext + 'PrivacyInfo.xcprivacy'))
    assert ext_privacy['NSPrivacyTracking'] is False
    # The extension carries its own copy of the exact models (it cannot rely on reading the app bundle).
    for entry in manifest['files']:
        if entry['path'] in ('models/text.onnx', 'models/sound.onnx', 'models/decoder.onnx', 'models/meta.json'):
            data = archive.read(ext + entry['path'].split('/')[-1])
            assert hashlib.sha256(data).hexdigest() == entry['sha256'], 'Extension model differs: ' + entry['path']
    assert hashlib.sha256(archive.read(ext + 'pronunciations.json')).hexdigest() == hashlib.sha256(
        Path('App/Resources/EMA/pronunciations.json').read_bytes()).hexdigest() if (ext + 'pronunciations.json') in names else True
    sizes = {n: archive.getinfo(n).file_size for n in names if n.startswith(ext) and archive.getinfo(n).file_size > 1_000_000}
    print('Verified speech provider extension; large payload files:', sizes)
