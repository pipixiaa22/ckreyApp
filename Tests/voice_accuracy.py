"""Score human-labelled word onsets. No network or credentials.

Each row is one labelled onset. The same cue may have multiple rows.
Columns: source,cue,tag,reference_ms,predicted_ms,automatic
source is recorded or generated, automatic is yes or no. Leave predicted_ms
empty only for rows rejected by the aligner. Times are clip-relative.
"""
import csv
import math
from collections import defaultdict
from pathlib import Path
import sys


def score(rows):
    totals, errors, utterances = defaultdict(int), defaultdict(list), defaultdict(set)
    seen = set()
    for row in rows:
        source = row["source"].strip()
        cue = row["cue"].strip()
        tag = row["tag"].strip()
        accepted = row["automatic"].strip()
        if source not in ("recorded", "generated") or not cue or not tag or tag == "all":
            raise ValueError("无效的来源、句号或标记类别")
        if accepted not in ("yes", "no"):
            raise ValueError("automatic 应为 yes 或 no")
        reference = float(row["reference_ms"])
        if not math.isfinite(reference) or reference < 0:
            raise ValueError("人工标注起点必须是有限非负毫秒值")
        key = (source, cue, reference)
        if key in seen:
            raise ValueError("重复的词首标注")
        seen.add(key)
        for group in ((source, "all"), (source, tag)):
            totals[group] += 1
            utterances[group].add(cue)
            if accepted == "yes":
                onset = float(row["predicted_ms"])
                if not math.isfinite(onset) or onset < 0:
                    raise ValueError("自动通过的词首缺少有效起点")
                errors[group].append(abs(onset - reference))
    met = True
    summary = []
    for key in sorted(totals):
        values = sorted(errors[key])
        fraction = len(values) / totals[key]
        p95 = values[math.ceil(0.95 * len(values)) - 1] if values else math.inf
        count = len(utterances[key])
        summary.append((*key, count, totals[key], f"{fraction:.2%}", round(p95, 2)))
        if key[1] == "all" and (count < 50 or fraction < 0.9 or p95 > 120):
            met = False
    for source in ("recorded", "generated"):
        if not all((source, tag) in totals for tag in ("all", "number", "english", "pause")):
            met = False
    return summary, met


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("python3 Tests/voice_accuracy.py annotations.csv")
    with Path(sys.argv[1]).open(newline="", encoding="utf-8-sig") as stream:
        report, passed = score(csv.DictReader(stream))
    writer = csv.writer(sys.stdout)
    writer.writerow(["source", "tag", "cues", "onsets", "accepted", "p95_ms"])
    writer.writerows(report)
    if not passed:
        raise SystemExit("样本不足或未达验收线。两类各需至少 50 句，并分别覆盖 number、english、pause。")
