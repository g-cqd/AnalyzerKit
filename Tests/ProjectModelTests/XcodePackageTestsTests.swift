import ProjectModel
import Testing

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The test targets of a project's local packages, for a scheme that tests everything: a scheme of only the native targets
/// left them out, and litmus's --all-test-targets called the packages' code untested (2026-12-07: TripKit, WalletKit and
/// FareKit, 74 of 145 mutants without coverage).
@Suite struct XcodePackageTestsTests {
    private let pbxproj = """
        // !$*UTF8*$!
        {
            archiveVersion = 1;
            objects = {
                ROOT = { isa = PBXProject; targets = (UNIT); packageReferences = (TRIP, WALLET, REMOTE, TRIP2); };
                UNIT = { isa = PBXNativeTarget; name = AppTests; productName = AppTests; productType = "com.apple.product-type.bundle.unit-test"; };
                TRIP = { isa = XCLocalSwiftPackageReference; relativePath = Modules/TripKit; };
                WALLET = { isa = XCLocalSwiftPackageReference; relativePath = "Modules/../Modules/WalletKit"; };
                REMOTE = { isa = XCRemoteSwiftPackageReference; repositoryURL = "https://example.com/x.git"; };
                TRIP2 = { isa = XCLocalSwiftPackageReference; relativePath = Modules/TripKit; };
            };
            rootObject = ROOT;
        }
        """

    private func layout(wallet: String) throws -> (root: String, project: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("packages-\(UUID().uuidString)").path
        let project = root + "/App.xcodeproj"
        try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
        try Data(pbxproj.utf8).write(to: URL(fileURLWithPath: project + "/project.pbxproj"))
        let trip = """
            // swift-tools-version: 6.0
            import PackageDescription
            let package = Package(
                name: "TripKit",
                targets: [
                    .target(name: "TripKit"),
                    .testTarget(name: "TripKitTests", dependencies: ["TripKit"]),
                    .testTarget(name: "TripKitSlowTests", dependencies: ["TripKit"]),
                ]
            )
            """
        for (name, manifest) in [("TripKit", trip), ("WalletKit", wallet)] {
            let directory = root + "/Modules/" + name
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try Data(manifest.utf8).write(to: URL(fileURLWithPath: directory + "/Package.swift"))
        }
        return (root, project)
    }

    @Test func `a project's local packages are read once each, remote ones left out`() throws {
        let (root, project) = try layout(wallet: "")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let canonical = URL(fileURLWithPath: root).standardizedFileURL.path
        let packages = try #require(XcodePackageTests.localPackages(project: project))
        #expect(
            packages.map { $0.replacingOccurrences(of: canonical, with: "") } == [
                "/Modules/TripKit", "/Modules/WalletKit",
            ]
        )
        #expect(XcodePackageTests.localPackages(project: root + "/Missing.xcodeproj") == nil)
    }

    @Test func `their test targets are read from the manifests, and a manifest that cannot be read is named`() throws {
        let (root, project) = try layout(wallet: "let package = makePackage()")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let (targets, unreadable) = XcodePackageTests.read(project: project)
        #expect(targets.map(\.name) == ["TripKitTests", "TripKitSlowTests"])
        #expect(targets.allSatisfy { $0.package.hasSuffix("/Modules/TripKit") })
        #expect(unreadable.count == 1 && unreadable[0].hasSuffix("/Modules/WalletKit"))
    }

    @Test func `a scheme names a package's test target by its name in the package's directory, as Xcode does`() throws {
        let (root, project) = try layout(wallet: "")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let canonical = URL(fileURLWithPath: root).standardizedFileURL.path
        let units = try #require(XcodeNativeTargets.read(project: project)).filter(\.isUnitTest)
        let packageTests = XcodePackageTests.read(project: project).targets
        let xml = XcodeSchemeWriter.testScheme(units, packageTests: packageTests, containerDirectory: canonical)
        #expect(xml.contains(#"BlueprintIdentifier = "TripKitTests""#))
        #expect(xml.contains(#"BuildableName = "TripKitTests""#))
        #expect(!xml.contains(#"BuildableName = "TripKitTests.xctest""#))
        #expect(xml.contains(#"ReferencedContainer = "container:Modules/TripKit""#))
        #expect(xml.contains(#"BuildableName = "AppTests.xctest""#), "the native targets as before")
        let directory = project + "/xcshareddata/xcschemes"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try Data(xml.utf8).write(to: URL(fileURLWithPath: directory + "/All.xcscheme"))
        let scheme = try #require(XcodeSchemeReader.schemes(in: project).first)
        #expect(scheme.testTargets == ["AppTests", "TripKitTests", "TripKitSlowTests"])
    }
}
