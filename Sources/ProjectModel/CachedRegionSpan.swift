/// Cacheable, `Codable` form of ``RegionSpan``: lines of one file that only debug builds or previews compile.
public struct CachedRegionSpan: Sendable, Hashable, Codable {
    public let startLine: Int
    public let endLine: Int
    /// `CodeRegion.rawValue`.
    public let region: UInt8

    public init(startLine: Int, endLine: Int, region: UInt8) {
        self.startLine = startLine
        self.endLine = endLine
        self.region = region
    }

    public init(_ span: RegionSpan) {
        self.init(startLine: span.startLine, endLine: span.endLine, region: span.region.rawValue)
    }

    public var regionSpan: RegionSpan {
        RegionSpan(startLine: startLine, endLine: endLine, region: CodeRegion(rawValue: region))
    }

    /// Computes the combined `CodeRegion` for `line` given file-level flags and cached line spans.
    /// - Complexity: O(*s*) in the number of region spans.
    public static func region(
        ofLine line: Int,
        spans: [CachedRegionSpan],
        isTestCode: Bool = false,
        isGenerated: Bool = false
    ) -> CodeRegion {
        var combined = CodeRegion.production
        if isTestCode { combined.formUnion(.test) }
        if isGenerated { combined.formUnion(.generated) }
        for span in spans where span.startLine <= line && line <= span.endLine {
            combined.formUnion(CodeRegion(rawValue: span.region))
        }
        return combined
    }
}
