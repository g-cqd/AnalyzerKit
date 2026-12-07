#if canImport(FoundationEssentials)
    internal import FoundationEssentials
#else
    internal import Foundation
#endif
public struct XcodeNativeTarget: Sendable, Hashable {
    /// The target's object identifier in `project.pbxproj` (a scheme's `BlueprintIdentifier`).
    public let id: String
    public let name: String
    public let productName: String
    public let productType: String
    /// The `.xcodeproj` directory, absolute.
    public let project: String

    public init(id: String, name: String, productName: String, productType: String, project: String) {
        self.id = id
        self.name = name
        self.productName = productName
        self.productType = productType
        self.project = project
    }

    /// A unit-test bundle (`bundle.unit-test`, or the legacy `bundle.ocunit-test`).
    public var isUnitTest: Bool {
        productType == "com.apple.product-type.bundle.unit-test"
            || productType == "com.apple.product-type.bundle.ocunit-test"
    }

    /// A UI-test bundle.
    public var isUITest: Bool { productType == "com.apple.product-type.bundle.ui-testing" }
}

/// Reads the native targets of a project from its `project.pbxproj`, never running Xcode.
public enum XcodeNativeTargets {
    /// The objects of the `.xcodeproj` at `project`, and its project object; nil when it cannot be read.
    static func projectObjects(
        _ project: String
    ) -> (objects: [String: PlistValue], project: [String: PlistValue])? {
        guard let data = FileManager.default.contents(atPath: project + "/project.pbxproj"),
            let root = OpenStepPlist.parse(Array(data))?.dictionary,
            let objects = root["objects"]?.dictionary, let rootID = root["rootObject"]?.string,
            let projectObject = objects[rootID]?.dictionary
        else { return nil }
        return (objects, projectObject)
    }

    /// The targets of the `.xcodeproj` at `project`, in the project's order; nil when it cannot be read.
    public static func read(project: String) -> [XcodeNativeTarget]? {
        guard let (objects, projectObject) = projectObjects(project) else { return nil }
        return (projectObject["targets"]?.strings ?? []).compactMap { id in
            guard let target = objects[id]?.dictionary, target["isa"]?.string == "PBXNativeTarget" else { return nil }
            let name = target["name"]?.string ?? id
            return XcodeNativeTarget(
                id: id,
                name: name,
                productName: target["productName"]?.string ?? name,
                productType: target["productType"]?.string ?? "",
                project: project
            )
        }
    }
}

/// Writes a shared scheme whose test action runs the given targets: what a tool generates when a workspace's own
/// schemes leave test targets out (a Tuist or Bazel workspace with dozens of modules).
public enum XcodeSchemeWriter {
    /// The `.xcscheme` XML building for testing and testing `targets`.
    /// - Parameter containerDirectory: the directory holding the project or workspace the scheme belongs to; each
    ///   target's project is referenced relative to it (`container:App.xcodeproj`), or by absolute path outside it.
    /// - Parameter packageTests: test targets of local packages, each named in its package's directory
    ///   (`container:Modules/TripKit`), as Xcode names them: a scheme of only the native targets leaves the packages'
    ///   tests out, and a tool reading its coverage would call their code untested.
    public static func testScheme(
        _ targets: [XcodeNativeTarget],
        packageTests: [XcodePackageTestTarget] = [],
        containerDirectory: String
    ) -> String {
        /// What a buildable is called: a native target by its object identifier and product, a package's test target by its
        /// name in the package's directory, as Xcode writes them.
        struct Buildable {
            var identifier: String
            var buildableName: String
            var name: String
            var container: String
        }
        let buildables =
            targets.map {
                Buildable(
                    identifier: $0.id,
                    buildableName: $0.productName + ".xctest",
                    name: $0.name,
                    container: containerReference($0.project, from: containerDirectory)
                )
            }
            + packageTests.map {
                Buildable(
                    identifier: $0.name,
                    buildableName: $0.name,
                    name: $0.name,
                    container: containerReference($0.package, from: containerDirectory)
                )
            }
        func reference(_ target: Buildable, indent: String) -> String {
            """
            \(indent)<BuildableReference
            \(indent)   BuildableIdentifier = "primary"
            \(indent)   BlueprintIdentifier = "\(escaped(target.identifier))"
            \(indent)   BuildableName = "\(escaped(target.buildableName))"
            \(indent)   BlueprintName = "\(escaped(target.name))"
            \(indent)   ReferencedContainer = "\(escaped(target.container))">
            \(indent)</BuildableReference>
            """
        }
        let entries = buildables.map { target in
            """
                     <BuildActionEntry
                        buildForTesting = "YES"
                        buildForRunning = "NO"
                        buildForProfiling = "NO"
                        buildForArchiving = "NO"
                        buildForAnalyzing = "NO">
            \(reference(target, indent: "            "))
                     </BuildActionEntry>
            """
        }
        let testables = buildables.map { target in
            """
                     <TestableReference
                        skipped = "NO">
            \(reference(target, indent: "            "))
                     </TestableReference>
            """
        }
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <Scheme
               LastUpgradeVersion = "1600"
               version = "1.7">
               <BuildAction
                  parallelizeBuildables = "YES"
                  buildImplicitDependencies = "YES">
                  <BuildActionEntries>
            \(entries.joined(separator: "\n"))
                  </BuildActionEntries>
               </BuildAction>
               <TestAction
                  buildConfiguration = "Debug"
                  selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
                  selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
                  shouldUseLaunchSchemeArgsEnv = "YES">
                  <Testables>
            \(testables.joined(separator: "\n"))
                  </Testables>
               </TestAction>
               <LaunchAction
                  buildConfiguration = "Debug"
                  launchStyle = "0"
                  debugDocumentVersioning = "YES"
                  allowLocationSimulation = "YES">
               </LaunchAction>
            </Scheme>

            """
    }

    /// `container:` and `path` relative to `directory` when inside it, else `absolute:` and `path` itself (Xcode
    /// joins a `container:` path to the directory even when it starts with `/`).
    private static func containerReference(_ path: String, from directory: String) -> String {
        let prefix = directory.hasSuffix("/") ? directory : directory + "/"
        return path.hasPrefix(prefix) ? "container:" + path.dropFirst(prefix.count) : "absolute:" + path
    }

    /// `text` with XML's five special characters escaped, for an attribute value.
    private static func escaped(_ text: String) -> String {
        var result = ""
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&apos;"
            default: result.append(character)
            }
        }
        return result
    }
}
