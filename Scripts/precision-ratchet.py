#!/usr/bin/env python3
"""Computes per-rule precision from a labelled corpus JSON and enforces the monotonic ratchet
against a baseline JSON (ADR-0034).

Usage:
  Scripts/precision-ratchet.py <corpus.json> <baseline.json> [--update-baseline]
"""
import collections, json, sys

if len(sys.argv) < 3:
    print(__doc__, file=sys.stderr)
    sys.exit(2)

corpus_path, baseline_path = sys.argv[1], sys.argv[2]
update = "--update-baseline" in sys.argv[3:]

corpus = json.load(open(corpus_path))
baseline = json.load(open(baseline_path))

counts = collections.defaultdict(lambda: {"tp": 0, "fp": 0, "inconclusive": 0})
for entry in corpus.get("labels", []):
    key = f"{entry['tool']}:{entry['rule']}"
    verdict = entry["verdict"]
    if verdict not in ("tp", "fp", "inconclusive"):
        print(f"error: unknown verdict {verdict!r} for {key}", file=sys.stderr)
        sys.exit(2)
    counts[key][verdict] += 1

floors = baseline.get("floors", {})
failed = False
print(f"{'Rule':<42} {'TP':>4} {'FP':>4} {'Inc':>4} {'Precision':>10} {'Floor':>8}")
print("-" * 78)
for key in sorted(set(counts) | set(floors)):
    c = counts[key]
    decided = c["tp"] + c["fp"]
    precision = (c["tp"] / decided) if decided > 0 else 1.0
    floor = floors.get(key, 0.0)
    status = ""
    if decided > 0 and precision + 1e-9 < floor:
        status = "  FAIL"
        failed = True
    elif update and decided > 0 and precision > floor:
        floors[key] = int(precision * 10000) / 10000.0
    print(f"{key:<42} {c['tp']:>4} {c['fp']:>4} {c['inconclusive']:>4} {precision*100:>9.1f}% {floor*100:>7.1f}%{status}")

if update:
    baseline["floors"] = dict(sorted(floors.items()))
    open(baseline_path, "w").write(json.dumps(baseline, indent=2) + "\n")
    print(f"updated {baseline_path}")

sys.exit(1 if failed else 0)
