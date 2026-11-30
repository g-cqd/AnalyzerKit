//  Standard-library trims so the collectors and analyzer tools spell types cleanly
//  without linking corelibs Foundation (~51 MiB of ICU on Linux).

extension String {
    /// Equivalent of `trimmingCharacters(in: .whitespaces)`: spaces and horizontal tabs, not newlines.
    public var trimmedHorizontalWhitespace: String {
        let isHorizontal: (Character) -> Bool = { $0 == " " || $0 == "\t" }
        return String(self.drop(while: isHorizontal).reversed().drop(while: isHorizontal).reversed())
    }

    /// Equivalent of `trimmingCharacters(in: .whitespacesAndNewlines)`.
    public var trimmedWhitespaceAndNewlines: String {
        String(self.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed())
    }
}
