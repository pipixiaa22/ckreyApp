"""Check the 1.5 film timing and memory logs against the source specification."""
from pathlib import Path
import re
import statistics
import sys


def rows(path, prefix):
    return [line.split(",")[1:] for line in path.read_text().splitlines() if line.startswith(prefix + ",")]


def read(root):
    fast = root / "film-60s.log"
    long = root / "film-600s.log"
    runs = rows(fast, "run")
    if len(runs) < 5:
        raise ValueError("至少需要五轮短片测量")
    short_times = [float(row[1]) for row in runs]
    assert all(row[2] == "1800" for row in runs)
    first = float(rows(root / "cold.log", "run")[0][1])
    longrun = rows(long, "run")[0]
    assert longrun[2] == "18000"
    samples = [tuple(map(float, row)) for row in rows(long, "sample")]
    assert len(samples) >= 20
    # FilmExport maps frame progress 0–1 to 0–0.97 before closing.
    def values(start, end):
        return [rss for _, p, rss in samples if start <= p * 600 / 0.97 < end]
    middle = statistics.median(values(270, 330))
    last = statistics.median(values(540, 600))
    peak = float(rows(long, "memory")[0][2])
    assert float(rows(long, "memory")[0][0]) > 0 and peak > 0
    preview = (root / "preview.log").read_text()
    p95 = float(re.search(r"p95 ([\d.]+) ms", preview).group(1))
    missed, total = map(int, re.search(r"missed deadlines (\d+) / (\d+)", preview).groups())
    assert total == 1800
    print(f"Cold 60s {first:.3f}s; 5 runs {short_times}")
    print(f"60s median {statistics.median(short_times):.3f}s, max {max(short_times):.3f}s, ratio {statistics.median(short_times)/60:.4f}")
    print(f"Preview P95 {p95:.2f} ms, missed {missed}/{total} ({missed/total:.3%})")
    print(f"600s encoded in {longrun[1]}s, ratio {float(longrun[1])/600:.4f}")
    print(f"Peak delta {peak:.2f} MiB, mid {middle:.2f} MiB, last {last:.2f} MiB, delta {last-middle:+.2f} MiB")
    print("One-minute medians MiB:", [round(statistics.median(values(t, t+60)), 2) for t in range(0, 600, 60)])
    if statistics.median(short_times)>30 or max(short_times)>45 or peak>768 or abs(last-middle)>64 or p95>150 or missed/total>=.01:
        raise SystemExit("性能未达到验收要求")
    print("PASS: local encoding, renderer/mixer preview and memory thresholds")


if __name__ == "__main__":
    read(Path(sys.argv[1] if len(sys.argv) > 1 else "Docs/1.5/data"))
