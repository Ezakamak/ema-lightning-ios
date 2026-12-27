"""Start an explicitly selected available iOS simulator; retain bounded CI boot diagnostics."""
import json
import os
import subprocess
from pathlib import Path

out = Path('build')
out.mkdir(exist_ok=True)

def run(args, timeout=30, check=True):
    print('+ ' + ' '.join(args), flush=True)
    return subprocess.run(args, timeout=timeout, check=check)

try:
    # CoreSimulatorService occasionally needs minutes to answer on a fresh runner (seen twice: 60 s timeout, nothing else wrong).
    # Retry with a longer budget instead of failing the whole job before any test runs.
    listing = None
    for attempt, budget in enumerate((90, 180, 300), start=1):
        try:
            listing = subprocess.check_output(['xcrun', 'simctl', 'list', 'devices', 'available', '-j'], timeout=budget)
            break
        except subprocess.TimeoutExpired:
            print(f'simctl list timed out after {budget} s (attempt {attempt}/3)', flush=True)
    if listing is None:
        raise RuntimeError('simctl list never answered')
    devices = json.loads(listing)['devices']
    runtimes = sorted((k for k in devices if '.iOS-' in k),
                      key=lambda k: tuple(map(int, k.split('.iOS-')[1].split('-'))), reverse=True)
    requested = os.environ.get('EMA_SIMULATOR_RUNTIME', 'iOS-26-2')
    selected = [r for r in runtimes if r.endswith('.' + requested)]
    if not selected:
        raise RuntimeError(f'Requested simulator {requested} unavailable; available: {runtimes}')
    family = os.environ.get('EMA_SIMULATOR_FAMILY', 'iPhone')  # 'iPad' runs the layout/accessibility tests on an iPad
    exact = os.environ.get('EMA_SIMULATOR_DEVICE')              # e.g. 'iPhone 15 Pro Max' for the size checks
    if exact:
        runtime = selected[0]
        device = next((d for d in devices[runtime] if d['name'] == exact), None)
        if device is None:   # an older model that the image does not create by default
            types = json.loads(subprocess.check_output(['xcrun', 'simctl', 'list', 'devicetypes', '-j'], timeout=180))['devicetypes']
            kind = next((t['identifier'] for t in types if t['name'] == exact), None)
            if kind is None:
                raise RuntimeError(f'No simulator device type named {exact}')
            created = subprocess.check_output(['xcrun', 'simctl', 'create', exact, kind, runtime], timeout=180, text=True).strip()
            device = {'name': exact, 'udid': created}
    else:
        runtime, device = next((r, d) for r in selected for d in devices[r] if family in d['name'])
    identifier = device['udid']
    print(f"Selected {runtime}: {device['name']} ({identifier})", flush=True)
    # A visible Simulator process also initializes the GUI services used by SpringBoard.
    run(['open', '-a', 'Simulator', '--args', '-CurrentDeviceUDID', identifier])
    # `boot` can hang on a loaded runner (seen: 90 s timeout) even though the device is already booting; bootstatus -b
    # waits for it and boots it if needed, so a boot timeout is retried instead of aborting the job before any test ran.
    try:
        run(['xcrun', 'simctl', 'boot', identifier], timeout=180, check=False)
    except subprocess.TimeoutExpired:
        print('simctl boot did not return within 180 s; waiting with bootstatus', flush=True)
    for attempt in range(1, 4):
        try:
            run(['xcrun', 'simctl', 'bootstatus', identifier, '-b'], timeout=300)
            break
        except subprocess.TimeoutExpired:
            print(f'bootstatus timed out (attempt {attempt}/3)', flush=True)
            if attempt == 3:
                raise
    (out / 'simulator-id').write_text(identifier)
except Exception:
    try:
        diagnostic = subprocess.check_output(['xcrun', 'simctl', 'list', '-j'], timeout=30)
        (out / 'simulator-diagnostics.json').write_bytes(diagnostic)
    except Exception as error:
        print(f'Diagnostics unavailable: {error}', flush=True)
    raise
