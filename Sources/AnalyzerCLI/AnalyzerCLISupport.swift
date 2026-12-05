internal import AnalyzerConfiguration
internal import ArgumentParser
internal import ProjectModel
public import ReportSupport
public import SourceCorpus

#if canImport(FoundationEssentials)
    internal import FoundationEssentials
#else
    internal import Foundation
#endif

/// Configuration `exclude` combined with command-line `--exclude-path` filters.
public struct CombinedExclusion: Sendable {
    public let fromFile: PathFilter
    public let commandLine: PathFilter

    public init(fromFile: PathFilter, commandLine: PathFilter) {
        self.fromFile = fromFile
        self.commandLine = commandLine
    }

    public var isEmpty: Bool { fromFile.isEmpty && commandLine.isEmpty }
    public func excludes(_ path: String) -> Bool { fromFile.excludes(path) || commandLine.excludes(path) }
}

extension ReportOutputFormat {
    public init(_ format: OutputOptions.Format) {
        switch format {
        case .xcode: self = .xcode
        case .json: self = .json
        case .sarif: self = .sarif
        }
    }
}

/// Shared CLI operations used identically by `arcleak`, `deadwood`, and `dolly`.
public enum AnalyzerCLISupport {
    /// Applies `--rules` selection to `configuration`, disabling all unrequested rules and rejecting unknown names.
    public static func applyRuleSelection<C: AnalyzerToolConfiguration>(
        _ wanted: [String]?,
        toolName: String,
        to configuration: inout C
    ) throws {
        guard let wanted else { return }
        for name in wanted where C.Rule(rawValue: name) == nil {
            throw ValidationError("no rule named \(name); `\(toolName) rules` lists them")
        }
        var settings = configuration.rules
        for rule in C.Rule.allCases where !wanted.contains(rule.rawValue) {
            settings[rule.rawValue, default: RuleSettings()].enabled = false
        }
        configuration.rules = settings
    }

    /// Resolves configuration with ADR-0020 verbose logging and maps errors into exit code 78.
    public static func loadConfiguration<C: AnalyzerToolConfiguration>(
        toolName: String,
        input: InputOptions,
        verbose: Bool,
        stderr: StandardErrorWriter = .standard
    ) throws -> C {
        do {
            let (configuration, sources) = try C.resolve(
                explicit: input.config,
                currentDirectory: FileManager.default.currentDirectoryPath,
                analyzedPaths: input.paths
            )
            if verbose {
                for line in sources.verboseLines(tool: toolName) { stderr.write(line + "\n") }
            }
            return configuration
        } catch {
            stderr.write("\(toolName): \(error)\n")
            throw ExitCode(ExitStatus.badConfiguration.rawValue)
        }
    }

    /// Prints either a single rule's full explanation or the full rule catalog + suppression guide.
    public static func printRules<Rule: AnalyzerRuleDescriptor>(
        _ ruleType: Rule.Type,
        selected: String?,
        suppressionPrefix: String,
        suppressionReasonHint: String
    ) throws {
        if let selected {
            guard let id = Rule(rawValue: selected) else {
                let known = Rule.allCases.map(\.rawValue).joined(separator: ", ")
                throw ValidationError("unknown rule \"\(selected)\" — known rules: \(known)")
            }
            print("\(id.rawValue)  [default: \(id.defaultSeverity.rawValue)]")
            print("")
            print(id.explanation)
            return
        }
        for rule in Rule.allCases {
            print("\(rule.rawValue)  [\(rule.defaultSeverity.rawValue)]")
            print("    \(rule.summary)")
        }
        print(
            """

            Suppression:
              // @\(suppressionPrefix):accept -- <\(suppressionReasonHint)>
              // @\(suppressionPrefix):accept:this <rule|all> [-- reason]
              // @\(suppressionPrefix):accept:next <rule|all> [-- reason]
              // @\(suppressionPrefix):disable <rule|all> … // @\(suppressionPrefix):enable <rule|all>
            """
        )
    }

    /// Runs `body` and converts thrown errors into `<tool>: <error>` on stderr + `status` exit code.
    public static func orExit<T>(
        toolName: String,
        status: ExitStatus,
        stderr: StandardErrorWriter = .standard,
        _ body: () throws -> T
    ) throws -> T {
        do {
            return try body()
        } catch {
            stderr.write("\(toolName): \(error)\n")
            throw ExitCode(status.rawValue)
        }
    }
}
