public import Foundation
internal import Suppression

/// Result of invoking a built analyzer CLI binary in a contract test.
public struct AnalyzerCLIRun: Sendable, Equatable {
    public let status: Int32
    public let output: Data
    public let errors: String

    public init(status: Int32, output: Data, errors: String) {
        self.status = status
        self.output = output
        self.errors = errors
    }
}

/// Shared harness for analyzer CLI contract tests (ADR-0017 goldens, ADR-0018 exit codes, suppression compatibility).
public enum AnalyzerContractHarness {
    /// Finds the newest built executable named `tool` under `<packageRoot>/.build/{debug,release}/<tool>`.
    public static func executable(named tool: String, packageRoot: URL) -> URL? {
        let build = packageRoot.appending(path: ".build")
        let candidates = ["debug", "release"]
            .map { build.appending(path: "\($0)/\(tool)") }
            .filter { FileManager.default.isExecutableFile(atPath: $0.path) }
        func modified(_ url: URL) -> Date {
            (try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path))?[.modificationDate]
                as? Date ?? .distantPast
        }
        return candidates.max { modified($0) < modified($1) }
    }

    /// Runs `executable` with `arguments` in `workingDirectory`, capturing exit status, stdout bytes, and stderr text.
    public static func run(
        executable: URL,
        arguments: [String],
        in workingDirectory: URL
    ) throws -> AnalyzerCLIRun {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "analyzer-run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let outputURL = scratch.appending(path: "stdout")
        let errorURL = scratch.appending(path: "stderr")
        _ = FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        _ = FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        let output = try FileHandle(forWritingTo: outputURL)
        let errors = try FileHandle(forWritingTo: errorURL)
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        try output.close()
        try errors.close()
        return AnalyzerCLIRun(
            status: process.terminationStatus,
            output: try Data(contentsOf: outputURL),
            errors: String(decoding: try Data(contentsOf: errorURL), as: UTF8.self)
        )
    }

    /// Creates a fresh git-marked temporary workspace with `clean/`, `finding/`, `invalid/` (bad UTF-8), `locked/` (mode 000),
    /// `empty/`, `malformed.json`, and optional per-severity configuration files for ADR-0018 exit-code tests.
    public static func makeExitCodeWorkspace(
        tool: String,
        findingSource: String,
        configurationForSeverity: ((String) -> String?)? = nil
    ) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "\(tool)-exit-\(UUID().uuidString)")
        let manager = FileManager.default
        for (directory, bytes) in [
            ("clean", Data("@main struct Clean {\n    static func main() {}\n}\n".utf8)),
            ("finding", Data(findingSource.utf8)),
            ("invalid", Data([0x6C, 0x65, 0x74, 0x20, 0xFF, 0x0A])),
            ("locked", Data("struct Locked {}\n".utf8)),
        ] {
            try manager.createDirectory(at: root.appending(path: directory), withIntermediateDirectories: true)
            try bytes.write(to: root.appending(path: "\(directory)/A.swift"))
        }
        try manager.createDirectory(at: root.appending(path: "empty"), withIntermediateDirectories: true)
        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: root.appending(path: "locked/A.swift").path)
        try Data("gitdir: none\n".utf8).write(to: root.appending(path: ".git"))
        try Data("{ not json".utf8).write(to: root.appending(path: "malformed.json"))
        if let makeConfig = configurationForSeverity {
            for severity in ["note", "warning", "error"] {
                if let text = makeConfig(severity) {
                    try Data(text.utf8).write(to: root.appending(path: "\(severity).json"))
                }
            }
        }
        return root
    }

    /// Restores permissions on `locked/A.swift` and deletes a workspace created by ``makeExitCodeWorkspace``.
    public static func removeExitCodeWorkspace(_ root: URL) {
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: root.appending(path: "locked/A.swift").path
        )
        try? FileManager.default.removeItem(at: root)
    }

    /// Copies golden corpus folders into a git-marked scratch directory and renames `*.swift.bytes` to `*.swift`.
    public static func copyGoldenCorpus(
        from testsDirectory: URL,
        parts: [String] = ["Fixtures", "Goldens/Corpus"],
        into scratch: URL
    ) throws -> URL {
        let corpus = scratch.appending(path: "corpus")
        try FileManager.default.createDirectory(at: corpus, withIntermediateDirectories: true)
        try Data("gitdir: none\n".utf8).write(to: corpus.appending(path: ".git"))
        for part in parts {
            let source = testsDirectory.appending(path: part)
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            let target = corpus.appending(path: part)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try FileManager.default.copyItem(at: source, to: target)
        }
        let entries = FileManager.default.enumerator(at: corpus, includingPropertiesForKeys: nil)
        let stored = (entries?.allObjects as? [URL] ?? []).filter { $0.lastPathComponent.hasSuffix(".swift.bytes") }
        for file in stored { try FileManager.default.moveItem(at: file, to: file.deletingPathExtension()) }
        return corpus
    }

    /// Replaces `originalUriBaseIds.SRCROOT.uri` with `file:///SRCROOT/` for deterministic SARIF golden comparison.
    public static func placeholdingSARIFRoot(_ output: Data) -> Data {
        let text = String(decoding: output, as: UTF8.self)
        let replaced = text.replacing(
            /("SRCROOT" : \{\s*"uri" : ")[^"]*(")/,
            with: { "\($0.output.1)file:///SRCROOT/\($0.output.2)" }
        )
        return Data(replaced.utf8)
    }

    /// Canonical sorted-key JSON comparison ignoring keys added by ADR-0017.
    public static func jsonEquals(actual: Data, expected: Data, ignoringKeys: Set<String> = []) throws -> Bool {
        guard var actualObj = try JSONSerialization.jsonObject(with: actual) as? [String: Any],
            let expectedObj = try JSONSerialization.jsonObject(with: expected) as? [String: Any]
        else { return false }
        for key in ignoringKeys { actualObj[key] = nil }
        return try JSONSerialization.data(withJSONObject: actualObj, options: [.sortedKeys])
            == JSONSerialization.data(withJSONObject: expectedObj, options: [.sortedKeys])
    }

    /// Checks standard suppression table behavior (region switches non-nested, line directives win over regions).
    public static func verifyRegionSwitchSemantics<Rule: Hashable & Sendable>(rule: Rule) -> Bool {
        let table = SuppressionTable(directives: [
            Directive(rules: [], kind: .regionDisable, line: 1, reason: "outer"),
            Directive(rules: [], kind: .regionDisable, line: 2, reason: "inner"),
            Directive(rules: [], kind: .regionEnable, line: 3, reason: nil),
            Directive(rules: [rule], kind: .acceptThis, line: 4, reason: "pin"),
        ])
        return table.suppression(for: rule, line: 2) == .some("inner")
            && table.suppression(for: rule, line: 3) == nil
            && table.suppression(for: rule, line: 4) == .some("pin")
    }
}
