/// One line of the `xcode` output format, which Xcode and SwiftPM build logs turn into inline diagnostics:
/// `path:line:column: severity: [rule] message`, the `[rule]` omitted when there is none.
///
/// The path and the message come from the analyzed project (a file name, an identifier quoted in a message), which a
/// pull request controls. A line break in either would end the line and let the rest read as a diagnostic of its
/// choosing, so control characters are written escaped (`\n`, `\r`, `\t`, `\u{1B}`).
public enum XcodeDiagnostic {
    public static func line(
        path: String,
        line: Int,
        column: Int,
        severity: String,
        rule: String?,
        message: String
    ) -> String {
        "\(escaped(path)):\(line):\(column): \(escaped(severity)): " + (rule.map { "[\(escaped($0))] " } ?? "")
            + escaped(message)
    }

    /// `text` with its control characters escaped; unchanged (no copy) when it has none.
    public static func escaped(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: needsEscape) else { return text }
        var result = ""
        result.reserveCapacity(text.utf8.count + 8)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case _ where needsEscape(scalar):
                result += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// C0 and C1 controls, DEL, and the line and paragraph separators: what can end or rewrite a line.
    static func needsEscape(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) || scalar.value == 0x2028
            || scalar.value == 0x2029
    }
}
