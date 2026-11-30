// swift-tools-version: 6.0
import PackageDescription
import Foundation

// A core-only development build can omit the frontend; distributable packaging cannot.
let desktopResources: [Resource] = [.copy("Resources/Terminal")] + (FileManager.default.fileExists(atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Sources/WorkbenchDesktop/Resources/Workbench/index.html").path) ? [.copy("Resources/Workbench")] : [])

let package = Package(
    name: "FDEWorkbenchCore",
    platforms: [.macOS(.v15)],
    products: [.library(name: "WorkbenchCore", targets: ["WorkbenchCore"]), .library(name: "WorkbenchAPI", targets: ["WorkbenchAPI"]), .executable(name: "fde-agent", targets: ["WorkbenchAgent"]), .executable(name: "FDEWorkbench", targets: ["WorkbenchDesktop"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-openapi-generator", exact: "1.14.4"),
        .package(url: "https://github.com/apple/swift-openapi-runtime", exact: "1.13.4"),
        .package(url: "https://github.com/apple/swift-openapi-urlsession", exact: "1.4.0")
    ],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "CWorkbench"),
        .executableTarget(name: "WorkbenchAgent", dependencies: ["WorkbenchCore"]),
        .executableTarget(name: "WorkbenchDesktop", dependencies: ["WorkbenchCore"], resources: desktopResources),
        .target(name: "WorkbenchAPI", dependencies: [
            .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
            .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession")
        ], plugins: [.plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator")]),
        .target(name: "WorkbenchCore", dependencies: ["CSQLite", "CWorkbench"], linkerSettings: [
            .linkedFramework("Security"), .linkedFramework("ScreenCaptureKit"),
            .linkedFramework("AVFoundation"), .linkedFramework("CoreServices")
        ]),
        .testTarget(name: "WorkbenchCoreTests", dependencies: ["WorkbenchCore", "WorkbenchAPI"])
    ],
    // Apple's capture/XPC delegates use Objective-C callback concurrency. Ownership is
    // explicit (actors or private serial queues); strict Swift 6 migration is separate.
    swiftLanguageModes: [.v5]
)
