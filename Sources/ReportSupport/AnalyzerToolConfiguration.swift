internal import AemiJSON
public import AnalyzerConfiguration
public import ProjectModel
public import SourceCorpus

#if canImport(FoundationEssentials)
    public import FoundationEssentials
#else
    public import Foundation
#endif

/// Common rule metadata shared by every analyzer tool (drives `rules`, SARIF metadata, config validation, and `--rules`).
public protocol AnalyzerRuleDescriptor: RawRepresentable, CaseIterable, Hashable, Sendable where RawValue == String {
    var defaultSeverity: Severity { get }
    var enabledByDefault: Bool { get }
    var summary: String { get }
    var explanation: String { get }
    var securityTags: [String]? { get }
}

extension AnalyzerRuleDescriptor {
    public var securityTags: [String]? { nil }
}

/// Per-rule enablement and severity overrides in `.arcleak.json` / `.deadwood.json` / `.dolly.json`.
public struct RuleSettings: Sendable, Codable, Equatable {
    public var enabled: Bool?
    public var severity: Severity?

    public init(enabled: Bool? = nil, severity: Severity? = nil) {
        self.enabled = enabled
        self.severity = severity
    }
}

/// Shared configuration contract for analyzer tools: handles ADR-0020 shared-config resolution, JSON decoding,
/// unknown-rule-ID rejection, region-selection validation, default severity/enablement lookup, and `PathFilter`.
public protocol AnalyzerToolConfiguration: Codable, Sendable, Equatable {
    associatedtype Rule: AnalyzerRuleDescriptor

    var rules: [String: RuleSettings] { get set }
    var exclude: [String] { get set }
    var root: String? { get set }
    var includeRegions: String? { get set }
    var excludeRegions: String? { get set }

    static var `default`: Self { get }
    static var sharedReading: SharedConfiguration.Tool { get }

    /// Optional tool-specific post-decode validation (e.g. value ranges). Default validates nothing extra.
    func validateAdditionalFields(path: String) throws(AnalyzerError)
}

extension AnalyzerToolConfiguration {
    public func validateAdditionalFields(path: String) throws(AnalyzerError) {}

    /// The parsed region selection; throws on an unknown region name from either key.
    public func regionSelection() throws(UnknownRegionName) -> RegionSelection {
        try RegionSelection(include: includeRegions, exclude: excludeRegions)
    }

    /// Resolves `explicit` (`--config`) or auto-discovered `.swift-analyzers.json` + tool config (ADR-0020).
    public static func resolve(
        explicit: String?,
        currentDirectory: String,
        analyzedPaths: [String]
    ) throws(AnalyzerError) -> (configuration: Self, sources: SharedConfiguration.Resolved) {
        let resolved: SharedConfiguration.Resolved
        do {
            resolved = try SharedConfiguration.resolve(
                for: sharedReading,
                explicit: explicit,
                currentDirectory: currentDirectory,
                analyzedPaths: analyzedPaths
            )
        } catch .unreadable(let path, let reason) {
            throw .configurationUnreadable(path: path, underlying: reason)
        } catch {
            throw .configurationInvalid(path: error.path, detail: error.reason)
        }
        guard let directory = resolved.directory, let last = resolved.sources.last else {
            return (.default, resolved)
        }
        let configuration = try decoded(Data(resolved.json), path: last.path, root: directory)
        return (configuration, resolved)
    }

    /// Loads the configuration in the file at `path`, as `--config` reads it.
    public static func load(path: String) throws(AnalyzerError) -> Self {
        try resolve(
            explicit: path,
            currentDirectory: FileManager.default.currentDirectoryPath,
            analyzedPaths: []
        ).configuration
    }

    /// Decodes and validates `data`: rule IDs, region names, and tool-specific invariants. `root` anchors `exclude` globs.
    public static func decoded(_ data: Data, path: String, root: String) throws(AnalyzerError) -> Self {
        var config: Self
        do {
            config = try AemiJSON.JSONDecoder().decode(Self.self, from: [UInt8](data))
        } catch {
            throw .configurationInvalid(path: path, detail: String(describing: error))
        }
        config.root = root
        if let bogus = config.rules.keys.first(where: { Rule(rawValue: $0) == nil }) {
            throw .configurationInvalid(path: path, detail: "unknown rule id \"\(bogus)\"")
        }
        try config.validateAdditionalFields(path: path)
        do {
            _ = try config.regionSelection()
        } catch {
            throw .configurationInvalid(path: path, detail: error.description)
        }
        return config
    }

    public func isEnabled(_ rule: Rule) -> Bool {
        rules[rule.rawValue]?.enabled ?? rule.enabledByDefault
    }

    public func severity(for rule: Rule) -> Severity {
        rules[rule.rawValue]?.severity ?? rule.defaultSeverity
    }

    /// `exclude` as one filter; build it once for many paths.
    public var pathFilter: PathFilter { PathFilter(exclude, root: root) }

    /// Whether `exclude` keeps findings in `path` out of the report.
    public func isExcluded(path: String) -> Bool {
        pathFilter.excludes(path)
    }
}
