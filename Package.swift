// swift-tools-version:5.9
import PackageDescription

// 逻辑层的 SwiftPM 包 —— 目的是让 CI / Linux 能 `swift build` + `swift test`。
//
// 只有纯 Foundation 的文件进包：
//   ✅ Models / JellyfinEndpoints / PlaybackSession / QuickConnect
//   ❌ JellyfinClient（Combine 在 Linux 上不存在）
//   ❌ PlaybackEngine（AVFoundation / tvOS 独占）
//   ❌ SubtitleParser（CGFloat/核心图形类型在 Linux 上不完整）
//
// 这四个文件的完整断言仍然在 scripts/linux-check.sh（195 条，不依赖 XCTest）；
// 这里再放一套 ~40 条的 XCTest，是为了给 GitHub Actions 一个标准入口。
let package = Package(
    name: "TVPlayer",
    platforms: [.tvOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "TVPlayerCore", targets: ["TVPlayerCore"])
    ],
    targets: [
        .target(
            name: "TVPlayerCore",
            path: "Sources/Core",
            exclude: [
                "JellyfinClient.swift",
                "PlaybackEngine.swift",
                "MPVMetalSurface.swift",
                "MPVPlaybackController.swift",
                "AetherPlaybackController.swift",
                "SMBDirectoryClient.swift",
                "WebDAVClient.swift",
                "TMDBClient.swift",
                "ImageStore.swift"
            ]
        ),
        .testTarget(
            name: "TVPlayerCoreTests",
            dependencies: ["TVPlayerCore"],
            path: "Tests/CoreTests"
        )
    ]
)
