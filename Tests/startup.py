"""Time a temporary project library to the first native window paint."""
from pathlib import Path
import json
import os
import statistics
import subprocess
import tempfile
import time

root = Path(__file__).resolve().parents[1]
swift = root / '.build/Build/Products/Release/漫格.app/Contents/MacOS/漫格'
legacy = os.environ.get('SBE_LEGACY_ROOT')
qt = Path(legacy) / 'dist/Speech Bubble Editor.app/Contents/MacOS/SpeechBubbleEditor' if legacy else None
with tempfile.TemporaryDirectory() as folder:
    results = {'Qt':[], 'Swift':[]}
    for index in range(5):
        if qt and qt.exists():
            report = str(Path(folder) / f'paint-{index}.json')
            env = dict(os.environ,QT_QPA_PLATFORM='cocoa')
            env['SBE_LAUNCH_STARTED_NS'] = str(time.perf_counter_ns())
            subprocess.run([qt,'--startup-test',report],check=True,timeout=30,env=env)
            results['Qt'].append(json.loads(Path(report).read_text())['launch_to_first_paint_ms'])
        start = time.perf_counter_ns()
        data = subprocess.check_output([swift,'--measure-startup'],timeout=30).decode()
        stamp = next(int(line.split()[-1]) for line in data.splitlines() if line.startswith('first-frame-ns'))
        results['Swift'].append((stamp-start)/1e6)
    for label, timings in results.items():
        if timings:
            print(label, [round(v,2) for v in timings], 'median ms', round(statistics.median(timings),2))
