// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CarrierSwitchCore",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "CarrierSwitchCore",
            targets: ["CarrierSwitchCore"]
        )
    ],
    dependencies: [
        .package(path: "../WQAccess")
    ],
    targets: [
        .target(
            name: "CarrierTelephony",
            publicHeadersPath: "include"
        ),
        .target(
            name: "CarrierSwitchCore",
            dependencies: [
                "CarrierTelephony",
                .product(name: "WQAccess", package: "WQAccess"),
            ],
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "CarrierSwitchCoreTests",
            dependencies: [
                "CarrierSwitchCore",
                "CarrierTelephony",
                .product(name: "WQAccess", package: "WQAccess"),
            ]
        ),
    ]
)
