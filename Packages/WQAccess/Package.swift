// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WQAccess",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "WQAccess",
            targets: ["WQAccess"]
        ),
    ],
    targets: [
        .target(
            name: "WQAccess",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-Wno-unused-function", "-Wno-deprecated-declarations"]),
            ]
        ),
        .testTarget(
            name: "WQAccessTests",
            dependencies: ["WQAccess"]
        ),
    ]
)
