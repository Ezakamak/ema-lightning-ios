#!/usr/bin/env python3
"""Prints the heights of the five bars that stand for each downloadable voice (App/DesignSystem/VoiceMark.swift).

The marks are not drawn by hand: each bar is one band of tones, from low to high, and its height says how strong the voice is there
compared with the other voices of the same pack, measured on its sample in App/Resources/VoiceSamples. Needs ffmpeg and numpy.
"""
import pathlib
import subprocess

import numpy as np

SAMPLES = pathlib.Path(__file__).resolve().parent.parent / 'App/Resources/VoiceSamples'
BANDS = [(80, 220), (220, 500), (500, 1200), (1200, 2800), (2800, 7000)]
RATE, WINDOW = 24000, 1024


def tones(path):
    """Energy of each band in dB, relative to the whole."""
    raw = subprocess.run(['ffmpeg', '-v', 'quiet', '-i', str(path), '-ac', '1', '-ar', str(RATE), '-f', 'f32le', '-'], capture_output=True, check=True).stdout
    audio = np.frombuffer(raw, np.float32)
    frames = np.array([audio[i:i + WINDOW] * np.hanning(WINDOW) for i in range(0, len(audio) - WINDOW, WINDOW // 2)])
    power = np.abs(np.fft.rfft(frames, axis=1)) ** 2
    loud = power[power.sum(1) > power.sum(1).max() * 1e-3].mean(0)
    frequency = np.fft.rfftfreq(WINDOW, 1 / RATE)
    bands = np.array([loud[(frequency >= low) & (frequency < high)].sum() for low, high in BANDS])
    return 10 * np.log10(bands / bands.sum())


voices = {path.stem: tones(path) for path in sorted(SAMPLES.glob('*.m4a')) if path.stem != 'ema'}
packs = [[v for v in voices if v.startswith(('kadin', 'erkek'))], [v for v in voices if v.startswith('yazgi')]]
for pack in packs:
    ranks = np.array([voices[v] for v in pack]).argsort(0).argsort(0) / (len(pack) - 1)
    for voice, rank in zip(pack, ranks):
        print(f'"{voice}": [{", ".join(str(round(40 + 60 * r)) for r in rank)}],')
# A pack with a single voice is compared with all others.
everyone = np.array(list(voices.values()))
for voice in [v for v in voices if not any(v in pack for pack in packs)]:
    distance = (voices[voice] - everyone.mean(0)) / everyone.std(0)
    print(f'"{voice}": [{", ".join(str(int(10 * round(float(h) * 10))) for h in np.clip(0.70 + 0.18 * distance, 0.40, 1))}],')
