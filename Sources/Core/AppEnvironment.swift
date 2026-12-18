import Foundation

// MARK: - 运行环境开关
//
// 只有一个用途：让 CI（Codemagic 的 tvOS 模拟器）能在**没有 Jellyfin 服务器**的情况下
// 渲染出有内容的界面，用于截图验收。
//
// 触发方式：启动时设置环境变量 TVPLAYER_MOCK=1
//   xcrun simctl launch --terminate-running-process booted com.yourname.tvplayer
//   （设备族环境变量用 SIMCTL_CHILD_TVPLAYER_MOCK=1 注入）
//
// 明令禁止：这个开关不许出现在 Release 的默认路径里 —— 只能用环境变量开启，
// 不能写进 Info.plist，也不能根据编译配置自动打开。

enum AppEnvironment {
    static var mockMode: Bool {
        ProcessInfo.processInfo.environment["TVPLAYER_MOCK"] == "1"
    }

    /// 截图模式要渲染哪一屏：home（默认）/ detail / login / library / search / settings / player / sources
    static var mockScreen: String {
        ProcessInfo.processInfo.environment["TVPLAYER_MOCK_SCREEN"] ?? "home"
    }

    /// 自动化端到端真实解码测试专用（仅环境变量注入，不影响正常路径）
    static var testDirectURL: URL? {
        guard let raw = ProcessInfo.processInfo.environment["TVPLAYER_TEST_DIRECT_URL"],
              !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    /// 自动化端到端指定内核测试专用（auto / aether / mpv / avplayer）
    static var testBackendOverride: PlayerBackendPreference? {
        guard let raw = ProcessInfo.processInfo.environment["TVPLAYER_TEST_BACKEND"],
              !raw.isEmpty else { return nil }
        return PlayerBackendPreference(rawValue: raw)
    }

    #if DEBUG
    /// 仅 Debug 自动化联调使用：全部通过运行时环境变量注入，源码中不含任何默认地址或凭据。
    static var debugServerURL: String? {
        guard let raw = ProcessInfo.processInfo.environment["FP_DEBUG_SERVER_URL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    static var debugToken: String? {
        guard let raw = ProcessInfo.processInfo.environment["FP_DEBUG_TOKEN"],
              !raw.isEmpty else { return nil }
        return raw
    }

    static var debugUserId: String? {
        guard let raw = ProcessInfo.processInfo.environment["FP_DEBUG_USER_ID"],
              !raw.isEmpty else { return nil }
        return raw
    }

    static var debugAutoplayItemID: String? {
        guard let raw = ProcessInfo.processInfo.environment["FP_DEBUG_AUTOPLAY_ITEM_ID"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    static var debugStartSeconds: Double? {
        guard let raw = ProcessInfo.processInfo.environment["FP_DEBUG_START_SECONDS"],
              let value = Double(raw), value.isFinite, value >= 0 else { return nil }
        return value
    }

    /// 仅联调截图：保持播放器控件常显，便于抓取右上角动态范围徽章。
    static var debugKeepControls: Bool {
        ProcessInfo.processInfo.environment["FP_DEBUG_KEEP_CONTROLS"] == "1"
    }

    static var debugForceSubtitleCodec: String? {
        guard let raw = ProcessInfo.processInfo.environment["FP_DEBUG_FORCE_SUB_CODEC"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw.lowercased()
    }
    #endif

    /// 模拟器截图时用的图源。CI 有公网，用 picsum 占位图代替真实海报，
    /// 这样截图里能看到真实的图片比例、压暗渐变和文字对比度。
    ///
    /// 离屏渲染（macOS 虚拟机）走另一条路：那边 AsyncImage 在无窗口上下文里
    /// 等不到网络回调，所以给一个本地素材目录 `TVPLAYER_MOCK_IMG_DIR`，
    /// 直接从磁盘读 PNG —— 结果确定、渲染快、不依赖网络。
    static func mockImageURL(_ seed: String, width: Int, height: Int) -> URL? {
        if let dir = ProcessInfo.processInfo.environment["TVPLAYER_MOCK_IMG_DIR"], !dir.isEmpty {
            let base = URL(fileURLWithPath: dir)
            // hero 用单独一张；其余按 seed 稳定散列到 8 张里
            if seed.hasPrefix("hero-") {
                let f = base.appendingPathComponent("hero.png")
                if FileManager.default.fileExists(atPath: f.path) { return f }
            }
            let idx = seed.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff } % 8
            let f = base.appendingPathComponent("p\(idx).png")
            if FileManager.default.fileExists(atPath: f.path) { return f }
        }
        return URL(string: "https://picsum.photos/seed/\(seed)/\(width)/\(height)")
    }
}
