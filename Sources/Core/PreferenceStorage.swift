import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// 设备硬件型号与算力档位检测（用于在 3 核 A10X 初代 Apple TV 4K 上自动规避软件重渲染过载）
enum DeviceHardware {
    /// 真机型号标识符。Debug 构建允许用 `FP_SIMULATE_MACHINE=AppleTV6,2` 覆盖，
    /// 从而在模拟器上完整执行初代 Apple TV 4K 的低算力分流路径。
    static func machineIdentifier(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        #if DEBUG
        if let simulated = environment["FP_SIMULATE_MACHINE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !simulated.isEmpty {
            return simulated
        }
        #endif
        #if canImport(Darwin)
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        guard size > 0 else { return "unknown" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.machine", &buf, &size, nil, 0)
        return String(cString: buf)
        #else
        return "unknown"
        #endif
    }

    static var machineIdentifier: String { machineIdentifier() }

    static func isLegacyA10XAppleTV(machine: String = machineIdentifier,
                                     processorCount: Int = ProcessInfo.processInfo.activeProcessorCount) -> Bool {
        if machine == "AppleTV6,2" { return true }
        if machine.hasPrefix("AppleTV"), processorCount <= 3 { return true }
        return false
    }

    static var isLegacyA10XAppleTV: Bool {
        isLegacyA10XAppleTV()
    }
}

/// 音轨/字幕偏好的落盘。
///
/// 为什么不用 `@AppStorage`：key 是动态的（按 SeriesId 拼），
/// 而 `@AppStorage` 的 key 必须是编译期常量。
///
/// 为什么存在本地而不是服务器：Jellyfin 有 `DisplayPreferences` 接口，
/// 但实测（12.4）它按 Client 串存一份 JSON blob，改一次要整块回写，
/// 而且换客户端就丢 —— 对一台自用电视盒子来说，本地 UserDefaults 更省事。
enum PreferenceStorage {

    static var defaults: UserDefaults { .standard }

    static func raw(forKey key: String) -> String? {
        defaults.string(forKey: key)
    }

