import Foundation
import ProjectModel
import Testing

@Suite
struct CachedRegionSpanTests {
    @Test func `CachedRegionSpan round-trips Codable and computes line regions`() throws {
        let original = RegionSpan(startLine: 10, endLine: 20, region: [.debugOnly, .preview])
        let cached = CachedRegionSpan(original)
        let data = try JSONEncoder().encode(cached)
        let decoded = try JSONDecoder().decode(CachedRegionSpan.self, from: data)
        #expect(decoded == cached)
        #expect(decoded.regionSpan == original)
        #expect(
            CachedRegionSpan.region(ofLine: 15, spans: [decoded], isTestCode: true) == [.test, .debugOnly, .preview]
        )
        #expect(CachedRegionSpan.region(ofLine: 5, spans: [decoded], isGenerated: true) == [.generated])
    }
}
