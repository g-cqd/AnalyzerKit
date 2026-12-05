public import Foundation

/// Tool-specific inputs for the ADR-0018 exit-code contract matrix.
public struct ExitCodeContractSpec: Sendable {
    public let tool: String
    public let subcommand: String
    public let findingSource: String
    public let configurationForSeverity: (@Sendable (String) -> String?)?
    public let extraArguments: [String]
    public let hasBaseline: Bool
    public let packageRoot: URL

    public init(
        tool: String,
        subcommand: String = "analyze",
        findingSource: String,
        configurationForSeverity: (@Sendable (String) -> String?)?,
        extraArguments: [String] = ["--no-cache"],
        hasBaseline: Bool = true,
        packageRoot: URL
    ) {
        self.tool = tool
        self.subcommand = subcommand
        self.findingSource = findingSource
        self.configurationForSeverity = configurationForSeverity
        self.extraArguments = extraArguments
        self.hasBaseline = hasBaseline
        self.packageRoot = packageRoot
    }

    /// Runs a matrix of `(arguments, expectedExitStatus)` against a fresh ADR-0018 workspace, returning any mismatches.
    public func check(_ table: [(arguments: [String], status: Int32)]) throws -> [String] {
        guard let exe = AnalyzerContractHarness.executable(named: tool, packageRoot: packageRoot) else {
            return ["build \(tool) first"]
        }
        let root = try AnalyzerContractHarness.makeExitCodeWorkspace(
            tool: tool,
            findingSource: findingSource,
            configurationForSeverity: configurationForSeverity
        )
        defer { AnalyzerContractHarness.removeExitCodeWorkspace(root) }
        var failures: [String] = []
        for row in table {
            let run = try AnalyzerContractHarness.run(
                executable: exe,
                arguments: [subcommand] + row.arguments + extraArguments,
                in: root
            )
            if run.status != row.status {
                failures.append(
                    "\(tool) \(row.arguments.joined(separator: " ")) exited \(run.status), expected \(row.status)"
                )
            }
        }
        return failures
    }

    /// Runs the full ADR-0018 severity, usage, unreadable-corpus, invalid-config/baseline, and unwritable-output matrix.
    public func verifyAll(includeUnreadableCheck: Bool = ProcessInfo.processInfo.userName != "root") throws -> [String]
    {
        var table: [(arguments: [String], status: Int32)] = [
            (["clean"], 0),
            (["clean", "--strict"], 0),
            (["clean", "--no-such-option"], 64),
            (["absent"], 64),
            (["empty"], 64),
        ]
        if let makeConfig = configurationForSeverity, makeConfig("error") != nil {
            table += [
                (["finding", "--config", "note.json"], 0),
                (["finding", "--config", "note.json", "--strict"], 0),
                (["finding", "--config", "warning.json"], 0),
                (["finding", "--config", "warning.json", "--strict"], 1),
                (["finding", "--config", "error.json"], 1),
                (["finding", "--config", "error.json", "--strict"], 1),
                (["clean", "--config", "malformed.json"], 78),
                (["clean", "--config", "absent.json"], 78),
            ]
        } else {
            table += [(["finding"], 0), (["finding", "--strict"], 1)]
        }
        if includeUnreadableCheck {
            table += [(["locked"], 70), (["locked", "clean"], 0)]
        }
        if hasBaseline {
            table += [
                (["clean", "--baseline", "malformed.json"], 78),
                (["clean", "--baseline", "absent.json"], 78),
                (["finding", "--write-baseline", "/nonexistent-\(UUID().uuidString)/baseline.json"], 74),
            ]
        }
        return try check(table)
    }
}
