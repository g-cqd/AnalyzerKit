internal import ArgumentParser
public import ProjectModel

#if canImport(FoundationEssentials)
    internal import FoundationEssentials
#else
    internal import Foundation
#endif

/// What `--only` and `--only-from` ask a run to report, read once for every analyzer: the rules they follow with the
/// output options, and the bounded read of an `--only-from` list (a file, or `-` for standard input).
public enum ReportScopeInput {
    /// The most an `--only-from` list may hold. A caller-supplied path list is trust-boundary input: 2,600 absolute paths
    /// is some 310 KB, and anything past the cap is a mistake or an attack rather than a change set.
    public static let byteCap = 4 * 1024 * 1024

    /// Refuses the combinations that would surprise:
    /// - `--write-baseline` with a scope: a baseline records the whole corpus's accepted debt, and a scoped run would
    ///   accept only the subset and drop the rest from it;
    /// - `--report-new-since` without one: every finding is reported then, so there is nothing to promote;
    /// - `--only-from -` with paths read from standard input too.
    public static func validate(input: InputOptions, output: OutputOptions) throws {
        let scoped = !input.only.isEmpty || input.onlyFrom != nil
        if output.writeBaseline != nil, scoped {
            throw ValidationError(
                "--write-baseline records whole-corpus debt and cannot be combined with "
                    + "--only/--only-from. Write the baseline unscoped, then scope the runs that use it."
            )
        }
        if output.reportNewSince != nil, !scoped {
            throw ValidationError("--report-new-since requires --only or --only-from")
        }
        if input.onlyFrom == "-", input.paths == ["-"] {
            throw ValidationError("--only-from - reads stdin, so paths cannot also come from stdin.")
        }
    }

    /// The files the run reports on, spelled by `canonicalize` as the run's findings spell their paths; nil reports
    /// everything. An empty scope is not nil: `--only-from` pointed at a change set with no Swift files, and nothing is
    /// reported.
    /// - Throws: `ValidationError` for an `--only-from` list that is not a regular file, is unreadable, or exceeds
    ///   ``byteCap``.
    public static func scope(of input: InputOptions, canonicalize: (String) -> String) throws -> ReportScope? {
        guard !input.only.isEmpty || input.onlyFrom != nil else { return nil }
        var listed = input.only
        if let onlyFrom = input.onlyFrom {
            listed.append(contentsOf: try entries(from: onlyFrom))
        }
        return ReportScope(files: listed, canonicalize: canonicalize)
    }

    /// The entries of the `--only-from` list at `source`: a regular file's, or standard input's for `-`.
    static func entries(from source: String, readLine: () -> String? = { Swift.readLine(strippingNewline: true) })
        throws -> [String]
    {
        if source == "-" {
            var text = ""
            while let line = readLine() {
                text += line + "\n"
                guard text.utf8.count <= byteCap else {
                    throw ValidationError("--only-from - exceeds the \(byteCap) byte cap")
                }
            }
            return entries(in: text)
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: source)
        guard (attributes?[.type] as? FileAttributeType) == .typeRegular else {
            throw ValidationError("--only-from: not a regular file: \(source)")
        }
        if let size = attributes?[.size] as? Int, size > byteCap {
            throw ValidationError("--only-from: \(source) exceeds the \(byteCap) byte cap")
        }
        guard let contents = try? String(contentsOfFile: source, encoding: .utf8) else {
            throw ValidationError("--only-from: unreadable: \(source)")
        }
        return entries(in: contents)
    }

    /// One entry per non-blank line of `text`, trimmed of spaces and tabs, a path git C-quoted unquoted.
    ///
    /// Every line end counts, not "\n" alone: "\r\n" is one `Character`, so splitting on "\n" kept a CRLF file one
    /// line and scoped every finding out (roadmap 0057). Trimmed by hand rather than with `trimmingCharacters(in:)`,
    /// which is corelibs-only: the analyzers build against FoundationEssentials on Linux.
    static func entries(in text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { line -> String in
                let trimmable: (Character) -> Bool = { $0 == " " || $0 == "\t" || $0 == "\r" }
                var entry = String(line.drop(while: trimmable).reversed().drop(while: trimmable).reversed())
                // git C-quotes paths with special bytes unless core.quotepath=false; the quotes go, so plain
                // quoted paths keep matching.
                if entry.hasPrefix("\""), entry.hasSuffix("\""), entry.count >= 2 {
                    entry = String(entry.dropFirst().dropLast())
                        .replacing("\\\"", with: "\"").replacing("\\\\", with: "\\")
                }
                return entry
            }
            .filter { !$0.isEmpty }
    }
}
