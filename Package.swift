// swift-tools-version:6.0
import PackageDescription

// The neighbours come from GitHub, or from the folder SWIFT_MULTIPLATFORM_LOCAL, where each has its repo's name.
func library(_ repo: String) -> Package.Dependency {
    Context.environment["SWIFT_MULTIPLATFORM_LOCAL"].map { .package(path: "\($0)/\(repo)") } ?? .package(url: "https://github.com/CubanAzcuy/\(repo).git", branch: "main")
}
let core: (String) -> Target.Dependency = { .product(name: $0, package: "swift-multiplatform") }
// Foundation brings 36 MB of data on Android and Linux; this has the few types that are needed.
let foundation = Target.Dependency.product(name: "SwiftMultiplatformFoundation", package: "swift-multiplatform", condition: .when(platforms: [.android, .linux]))
// Linux: the core's file dialogs and notifications are part of its UI module.
let ui = Target.Dependency.product(name: "SwiftMultiplatform", package: "swift-multiplatform", condition: .when(platforms: [.linux]))

let package = Package(
    name: "swift-multiplatform-platform",
    platforms: [.iOS(.v17), .tvOS(.v17), .macOS(.v14)],
    // A product per protected API: what an app links decides which usage texts Apple asks of it.
    products: ["SwiftMultiplatformPlatformBridge", "SwiftMultiplatformLocation", "SwiftMultiplatformBluetooth", "SwiftMultiplatformCapture"].map {
        .library(name: $0, targets: [$0])
    },
    dependencies: [library("swift-multiplatform")],
    targets: [
        // Launchers of other activities, permissions and the phone's services. The Kotlin half is in Android/.
        .target(name: "SwiftMultiplatformPlatformBridge", dependencies: [core("SwiftMultiplatformRuntime"), foundation, ui]),
        .target(name: "SwiftMultiplatformLocation", dependencies: ["SwiftMultiplatformPlatformBridge"]),
        .target(name: "SwiftMultiplatformBluetooth", dependencies: ["SwiftMultiplatformPlatformBridge"]),
        .target(name: "SwiftMultiplatformCapture", dependencies: ["SwiftMultiplatformPlatformBridge", core("SwiftMultiplatformRuntime")]),
        .testTarget(name: "SwiftMultiplatformPlatformBridgeTests", dependencies: ["SwiftMultiplatformPlatformBridge", core("SwiftMultiplatformRuntime")]),
        .testTarget(name: "SwiftMultiplatformLocationTests", dependencies: ["SwiftMultiplatformLocation"]),
        .testTarget(name: "SwiftMultiplatformBluetoothTests", dependencies: ["SwiftMultiplatformBluetooth"]),
        .testTarget(name: "SwiftMultiplatformCaptureTests", dependencies: ["SwiftMultiplatformCapture", core("SwiftMultiplatformRuntime")]),
    ],
    swiftLanguageModes: [.v5]
)
