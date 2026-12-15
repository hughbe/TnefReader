// swift-tools-version:5.9

import PackageDescription

let package = Package(
    name: "TnefReader",
    products: [
        .library(
            name: "TnefReader",
            targets: ["TnefReader"]),
    ],
    dependencies: [
        .package(path: "../CodePages"),
        .package(url: "https://github.com/hughbe/DataStream", from: "2.1.3"),
        .package(url: "https://github.com/hughbe/WindowsDataTypes", from: "1.2.0"),
        .package(url: "https://github.com/hughbe/SwiftMAPI", from: "2.5.1"),
    ],
    targets: [
        .target(
            name: "TnefReader",
            dependencies: [
                "CodePages",
                "DataStream",
                "WindowsDataTypes",
                .product(name: "MAPI", package: "SwiftMAPI"),
            ]),
        .testTarget(
            name: "TnefReaderTests",
            dependencies: [
                "TnefReader",
                .product(name: "MAPI", package: "SwiftMAPI"),
            ],
            resources: [.copy("Samples")]),
    ]
)
