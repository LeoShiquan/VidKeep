// swift-tools-version: 6.0
import PackageDescription
import Foundation

// Some standalone Command Line Tools omit Swift Testing's macro search path.
// Scope this workaround to the test target and to the matching Apple SDK.
let commandLineTools = "/Library/Developer/CommandLineTools"
let testingPlugins = commandLineTools + "/usr/lib/swift/host/plugins/testing"
var testSettings: [SwiftSetting] = []
if Context.environment["SDKROOT"]?.hasPrefix(commandLineTools + "/SDKs/") == true,
   FileManager.default.fileExists(atPath: testingPlugins + "/libTestingMacros.dylib") {
    testSettings.append(.unsafeFlags(["-plugin-path", testingPlugins]))
}

let package = Package(
    name: "VidKeep",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "VidKeep"),
        .executableTarget(name: "IQiyiPublicMetadata"),
        .testTarget(
            name: "VidKeepTests",
            dependencies: ["VidKeep", "IQiyiPublicMetadata"],
            path: "Tests/Unit",
            swiftSettings: testSettings
        )
    ],
    swiftLanguageModes: [.v5]
)
