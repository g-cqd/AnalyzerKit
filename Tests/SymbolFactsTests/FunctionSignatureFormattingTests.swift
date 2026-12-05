import SymbolFacts
import Testing

@Suite
struct FunctionSignatureFormattingTests {
    @Test func `FunctionSignature formats labels, selector, and display string`() {
        let sig = FunctionSignature(
            parameters: [
                .init(label: "id", name: "id", type: "Int"),
                .init(label: nil, name: "name", type: "String"),
                .init(label: "for", name: "target", type: "URL"),
            ],
            returnType: "Data",
            isAsync: true,
            isThrowing: true
        )
        #expect(sig.labels == ["id", nil, "for"])
        #expect(sig.selector == "(id:_:for:)")
        #expect(sig.display == "(id: Int, _ name: String, for target: URL) async throws -> Data")

        let voidSig = FunctionSignature(parameters: [], returnType: "Void")
        #expect(voidSig.selector == "()")
        #expect(voidSig.display == "()")
    }
}
