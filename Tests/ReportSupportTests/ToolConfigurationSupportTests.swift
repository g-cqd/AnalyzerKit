import AnalyzerConfiguration
import Foundation
import ProjectModel
import ReportSupport
import SourceCorpus
import Testing

private enum DummyRule: String, CaseIterable, AnalyzerRuleDescriptor {
    case alpha = "alpha-rule"
    case beta = "beta-rule"

    var defaultSeverity: Severity { self == .alpha ? .error : .warning }
    var enabledByDefault: Bool { self == .alpha }
    var summary: String { "summary \(rawValue)" }
    var explanation: String { "explanation \(rawValue)" }
}

private struct DummyConfig: AnalyzerToolConfiguration {
    typealias Rule = DummyRule
    var rules: [String: RuleSettings] = [:]
    var exclude: [String] = []
    var root: String?
    var includeRegions: String?
    var excludeRegions: String?

    static let `default` = DummyConfig()
    static let sharedReading = SharedConfiguration.Tool(name: "dummy", fileName: ".dummy.json", keys: ["rules"])
}

@Suite
struct ToolConfigurationSupportTests {
    @Test func `ToolConfiguration validates rule ids, regions, and computes severity and enabled state`() throws {
        let valid = Array(#"{"rules":{"beta-rule":{"enabled":true,"severity":"error"}},"exclude":["Gen/"]}"#.utf8)
        let cfg = try DummyConfig.decoded(Data(valid), path: "/tmp/.dummy.json", root: "/tmp")
        #expect(cfg.isEnabled(.alpha))
        #expect(cfg.isEnabled(.beta))
        #expect(cfg.severity(for: .beta) == .error)
        #expect(cfg.isExcluded(path: "/tmp/Gen/A.swift"))

        let badRule = Array(#"{"rules":{"nonexistent":{"enabled":false}}}"#.utf8)
        #expect(throws: AnalyzerError.self) {
            _ = try DummyConfig.decoded(Data(badRule), path: "/tmp/.dummy.json", root: "/tmp")
        }

        let badRegion = Array(#"{"includeRegions":"bogus"}"#.utf8)
        #expect(throws: AnalyzerError.self) {
            _ = try DummyConfig.decoded(Data(badRegion), path: "/tmp/.dummy.json", root: "/tmp")
        }
    }
}