    static func set(_ raw: String?, forKey key: String) {
        if let raw, !raw.isEmpty {
            defaults.set(raw, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    // MARK: - 音轨

    // MARK: - 本地续播位
    //
    // 服务器侧靠 `Sessions/Playing/Stopped` 的 PositionTicks 记进度，
    // 但这条上报只要失败一次、或 playSessionId 已被服务端回收，进度就丢了 ——
    // 用户看到的就是"退出后再进来又是从头"。
    // 本地再存一份，取两者较大值：这是唯一不依赖网络时序的保证。
    static func rememberResume(_ itemId: String, seconds: Double) {
        guard itemId.isEmpty == false, seconds.isFinite, seconds > 5 else { return }
        var d = (defaults.dictionary(forKey: "resume.local") as? [String: Double]) ?? [:]
        d[itemId] = seconds
        defaults.set(d, forKey: "resume.local")
    }

    static func resumeSeconds(_ itemId: String) -> Double {
        let d = (defaults.dictionary(forKey: "resume.local") as? [String: Double]) ?? [:]
        return d[itemId] ?? 0
    }

    static func audioPreference(scope: String) -> TrackPreference? {
        TrackPreferenceCodec.decode(raw(forKey: TrackPreferenceKey.audio(scope: scope)))
    }

    static func rememberAudio(_ pref: TrackPreference, scope: String) {
        set(TrackPreferenceCodec.encode(pref), forKey: TrackPreferenceKey.audio(scope: scope))
    }

    /// 从候选里挑出该用的那条音轨（没存过 / 存了但匹配不上 → nil）
    static func resolveAudio(scope: String, candidates: [TrackDescriptor]) -> TrackDescriptor? {
        TrackPreferenceCodec.resolve(raw: raw(forKey: TrackPreferenceKey.audio(scope: scope)),
                                     candidates: candidates)
    }

    // MARK: - 字幕

    static func subtitlePreference(scope: String) -> TrackPreference? {
        TrackPreferenceCodec.decode(raw(forKey: TrackPreferenceKey.subtitle(scope: scope)))
    }

    static func rememberSubtitle(_ pref: TrackPreference, scope: String) {
        set(TrackPreferenceCodec.encode(pref), forKey: TrackPreferenceKey.subtitle(scope: scope))
    }

    /// 用户关掉字幕时不必 erase —— 存 `disabled:true`，
    /// 这样下次还能知道"他确实不要字幕"，而不是"没设置过"。
    static func rememberSubtitleOff(scope: String) {
        rememberSubtitle(.disabledPreference, scope: scope)
    }

    static func resolveSubtitle(scope: String, candidates: [TrackDescriptor]) -> TrackDescriptor? {
        TrackPreferenceCodec.resolve(raw: raw(forKey: TrackPreferenceKey.subtitle(scope: scope)),
                                     candidates: candidates)
    }

    /// 字幕被用户明确关掉过（且没再打开）
    static func subtitlesDisabled(scope: String) -> Bool {
        subtitlePreference(scope: scope)?.disabled == true
    }

    /// 清掉所有记住的音轨/字幕（设置页的「恢复默认」）。
    /// 只删我们自己的前缀，不碰别的设置。
    static func clearAllTrackPreferences() {
        let d = defaults
        for key in d.dictionaryRepresentation().keys
        where key.hasPrefix(TrackPreferenceKey.audioPrefix)
            || key.hasPrefix(TrackPreferenceKey.subtitlePrefix) {
            d.removeObject(forKey: key)
        }
    }

    // MARK: - 播放设置

    static var playbackRate: Float {
        get {
            let v = defaults.float(forKey: TrackPreferenceKey.speed)
            return v > 0 ? v : 1.0
        }
        set { defaults.set(newValue, forKey: TrackPreferenceKey.speed) }
    }

    /// 自动连播，默认开 —— 追剧时没人想每集手动点。
    static var autoNextEpisode: Bool {
        get {
            if defaults.object(forKey: TrackPreferenceKey.autoNext) == nil { return true }
            return defaults.bool(forKey: TrackPreferenceKey.autoNext)
        }
        set { defaults.set(newValue, forKey: TrackPreferenceKey.autoNext) }
    }

    // MARK: - 多引擎与杜比视界 / 空间音频设置

    static let backendKey = "player.backend"
    static let mpvHwdecKey = "player.mpv.hwdec"
    static let mpvHDRKey = "player.mpv.hdr"
    static let dvP7ModeKey = "player.aether.dvP7Mode.v2"
    static let spatialAudioLayoutKey = "player.aether.spatialLayout.v2"
    static let dvPanelModeKey = "player.aether.dvPanelMode"

    static var playerBackendPreference: PlayerBackendPreference {
        get {
            guard let raw = defaults.string(forKey: backendKey),
                  let val = PlayerBackendPreference(rawValue: raw) else {
                return .auto
            }
            return val
        }
        set { defaults.set(newValue.rawValue, forKey: backendKey) }
    }

    static var dolbyVisionP7Mode: DolbyVisionP7Mode {
        get {
            DolbyVisionP7Mode.fromStorage(defaults.string(forKey: dvP7ModeKey))
        }
        set { defaults.set(newValue.rawValue, forKey: dvP7ModeKey) }
    }

    static var spatialAudioLayout: SpatialAudioLayoutPreference {
        get {
            SpatialAudioLayoutPreference.fromStorage(defaults.string(forKey: spatialAudioLayoutKey))
        }
        set { defaults.set(newValue.rawValue, forKey: spatialAudioLayoutKey) }
    }

    static var dolbyVisionPanelMode: DolbyVisionPanelMode {
        get {
            DolbyVisionPanelMode.fromStorage(defaults.string(forKey: dvPanelModeKey))
        }
        set { defaults.set(newValue.rawValue, forKey: dvPanelModeKey) }
    }

    static var mpvHardwareDecode: Bool {
        get {
            if defaults.object(forKey: mpvHwdecKey) == nil { return true }
            return defaults.bool(forKey: mpvHwdecKey)
        }
        set { defaults.set(newValue, forKey: mpvHwdecKey) }
    }

    static var mpvHDRPassthrough: Bool {
        get {
            if defaults.object(forKey: mpvHDRKey) == nil { return true }
            return defaults.bool(forKey: mpvHDRKey)
        }
        set { defaults.set(newValue, forKey: mpvHDRKey) }
    }
}

/// 播放速度档位。0.5× 用来听台词、2× 用来赶剧情，中间三档是常用盘。
enum PlaybackSpeed {
    static let options: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    static func label(_ rate: Float) -> String {
        if abs(rate - 1.0) < 0.001 { return L10n.t("正常", "Normal") }
        // 去掉尾部的零：2.00 → 2、1.50 → 1.5，而不是 2.0/1.5 混着来
        var s = String(format: "%.2f", rate)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s + "×"
    }

    /// 循环切下一档（遥控器上"快进到下一个速度"的手感）
    static func next(after current: Float, forward: Bool = true) -> Float {
        let sorted = options
        guard let i = sorted.firstIndex(where: { abs($0 - current) < 0.001 }) else {
            return forward ? sorted.last! : sorted.first!
        }
        let j = forward ? min(i + 1, sorted.count - 1) : max(i - 1, 0)
        return sorted[j]
    }
}
