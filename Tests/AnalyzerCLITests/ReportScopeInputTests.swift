import ArgumentParser
import ProjectModel
import Testing

@testable import AnalyzerCLI

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

@Suite struct ReportScopeInputTests {
    private func input(_ arguments: [String]) throws -> InputOptions { try InputOptions.parse(arguments) }
    private func output(_ arguments: [String]) throws -> OutputOptions { try OutputOptions.parse(arguments) }

    @Test func `a list's entries are its non-blank lines, trimmed, CRLF and lone CR ending lines too`() {
        let text = "  a.swift\t\r\nb.swift\r\n\n   \nc.swift\rd.swift"
        #expect(ReportScopeInput.entries(in: text) == ["a.swift", "b.swift", "c.swift", "d.swift"])
    }

    @Test func `a path git quoted is unquoted, its escaped quotes and backslashes too`() {
        let text = #""Sources/a b.swift"\#n"say \"hi\".swift"\#n"back\\slash.swift""#
        #expect(ReportScopeInput.entries(in: text) == ["Sources/a b.swift", #"say "hi".swift"#, #"back\slash.swift"#])
    }

    @Test func `no scope reports everything; an empty list scopes everything out`() throws {
        let same: (String) -> String = { $0 }
        #expect(try ReportScopeInput.scope(of: input(["."]), canonicalize: same) == nil)
        let empty = FileManager.default.temporaryDirectory.appending(path: "scope-\(UUID().uuidString).txt")
        try "\n\n".write(to: empty, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: empty) }
        #expect(
            try ReportScopeInput.scope(of: input(["--only-from", empty.path]), canonicalize: same)
                == ReportScope(files: [], canonicalize: same)
        )
        #expect(
            try ReportScopeInput.scope(of: input(["--only", "a.swift"]), canonicalize: { "/root/" + $0 })
                == ReportScope(files: ["/root/a.swift"], canonicalize: same)
        )
    }

    @Test func `standard input past the cap, a directory, and a missing file are refused`() throws {
        var lines = Array(repeating: String(repeating: "x", count: 1_024), count: ReportScopeInput.byteCap / 1_024 + 1)
        #expect(throws: ValidationError.self) {
            _ = try ReportScopeInput.entries(from: "-") { lines.popLast() }
        }
        #expect(throws: ValidationError.self) {
            _ = try ReportScopeInput.entries(from: FileManager.default.temporaryDirectory.path)
        }
        #expect(throws: ValidationError.self) { _ = try ReportScopeInput.entries(from: "/nonexistent/scope.txt") }
    }

    @Test func `a scoped baseline, an unscoped report-new-since, and two readers of standard input are refused`() throws
    {
        #expect(throws: ValidationError.self) {
            try ReportScopeInput.validate(
                input: input(["--only", "a.swift"]),
                output: output(["--write-baseline", "b.json"])
            )
        }
        #expect(throws: ValidationError.self) {
            try ReportScopeInput.validate(input: input(["."]), output: output(["--report-new-since", "main"]))
        }
        #expect(throws: ValidationError.self) {
            try ReportScopeInput.validate(input: input(["--only-from", "-", "-"]), output: output([]))
        }
        try ReportScopeInput.validate(
            input: input(["--only", "a.swift"]),
            output: output(["--report-new-since", "main"])
        )
        try ReportScopeInput.validate(input: input(["."]), output: output(["--write-baseline", "b.json"]))
    }
}
