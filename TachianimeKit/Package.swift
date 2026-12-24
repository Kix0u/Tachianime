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
        // KSPlayer 2.3.4 builds from source with swift-tools-version 5.9 and embeds FFmpegKit
        // (FFmpeg + libass) for MKV/WebM, embedded ASS/SSA/SRT/VTT subtitles, multi-audio tracks,
        // Metal/VideoToolbox decoding and Picture-in-Picture. It replaces MPVKit, whose binary
        // target names collide with FFmpegKit in SwiftPM.
        .package(url: "https://github.com/kingslay/KSPlayer.git", exact: "2.3.4"),
        // SwiftyTorrent engine by XITRIX. The historical XITRIX/SwiftyTorrent repository is no
        // longer available; XITRIX/LibTorrentSMP is its SwiftPM binary distribution (TorrentKit /
        // SwiftyTorrent framework with the ios-arm64 device slice).
        .package(url: "https://github.com/XITRIX/LibTorrentSMP.git", revision: "563fa5cf351301282b7d4973ffb69bc937a4684e"),
        // LibTorrent.framework links @rpath/OpenSSL.framework/OpenSSL at launch, but LibTorrentSMP
        // does not ship OpenSSL. OpenSSL-Package provides the dynamic OpenSSL.framework (3.6.5,
        // iOS arm64 + simulator). Stay on 3.x: OpenSSL 4 removes deprecated APIs that LibTorrent
        // still imports (ERR_get_error, SHA256_Init, ...).
        .package(url: "https://github.com/krzyzanowskim/OpenSSL-Package.git", exact: "3.6.5000"),
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.28.0"),
        .package(url: "https://github.com/tid-kijyun/Kanna.git", from: "6.0.0"),
        // Alamofire 5.11+ manifests require swift-tools-version 6.4; 5.10.2 matches the CI toolchain.
        .package(url: "https://github.com/Alamofire/Alamofire.git", exact: "5.10.2"),
        .package(url: "https://github.com/krzyzanowskim/CryptoSwift.git", from: "1.8.0"),
        .package(url: "https://github.com/jathu/UIImageColors.git", from: "2.2.0"),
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
                .product(name: "KSPlayer", package: "KSPlayer"),
                .product(name: "LibTorrentSPM", package: "LibTorrentSMP"),
                .product(name: "OpenSSL", package: "OpenSSL-Package"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
                .product(name: "Kanna", package: "Kanna"),
                .product(name: "Alamofire", package: "Alamofire"),
                .product(name: "CryptoSwift", package: "CryptoSwift"),
                .product(name: "UIImageColors", package: "UIImageColors"),
                .product(name: "KeychainAccess", package: "KeychainAccess")
            ],
            path: "Sources/TachianimeKit",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("WebKit"),
                .linkedFramework("Security"),
                .linkedFramework("CoreImage")
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
