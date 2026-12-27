#!/usr/bin/env python3
"""Two ways a test can be lost without anybody noticing: a class that no workflow runs, and a skip that nobody has looked at.

    check-test-results.py --coverage     every test class is named in a workflow
    check-test-results.py <log> ...      an xcodebuild log contains only skips with a reviewed reason
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TARGETS = {'IntegrationTests': 'EMAIntegrationTests', 'UITests': 'SpeechUITests'}
# Nothing else may be skipped in a full run.
REVIEWED_SKIPS = {
    'SpeechProviderTests testProviderAudioUnitIsDiscoverableAndRendersRealAudio': 'the simulator hosts the extension in another process and hands out a proxy; ProviderAudioUnitTests drive the unit in process',
    'SystemSpeechPathTests testSystemWritePathProducesCompleteContinuousSpeech': 'iOS 26 simulators list no provider voices (Apple FB23549131)',
    'SystemSpeechPathTests testSystemSpeakPathFinishesInRealTime': 'iOS 26 simulators list no provider voices (Apple FB23549131)',
}
# Started by hand: screenshots and diagnostics.
OPT_IN = {'IPadAppStoreScreenshotTests', 'TipJarReviewScreenshotTests', 'DesignScreenshotTests', 'AuditProbeUITests'}


def classes():
    for folder, target in TARGETS.items():
        for source in sorted((ROOT / folder).glob('*.swift')):
            for match in re.finditer(r'class (\w+): XCTestCase', source.read_text()):
                yield target, match.group(1)


def uncovered():
    workflows = ''.join(path.read_text() for path in (ROOT / '.github/workflows').glob('*.yml'))
    return [f'{target}/{name} runs in no workflow' for target, name in classes()
            if name not in OPT_IN and not re.search(rf'-only-testing:{target}/{name}\b', workflows)]


def unreviewed(log):
    names = set(re.findall(r"Test Case '-\[\w+\.(\w+ \w+)\]' skipped", Path(log).read_text(errors='replace')))
    return [f'skipped without a reviewed reason: {name}' for name in sorted(names) if name not in REVIEWED_SKIPS]


if len(sys.argv) < 2:
    raise SystemExit(__doc__)
problems = uncovered() if sys.argv[1] == '--coverage' else [line for log in sys.argv[1:] for line in unreviewed(log)]
for line in problems:
    print('::error::' + line)
if not problems:
    print('Every test class runs in a workflow.' if sys.argv[1] == '--coverage' else 'No unreviewed skips.')
raise SystemExit(bool(problems))
