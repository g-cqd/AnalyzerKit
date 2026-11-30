#!/usr/bin/env swift
import Foundation

// Computes per-rule precision from a labelled corpus JSON and enforces the monotonic ratchet
// against a baseline JSON (ADR-0034). Uses Swift (available in every CI container, unlike python3).
//
// Usage:
//   swift Scripts/precision-ratchet.swift <corpus.json> <baseline.json> [--update-baseline]

struct Corpus: Decodable {
    struct Entry: Decodable {
        let tool: String
        let rule: String
        let verdict: String
    }
    let labels: [Entry]
}

struct Baseline: Codable {
    var floors: [String: Double]
}

let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2 else {
    FileHandle.standardError.write(
        Data("usage: precision-ratchet.swift <corpus.json> <baseline.json> [--update-baseline]\n".utf8)
    )
    exit(2)
}

let corpusPath = args[0]
let baselinePath = args[1]
let update = args.dropFirst(2).contains("--update-baseline")

let decoder = JSONDecoder()
let corpus = try decoder.decode(Corpus.self, from: Data(contentsOf: URL(fileURLWithPath: corpusPath)))
var baseline = try decoder.decode(Baseline.self, from: Data(contentsOf: URL(fileURLWithPath: baselinePath)))

struct Counts {
    var tp = 0
    var fp = 0
    var inconclusive = 0
}

var counts: [String: Counts] = [:]
for entry in corpus.labels {
    let key = "\(entry.tool):\(entry.rule)"
    switch entry.verdict {
    case "tp": counts[key, default: Counts()].tp += 1
    case "fp": counts[key, default: Counts()].fp += 1
    case "inconclusive": counts[key, default: Counts()].inconclusive += 1
    default:
        FileHandle.standardError.write(Data("error: unknown verdict '\(entry.verdict)' for \(key)\n".utf8))
        exit(2)
    }
}

var failed = false
let allKeys = Set(counts.keys).union(baseline.floors.keys).sorted()
print("Rule                                         TP   FP  Inc  Precision    Floor")
print(String(repeating: "-", count: 78))
for key in allKeys {
    let c = counts[key] ?? Counts()
    let decided = c.tp + c.fp
    let precision = decided > 0 ? Double(c.tp) / Double(decided) : 1.0
    let floor = baseline.floors[key] ?? 0.0
    var status = ""
    if decided > 0, precision + 1e-9 < floor {
        status = "  FAIL"
        failed = true
    } else if update, decided > 0, precision > floor {
        baseline.floors[key] = Double(Int(precision * 10_000)) / 10_000.0
    }
    let name = key.count >= 42 ? String(key.prefix(42)) : key + String(repeating: " ", count: 42 - key.count)
    let pStr = String(format: "%9.1f%%", precision * 100)
    let fStr = String(format: "%7.1f%%", floor * 100)
    print(
        "\(name) \(String(format: "%4d", c.tp)) \(String(format: "%4d", c.fp)) \(String(format: "%4d", c.inconclusive)) \(pStr) \(fStr)\(status)"
    )
}

if update {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    var data = try encoder.encode(baseline)
    data.append(UInt8(ascii: "\n"))
    try data.write(to: URL(fileURLWithPath: baselinePath), options: .atomic)
    print("updated \(baselinePath)")
}

exit(failed ? 1 : 0)
