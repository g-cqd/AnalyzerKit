# Precision & Recall Governance (ADR-0034)

Every rule in `arcleak` (`analyze` and `obligations`) and `fcheck` (`check`) is enabled by default. Rather than gating
rule enablement on an arbitrary threshold, each rule is governed by two complementary suites:

1. **Recall suite (in-repo fixtures).** Every catalog entry in `Primitives.Catalog` and every rule has at least one
   positive fixture (must report) and one negative fixture (must stay silent), checked on every PR in `swift test`.
2. **Labelled precision corpus (`precision-corpus.json`).** Findings sampled from the 30-project open-source corpus
   (6.5 M lines of Swift) are human-labelled as `tp` (true positive), `fp` (false positive), or `inconclusive` (cannot
   be judged without missing build/runtime context).

## Ratchet rule

- For each rule `r`, precision is `tp / (tp + fp)` over its labelled findings.
- `Scripts/precision-ratchet.py` reads the labelled corpus and `precision-baseline.json`, computes per-rule precision,
  writes a summary table, and **fails if any rule's precision falls below its recorded floor** (with `90%` as the
  ongoing target each rule is worked toward).
- Adding new labels or fixing false positives updates `precision-baseline.json` monotonically upward; a regression
  cannot silently slip in.

## Label format (`precision-corpus.json`)

```json
{
  "corpusVersion": 1,
  "projects": 30,
  "labels": [
    {
      "tool": "arcleak",
      "rule": "stored-closure-strong-self",
      "project": "Signal-iOS",
      "path": "Signal/src/ViewControllers/Example.swift",
      "line": 42,
      "verdict": "tp",
      "note": "self.handler stores closure capturing self strongly; never cleared"
    }
  ]
}
```
