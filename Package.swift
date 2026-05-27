// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "RemoteBlack",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "RemoteBlack", targets: ["RemoteBlack"])
    ],
    targets: [
        .systemLibrary(
            name: "CDDCBridge",
            path: "Sources/CDDCBridge"
        ),
        .target(
            name: "RemoteBlackCore",
            path: "Sources/RemoteBlackCore"
        ),
        .executableTarget(
            name: "RemoteBlack",
            dependencies: ["CDDCBridge", "RemoteBlackCore"],
            path: "Sources/RemoteBlack",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("AppKit"),
                // DisplayServices is a private framework — link via -F search
                // path. Provides brightness control for built-in/Apple panels.
                .unsafeFlags([
                    "-F", "/System/Library/PrivateFrameworks",
                    "-framework", "DisplayServices"
                ])
            ]
        ),
        .testTarget(
            name: "RemoteBlackCoreTests",
            dependencies: ["RemoteBlackCore"],
            path: "Tests/RemoteBlackCoreTests"
        )
    ]
)
