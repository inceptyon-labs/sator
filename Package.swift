// swift-tools-version: 6.2

import PackageDescription

// Release builds set SATOR_LICENSING=1 (Scripts/release/build.sh), and need a license to apply.
// Any other build is unlocked.
let licensing: [SwiftSetting] = Context.environment["SATOR_LICENSING"] == "1" ? [.define("SATOR_LICENSING")] : []

// idevice's C FFI as a static library; built by Scripts/build-idevice.sh. It isn't in the repository,
// and SwiftPM won't resolve packages without it, so Dependabot, which only does that, gets an empty target.
let device: Target = Context.environment["DEPENDABOT"] == "true"
    ? .target(name: "CIDevice", path: "Scripts/idevice", sources: [])
    : .binaryTarget(name: "CIDevice", path: "Vendor/CIDevice.xcframework")

let package = Package(
    name: "Sator",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "Sator", targets: ["Sator"]),
        .executable(name: "sator-mcp", targets: ["sator-mcp"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.1")
    ],
    targets: [
        device,
        .target(
            name: "IDeviceKit",
            dependencies: ["CIDevice"],
            linkerSettings: [
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Security"),
                .linkedFramework("SystemConfiguration")
            ]
        ),
        .target(
            name: "LayoutEngine"
        ),
        .target(
            name: "DeviceService",
            dependencies: ["IDeviceKit", "LayoutEngine"]
        ),
        .target(
            name: "Store",
            dependencies: ["LayoutEngine"]
        ),
        .executableTarget(
            name: "Sator",
            dependencies: [
                "DeviceService",
                "LayoutEngine",
                "Store",
                .product(name: "Sparkle", package: "Sparkle")
            ],
            swiftSettings: licensing
        ),
        // The MCP server AI clients start; it relays to the app. Shipped in Sator.app/Contents/MacOS.
        .executableTarget(
            name: "sator-mcp"
        ),
        .testTarget(
            name: "IDeviceKitTests",
            dependencies: ["IDeviceKit", "CIDevice"]
        ),
        .testTarget(
            name: "DeviceServiceTests",
            dependencies: ["DeviceService", "IDeviceKit"]
        ),
        .testTarget(
            name: "SatorTests",
            dependencies: ["Sator", "DeviceService", "LayoutEngine", "Store"]
        ),
        .testTarget(
            name: "StoreTests",
            dependencies: ["Store", "LayoutEngine"]
        ),
        .testTarget(
            name: "LayoutEngineTests",
            dependencies: ["LayoutEngine"],
            resources: [.copy("Fixtures")]
        )
    ]
)
