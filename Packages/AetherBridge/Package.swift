// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "AetherBridge",
    platforms: [
        .tvOS(.v18),
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "AetherBridge",
            targets: ["AetherBridge"]
        ),
    ],
    dependencies: [
        .package(
            url: "https://github.com/superuser404notfound/AetherEngine",
            exact: "7.83.1",
            traits: [
                "TrueHDObjectAudio",
                "DTSXObjectAudio",
                "DualLayerDolbyVision",
                "DolbyVisionFelCurves",
            ]
        ),
        .package(
            url: "https://github.com/kishikawakatsumi/SMBClient",
            exact: "0.3.1"
        ),
    ],
    targets: [
        .target(
            name: "AetherBridge",
            dependencies: [
                .product(name: "AetherEngine", package: "AetherEngine"),
                .product(name: "AetherEngineSMB", package: "AetherEngine"),
                .product(name: "SMBClient", package: "SMBClient"),
            ]
        ),
    ]
)
