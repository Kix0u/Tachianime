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
        .package(url: "https://github.com/mpvkit/MPVKit.git", exact: "1.1.1"),
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.28.0"),
        .package(url: "https://github.com/tid-kijyun/Kanna.git", from: "6.0.0"),
        // Alamofire 5.11+ manifests require swift-tools-version 6.4; 5.10.2 matches the CI toolchain.
        .package(url: "https://github.com/Alamofire/Alamofire.git", exact: "5.10.2"),
        .package(url: "https://github.com/krzyzanowskim/CryptoSwift.git", from: "1.8.0"),
        .package(url: "https://github.com/jathu/UIImageColors.git", from: "2.0.0"),
        .package(url: "https://github.com/kishikawakatsumi/KeychainAccess.git", from: "4.2.0")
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
                .product(name: "MPVKit", package: "MPVKit"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
                .product(name: "Kanna", package: "Kanna"),
                .product(name: "Alamofire", package: "Alamofire"),
                .product(name: "CryptoSwift", package: "CryptoSwift"),
                .product(name: "UIImageColors", package: "UIImageColors"),
                .product(name: "KeychainAccess", package: "KeychainAccess")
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
