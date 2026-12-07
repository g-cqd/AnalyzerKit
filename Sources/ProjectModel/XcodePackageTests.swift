#if canImport(FoundationEssentials)
    internal import FoundationEssentials
#else
    internal import Foundation
#endif

/// A test target of a local Swift package an Xcode project references (`XCLocalSwiftPackageReference`): what a scheme
/// names by its target name in the package's directory, where a native target is named by its object identifier.
public struct XcodePackageTestTarget: Sendable, Hashable {
    public let name: String
    /// The package's directory, absolute.
    public let package: String

    public init(name: String, package: String) {
        self.name = name
        self.package = package
    }
}

/// Reads the test targets of the local packages a project references, from its `project.pbxproj` and the packages'
/// manifests as syntax: never running Xcode or a manifest.
public enum XcodePackageTests {
    /// The directories of the local packages `project` (an `.xcodeproj`, absolute) references, in the project's order;
    /// nil when the project cannot be read.
    public static func localPackages(project: String) -> [String]? {
        guard let data = FileManager.default.contents(atPath: project + "/project.pbxproj"),
            let root = OpenStepPlist.parse(Array(data))?.dictionary,
            let objects = root["objects"]?.dictionary, let rootID = root["rootObject"]?.string,
            let projectObject = objects[rootID]?.dictionary
        else { return nil }
        let projectDirectory = ProjectPaths.parent(project)
        var seen: Set<String> = []
        return (projectObject["packageReferences"]?.strings ?? []).compactMap { id in
            guard let reference = objects[id]?.dictionary, reference["isa"]?.string == "XCLocalSwiftPackageReference",
                let relative = reference["relativePath"]?.string
            else { return nil }
            let directory = ProjectPaths.join(projectDirectory, relative)
            return seen.insert(directory).inserted ? directory : nil
        }
    }

    /// The test targets of the local packages `project` references, in the project's and each manifest's order; and the
    /// packages whose test targets cannot be known without running their manifest (or that have none to read).
    public static func read(project: String) -> (targets: [XcodePackageTestTarget], unreadable: [String]) {
        var targets: [XcodePackageTestTarget] = []
        var unreadable: [String] = []
        for directory in localPackages(project: project) ?? [] {
            guard let data = FileManager.default.contents(atPath: directory + "/Package.swift"),
                case .targets(let declared) = PackageManifestReader.read(String(decoding: data, as: UTF8.self))
            else {
                unreadable.append(directory)
                continue
            }
            targets += declared.filter { $0.kind == "testTarget" }.map {
                XcodePackageTestTarget(name: $0.name, package: directory)
            }
        }
        return (targets, unreadable)
    }
}
