internal import AemiText

/// A file's lines over its bytes, and conversions between the tools' 1-based UTF-8 columns and the 0-based UTF-16
/// offsets LSP and SARIF count by default (roadmap 0051).
///
/// Lines end at LF, CRLF and CR, as the compiler ends them; a terminator is not part of its line, and a final one
/// starts an empty last line. The lines and the conversions are Aemi's `AemiText::LineIndex` (one SIMD pass over the
/// bytes; a conversion is arithmetic up to the first byte outside ASCII and transcodes in place after it); this type
/// keeps the tools' 1-based lines and columns. Invalid UTF-8 counts as `String(decoding:as:)` counts it, one
/// replacement character per maximal invalid subsequence.
public struct LineIndex: Sendable {
    private let lines: AemiText::LineIndex

    /// Indexes `bytes`, a file's contents.
    /// - Complexity: O(*n*) in the bytes.
    public init(_ bytes: [UInt8]) { lines = AemiText::LineIndex(bytes, breaks: .lineFeedOrReturn) }

    /// The number of lines; an empty file has one.
    public var lineCount: Int { lines.lineCount }

    /// The length in bytes of 1-based `line` without its terminator, or nil when there is no such line.
    public func length(ofLine line: Int) -> Int? {
        guard exists(line) else { return nil }
        return lines.end(ofLine: line - 1) - lines.start(ofLine: line - 1)
    }

    /// The bytes of 1-based `line` without its terminator, or nil when there is no such line.
    public func content(ofLine line: Int) -> ArraySlice<UInt8>? {
        guard exists(line) else { return nil }
        return lines.content(ofLine: line - 1)
    }

    /// The 1-based line holding the byte at `offset` (a terminator belongs to the line it ends); the end of the file
    /// belongs to the last line. Nil past the end.
    /// - Complexity: O(log *l*) in the lines.
    public func line(containingByte offset: Int) -> Int? {
        guard offset >= 0, offset <= lines.byteCount else { return nil }
        return lines.line(containing: offset) + 1
    }

    /// Checks whether a 1-based line number lies within `1 ... lineCount`.
    ///
    /// @fc:proof realizes smt2:isValidLineNumber
    /// @fc:spec requires: lineCount >= 1
    /// @fc:spec ensures: implies(result, line >= 1 && line <= lineCount)
    static func isValidLineNumber(_ line: Int, lineCount: Int) -> Bool {
        line >= 1 && line <= lineCount
    }

    /// Clamps a 1-based UTF-8 column into the byte range `start ... endOffset` without overflow.
    ///
    /// @fc:proof realizes smt2:clampedUTF8ByteOffset
    /// @fc:spec requires: start >= 0
    /// @fc:spec requires: start <= 1_000_000_000
    /// @fc:spec requires: endOffset >= start
    /// @fc:spec requires: endOffset <= 1_000_000_000
    /// @fc:spec requires: utf8Column >= -1_000_000
    /// @fc:spec requires: utf8Column <= 1_000_000_000
    /// @fc:spec ensures: result >= start
    /// @fc:spec ensures: result <= endOffset
    static func clampedUTF8ByteOffset(start: Int, endOffset: Int, utf8Column: Int) -> Int {
        let delta = utf8Column > 1 ? utf8Column - 1 : 0
        let span = endOffset - start
        let bounded = delta < span ? delta : span
        return start + bounded
    }

    /// Converts a byte offset on a line starting at `lineStart` into a 1-based UTF-8 column.
    ///
    /// @fc:proof realizes smt2:utf8ColumnFromOffset
    /// @fc:spec requires: lineStart >= 0
    /// @fc:spec requires: lineStart <= 1_000_000_000
    /// @fc:spec requires: offset >= lineStart
    /// @fc:spec requires: offset <= 1_000_000_000
    /// @fc:spec ensures: result >= 1
    /// @fc:spec ensures: result == offset - lineStart + 1
    static func utf8ColumnFromOffset(offset: Int, lineStart: Int) -> Int {
        offset - lineStart + 1
    }

    /// The 0-based UTF-16 offset of the 1-based UTF-8 `utf8Column` on 1-based `line`; a column past the end of the line
    /// is clamped to it. Nil when there is no such line.
    public func utf16Offset(line: Int, utf8Column: Int) -> Int? {
        guard exists(line) else { return nil }
        let start = lines.start(ofLine: line - 1)
        let end = lines.end(ofLine: line - 1)
        let offset = Self.clampedUTF8ByteOffset(start: start, endOffset: end, utf8Column: utf8Column)
        return lines.position(of: offset, in: .utf16).character
    }

    /// The 1-based UTF-8 column of the 0-based UTF-16 `utf16Offset` on 1-based `line`; an offset past the end of the
    /// line is clamped to it, and one inside a surrogate pair gives the start of its scalar. Nil when there is no such
    /// line.
    public func utf8Column(line: Int, utf16Offset: Int) -> Int? {
        guard exists(line),
            let offset = lines.offset(of: .init(line: line - 1, character: max(utf16Offset, 0)), in: .utf16)
        else { return nil }
        return Self.utf8ColumnFromOffset(offset: offset, lineStart: lines.start(ofLine: line - 1))
    }

    private func exists(_ line: Int) -> Bool { Self.isValidLineNumber(line, lineCount: lines.lineCount) }
}
