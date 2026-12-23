// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TachianimeKit",
    defaultLocalization: "fr",
    platforms: [
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "TachianimeKit",
            targets: ["TachianimeKit"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/kean/Nuke.git", from: "13.0.0"),
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.8.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19"),
        .package(url: "https://github.com/mpvkit/MPVKit.git", exact: "1.1.1")
    ],
    targets: [
        .target(
            name: "CDalvikVM",
            path: "Sources/CDalvikVM",
            publicHeadersPath: "include"
        ),
        .target(
            name: "TachianimeKit",
            dependencies: [
                "CDalvikVM",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Nuke", package: "Nuke"),
                .product(name: "NukeUI", package: "Nuke"),
                .product(name: "SwiftSoup", package: "SwiftSoup"),
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
                .product(name: "MPVKit", package: "MPVKit")
            ],
            path: "Sources/TachianimeKit",
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("WebKit"),
                .linkedFramework("JavaScriptCore"),
                .linkedFramework("Security"),
                .linkedFramework("CoreImage")
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
