import Foundation

/// 播放引擎偏好设置（可在设置页切换，默认智能推荐三引擎分流）
enum PlayerBackendPreference: String, Codable, CaseIterable, Identifiable {
    case auto
    case aether
    case mpv
    case avplayer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return L10n.t("智能推荐", "Smart Auto")
        case .aether: return "AetherEngine"
        case .mpv: return "MPVKit"
        case .avplayer: return L10n.t("系统 AVPlayer", "System AVPlayer")
        }
    }

    var detail: String {
        switch self {
        case .auto:
            return L10n.t(
                "音画规格优先：DoVi / TrueHD / DTS 走 AetherEngine（曲线折叠 + 天空声道 + 内置 ASS/PGS 渲染）；非 DoVi/无损轨的重度 ASS 动漫走 MPVKit（libass）",
                "Quality-first: DoVi / TrueHD / DTS route to AetherEngine (FEL curve folding, spatial audio, built-in ASS/PGS); heavy ASS anime without DoVi/lossless routes to MPVKit (libass)."
            )
        case .aether:
            return L10n.t(
                "统一由 AetherEngine 驱动：原生杜比视界直出、Profile 7 曲线折叠/双层合成与 TrueHD / DTS:X 天空声道",
                "Always use AetherEngine for native Dolby Vision, Profile 7 FEL curve-folding / dual-layer, and TrueHD / DTS:X spatial audio."
            )
        case .mpv:
            return L10n.t(
                "由 libmpv + FFmpeg + libass 本地硬解渲染，擅长重度 ASS 特效字幕与 SMB 直连",
                "Always use libmpv + FFmpeg + libass hardware decoding, ideal for styled ASS subtitles and direct playback."
            )
        case .avplayer:
            return L10n.t(
                "始终使用 tvOS 原生 AVPlayer，MKV 等容器将受限或回退服务端",
                "Always use Apple's native AVPlayer; MKV and lossless tracks will rely on server remux/transcode."
            )
        }
    }
}

/// 杜比视界 Profile 7（UHD 蓝光双层）解锁路径
enum DolbyVisionP7Mode: String, Codable, CaseIterable, Identifiable {
    /// 自动：Apple TV 4K 初代 (A10X) 默认走零解码开销的标准 P8.1 直通；A12+ / Mac 默认走曲线折叠
    case auto
    /// 标准 8.1 直通：仅重写 RPU Profile 7 -> 8.1，零解码开销，3 核 A10X 实机稳跑 1.0x
    case rpu81
    /// 路径 2：把 FEL 亮度残差按场景折叠进 Profile 8.1 RPU 曲线，交由 Apple 原生杜比视界管线硬解
    case curveFold
    /// 路径 1：Base + EL 双路 VideoToolbox 解码并在 GPU 上按 12-bit 精度实时合成（吃显存与带宽，实验性）
    case dualLayer

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try? container.decode(String.self)
        self = Self.fromStorage(raw)
    }

    static func fromStorage(_ raw: String?) -> DolbyVisionP7Mode {
        switch raw {
        case "auto": return .auto
        case "rpu81", "singleLayer": return .rpu81
        case "curveFold": return .curveFold
        case "dualLayer": return .dualLayer
        default: return .auto
        }
    }

    func resolved(isLegacyA10X: Bool) -> DolbyVisionP7Mode {
        switch self {
        case .auto:
            return isLegacyA10X ? .rpu81 : .curveFold
        case .rpu81, .curveFold, .dualLayer:
            return self
        }
    }

    var title: String {
        switch self {
        case .auto: return L10n.t("自动（推荐）", "Auto (Recommended)")
        case .rpu81: return L10n.t("标准 8.1 直通", "Standard P8.1 Passthrough")
        case .curveFold: return L10n.t("曲线折叠", "Curve Folding")
        case .dualLayer: return L10n.t("双层 12-bit 合成（实验）", "Dual-Layer 12-bit (Experimental)")
        }
    }

    var shortBadge: String {
        switch self {
        case .auto: return "Auto"
        case .rpu81: return "DV 8.1"
        case .curveFold: return L10n.t("曲线折叠", "Curve Fold")
        case .dualLayer: return L10n.t("双层12bit", "Dual 12-bit")
        }
    }

    var detail: String {
        switch self {
        case .auto:
            return L10n.t(
                "自动按设备算力选择：Apple TV 4K 初代 (A10X) 自动走低开销 P8.1 直通保证 1.0x 流畅；A12 及以上与 Mac 启用 FEL 曲线折叠",
                "Automatically selects by SoC capability: P8.1 passthrough on A10X Apple TV 4K for smooth 1.0x playback; FEL Curve Folding on A12+ and Mac."
            )
        case .rpu81:
            return L10n.t(
                "仅将 Profile 7 RPU 动态元数据重写为 Profile 8.1 直出，零视频软解/重编码开销（初代 A10X 强烈推荐）",
                "Rewrites Profile 7 RPU metadata to Profile 8.1 passthrough with zero video decode overhead (recommended for A10X)."
            )
        case .curveFold:
            return L10n.t(
                "路径 2（DolbyVisionFelCurves）：将 FEL 增强层亮度残差按场景折叠进 P8.1 曲线，走系统原生杜比视界管线（建议 A12+ 机型使用）",
                "Path 2 (DolbyVisionFelCurves): Folds FEL luma residuals per scene into Profile 8.1 RPU curves (recommended for A12+)."
            )
        case .dualLayer:
            return L10n.t(
                "路径 1（DualLayerDolbyVision）：同时硬解基础层与增强层并在 GPU 按 12-bit 合成完整画面；初代 Apple TV 4K（3 GB 内存）高码率原盘可能出现显存吃紧或掉帧。TV-Led 电视受 tvOS EDR 探针限制可能钳制动态范围，索尼等 TV-Led 电视推荐选“曲线折叠”或“自动”",
                "Path 1 (DualLayerDolbyVision): Decodes BL + EL concurrently and composes 12-bit output on GPU. May pressure memory on 3 GB Apple TV 4K with high-bitrate remuxes. On TV-Led displays the tvOS EDR probe can clamp dynamic-range reporting; Curve Folding or Auto is recommended for Sony and other TV-Led sets."
            )
        }
    }
}

/// TrueHD Atmos / DTS:X 空间音频渲染声道布局（输出 24-bit PCM / Dolby MAT）
enum SpatialAudioLayoutPreference: String, Codable, CaseIterable, Identifiable {
    case auto
    case off
    case layout512 = "5.1.2"
    case layout514 = "5.1.4"
    case layout712 = "7.1.2"
    case layout714 = "7.1.4"

    var id: String { rawValue }

    static func fromStorage(_ raw: String?) -> SpatialAudioLayoutPreference {
        guard let raw, let val = SpatialAudioLayoutPreference(rawValue: raw) else {
            return .auto
        }
        return val
    }

    func resolved(isLegacyA10X: Bool) -> SpatialAudioLayoutPreference {
        switch self {
        case .auto:
            // HEVC 硬件解码修复后，A10X 也能稳定承担 7.1.4 对象渲染；所有设备默认开启全景声。
            return .layout714
        case .off, .layout512, .layout514, .layout712, .layout714:
            return self
        }
    }

    var title: String {
        switch self {
        case .auto: return L10n.t("自动", "Auto")
        case .off: return L10n.t("关闭（兼容直通）", "Off (Compat)")
        case .layout512: return "5.1.2"
        case .layout514: return "5.1.4"
        case .layout712: return "7.1.2"
        case .layout714: return "7.1.4"
        }
    }
}

/// 杜比视界显示面板声明策略（缓解 tvOS + 回音壁串接下的 AVPlayer.availableHDRModes 握手滞后假阴性）
enum DolbyVisionPanelMode: String, Codable, CaseIterable, Identifiable {
    case auto
    case forceEnabled
    case disabled

    var id: String { rawValue }

    static func fromStorage(_ raw: String?) -> DolbyVisionPanelMode {
        guard let raw, let val = DolbyVisionPanelMode(rawValue: raw) else {
            return .auto
        }
        return val
    }

    var title: String {
        switch self {
        case .auto: return L10n.t("自动检测", "Auto Detect")
        case .forceEnabled: return L10n.t("强制声明 DV 面板", "Force DV Panel")
        case .disabled: return L10n.t("禁用 DV 声明", "Disable DV Panel")
        }
    }

    var detail: String {
        switch self {
        case .auto:
            return L10n.t(
                "跟随系统 AVPlayer.availableHDRModes 检测结果决定是否向 AetherEngine 声明杜比视界面板",
                "Follows AVPlayer.availableHDRModes when reporting Dolby Vision panel capability to AetherEngine."
            )
        case .forceEnabled:
            return L10n.t(
                "始终声明面板支持杜比视界，解决部分回音壁 / HDMI 串接下系统初次握手滞后导致始终退回 SDR 的问题",
                "Always declares Dolby Vision panel support to work around HDMI/soundbar handshake lag returning SDR on initial probe."
            )
        case .disabled:
            return L10n.t(
                "始终不向引擎声明杜比视界面板能力，强制按非 DV 显示器输出",
                "Disables Dolby Vision panel declaration so the engine treats the display as non-DV."
            )
        }
    }
}

/// 一次 Aether 会话实际采用的设置快照。播放中设置变更时据此触发无缝重载。
struct AetherPlaybackSettings: Equatable {
    let p7Mode: DolbyVisionP7Mode
    let spatialLayout: SpatialAudioLayoutPreference
    let panelMode: DolbyVisionPanelMode
}

/// 右上角 Aether 徽章后缀的纯函数，便于在 macOS XCTest 中断言状态组合。
enum AetherBadgeFormatter {
    /// 徽章只反映已经观察到的运行态，不按用户设置静态猜路径。
    static func suffix(p7Mode: DolbyVisionP7Mode,
                       sourceIsDolbyVision: Bool,
                       sourceDVProfile: Int?,
                       conversionToProfile81: Bool,
                       foldActive: Bool = false,
                       isSoftwareRoute: Bool = false,
                       isLoopbackRoute: Bool = false) -> String {
        guard sourceIsDolbyVision else { return "" }
        guard sourceDVProfile == 7 else { return "Dolby Vision" }

        if p7Mode == .curveFold, foldActive {
            return L10n.t("曲线折叠", "Curve Fold")
        }
        if conversionToProfile81 {
            return "DV 8.1"
        }
        if p7Mode == .dualLayer, isSoftwareRoute {
            return L10n.t("双层合成", "Dual-Layer")
        }
        if p7Mode == .rpu81, isLoopbackRoute {
            return "DV 8.1"
        }
        // 尚未拿到转换/路由结论时，只如实标注片源 Profile。
        return "DV P7"
    }

    /// FEL 双层软件合成在 TV-Led 面板上通常拿不到 EDR 读数：此时画面走 DV 隧道，但不能宣称 EDR 已激活。
    static func isDualLayerSoftwareEDRInactive(p7Mode: DolbyVisionP7Mode,
                                               sourceIsDolbyVision: Bool,
                                               sourceDVProfile: Int?,
                                               conversionToProfile81: Bool,
                                               isSoftwareRoute: Bool,
                                               isSDRVideoFormat: Bool) -> Bool {
        p7Mode == .dualLayer
            && sourceIsDolbyVision
            && sourceDVProfile == 7
            && !conversionToProfile81
            && isSoftwareRoute
            && isSDRVideoFormat
    }
}

/// 当前正在实际驱动播放画面的引擎
enum ActivePlaybackBackend: String, Equatable {
    case aether
    case mpv
    case avplayer

    var badgeLabel: String {
        switch self {
        case .aether: return "Aether"
        case .mpv: return "MPV"
        case .avplayer: return L10n.t("原生", "Native")
        }
    }
}

/// 统一的轨道描述（兼容 MPVKit 运行时动态探测轨与外挂轨）
struct EngineTrackItem: Identifiable, Equatable, Hashable {
    let id: Int
    let title: String
    let language: String?
    let codec: String?
    let channels: Int?
    let isDefault: Bool
    let isExternal: Bool
    let isSelected: Bool

    var readableTitle: String {
        var parts: [String] = []
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            parts.append(cleanTitle)
        } else if let lang = language, !lang.isEmpty {
            parts.append(lang)
        } else {
            parts.append(L10n.t("轨道 \(id)", "Track \(id)"))
        }
        if let codec, !codec.isEmpty {
            let up = codec.uppercased()
            if !cleanTitle.uppercased().contains(up) {
                parts.append(up)
            }
        }
        if let channels, channels > 0 {
            let chLabel = channels == 1 ? L10n.t("单声道", "Mono") : (channels == 2 ? L10n.t("立体声", "Stereo") : "\(channels)ch")
            if !cleanTitle.contains(chLabel) && !cleanTitle.contains("\(channels)") {
                parts.append(chLabel)
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// 单次起播前的双引擎决策结果
struct PlaybackStreamDecision: Equatable {
    let backend: ActivePlaybackBackend
    let preferStaticDirectStream: Bool
    let useEngineNativeSubtitles: Bool
    let reason: String
}

/// 双引擎分流决策器（纯 Foundation，可在 Linux 与 XCTest 验证）
enum PlaybackBackendPolicy {

    /// AVPlayer 原生无法直解或容易丢失特性的容器
    static let mpvContainers: Set<String> = [
        "mkv", "ts", "m2ts", "avi", "wmv", "flv", "mpg", "mpeg", "webm", "iso", "vob", "rmvb", "ogm"
    ]

    /// AVPlayer 不原生支持、需要软解或重封装转码的音频编码
    static let mpvOnlyAudioCodecs: Set<String> = [
        "dts", "dca", "truehd", "mlp", "vorbis", "wma", "wmav2", "pcm_bluray", "pcm_dvd"
    ]

    static func decide(preference: PlayerBackendPreference,
                       container: String?,
                       streams: [JFMediaStream],
                       selectedSubtitle: JFMediaStream?,
                       isDirectExternalURL: Bool = false,
                       directURLScheme: String? = nil,
                       hasAssDirectSubtitle: Bool = false,
                       hasDolbyVisionHint: Bool = false,
                       hasSpatialOrLosslessAudioHint: Bool = false,
                       mpvAvailable: Bool = true,
                       aetherAvailable: Bool = true) -> PlaybackStreamDecision {
        func fallbackToAVPlayer(_ reason: String, preferStatic: Bool = false) -> PlaybackStreamDecision {
            PlaybackStreamDecision(
                backend: .avplayer,
                preferStaticDirectStream: preferStatic,
                useEngineNativeSubtitles: false,
                reason: reason
            )
        }

        switch preference {
        case .aether:
            if aetherAvailable {
                return PlaybackStreamDecision(
                    backend: .aether,
                    preferStaticDirectStream: true,
                    useEngineNativeSubtitles: true,
                    reason: "用户偏好强制使用 AetherEngine"
                )
            }
            if mpvAvailable {
                return PlaybackStreamDecision(
                    backend: .mpv,
                    preferStaticDirectStream: true,
                    useEngineNativeSubtitles: true,
                    reason: "AetherEngine 不可用，回退至 MPVKit"
                )
            }
            return fallbackToAVPlayer("当前构建未包含 AetherEngine / MPVKit，回退 AVPlayer", preferStatic: isDirectExternalURL)

        case .mpv:
            if mpvAvailable {
                return PlaybackStreamDecision(
                    backend: .mpv,
                    preferStaticDirectStream: true,
                    useEngineNativeSubtitles: true,
                    reason: "用户偏好强制使用 MPVKit"
                )
            }
            if aetherAvailable {
                return PlaybackStreamDecision(
                    backend: .aether,
                    preferStaticDirectStream: true,
                    useEngineNativeSubtitles: true,
                    reason: "MPVKit 不可用，回退至 AetherEngine"
                )
            }
            return fallbackToAVPlayer("当前构建未包含 MPVKit，使用系统 AVPlayer", preferStatic: isDirectExternalURL)

        case .avplayer:
            return fallbackToAVPlayer(
                isDirectExternalURL ? "直链模式按用户偏好尝试 AVPlayer" : "用户偏好使用系统 AVPlayer",
                preferStatic: isDirectExternalURL
            )

        case .auto:
            break
        }

        guard mpvAvailable || aetherAvailable else {
            return fallbackToAVPlayer("当前构建未包含高级解码引擎，使用系统 AVPlayer", preferStatic: isDirectExternalURL)
        }

        let normScheme = (directURLScheme ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normContainer = (container ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let subCodec = (selectedSubtitle?.Codec ?? "").lowercased()
        let isAssSubtitle = hasAssDirectSubtitle || subCodec == "ass" || subCodec == "ssa"

        let hasDolbyVision = hasDolbyVisionHint || streams.contains { $0.isVideo && $0.isDolbyVision }
        let audioCodecs = streams.filter { $0.isAudio }.compactMap { $0.Codec?.lowercased() }
        let hasSpatialOrLosslessAudio = hasSpatialOrLosslessAudioHint || audioCodecs.contains { codec in
            mpvOnlyAudioCodecs.contains(codec) || codec.hasPrefix("dts")
        }

        // 1. 音画规格优先：杜比视界 / TrueHD Atmos / DTS:X 无损空间音频优先走 AetherEngine（内置 ASS/PGS 渲染）
        if aetherAvailable && (hasDolbyVision || hasSpatialOrLosslessAudio) {
            return PlaybackStreamDecision(
                backend: .aether,
                preferStaticDirectStream: true,
                useEngineNativeSubtitles: true,
                reason: hasDolbyVision
                    ? "杜比视界片源优先走 AetherEngine 原生直出 / Profile 7 解锁"
                    : "TrueHD / DTS 无损空间音轨优先走 AetherEngine 本地解码"
            )
        }

        // 2. 非杜比视界 / 无损空间音频的重度 ASS 特效（如动画），交给 MPVKit (libass) 完整渲染
        if isAssSubtitle && mpvAvailable {
            return PlaybackStreamDecision(
                backend: .mpv,
                preferStaticDirectStream: true,
                useEngineNativeSubtitles: true,
                reason: "ASS 特效字幕由 libass (MPVKit) 完整渲染"
            )
        }

        // 3. WebDAV / SMB / HTTP 直链默认走 AetherEngine（SMB 由 AetherEngineSMB 直读），不可用时回退 MPVKit
        if isDirectExternalURL {
            if aetherAvailable {
                return PlaybackStreamDecision(
                    backend: .aether,
                    preferStaticDirectStream: true,
                    useEngineNativeSubtitles: true,
                    reason: normScheme == "smb"
                        ? "SMB 共享走 AetherEngineSMB 原画直连"
                        : "WebDAV / 直链由 AetherEngine 本地直解"
                )
            }
            return PlaybackStreamDecision(
                backend: .mpv,
                preferStaticDirectStream: true,
                useEngineNativeSubtitles: true,
                reason: "WebDAV / SMB / 直链回退 MPVKit 本地直解"
            )
        }

        // 4. 位图字幕（PGS/DVB/DVD）与非原生容器（MKV/TS/M2TS）优先走 AetherEngine，其次 MPVKit
        if let sub = selectedSubtitle, SubtitlePlan.needsBurnIn(sub) {
            if aetherAvailable {
                return PlaybackStreamDecision(
                    backend: .aether,
                    preferStaticDirectStream: true,
                    useEngineNativeSubtitles: true,
                    reason: "位图字幕由 AetherEngine 本地图像叠加，免服务端烧录"
                )
            }
            return PlaybackStreamDecision(
                backend: .mpv,
                preferStaticDirectStream: true,
                useEngineNativeSubtitles: true,
                reason: "位图字幕由 MPVKit 本地直渲，免服务端烧录"
            )
        }

        if mpvContainers.contains(normContainer) {
            if aetherAvailable {
                return PlaybackStreamDecision(
                    backend: .aether,
                    preferStaticDirectStream: true,
                    useEngineNativeSubtitles: true,
                    reason: "容器 \(normContainer.uppercased()) 走 AetherEngine 原画直连免转码"
                )
            }
            return PlaybackStreamDecision(
                backend: .mpv,
                preferStaticDirectStream: true,
                useEngineNativeSubtitles: true,
                reason: "容器 \(normContainer.uppercased()) 走 MPVKit 原画直连免转码"
            )
        }

        // 5. 原生 MP4/MOV：优先 AetherEngine（无时回退 AVPlayer）
        let isNativeContainer = SourcePicker.nativeContainers.contains(normContainer)
        if isNativeContainer && hasDolbyVision {
            if aetherAvailable {
                return PlaybackStreamDecision(
                    backend: .aether,
                    preferStaticDirectStream: true,
                    useEngineNativeSubtitles: true,
                    reason: "原生 MP4/MOV 杜比视界由 AetherEngine 直出"
                )
            }
            return fallbackToAVPlayer("原生 MP4/MOV 杜比视界直出交给系统 AVPlayer", preferStatic: true)
        }

        // 6. 兜底
        if aetherAvailable {
            return PlaybackStreamDecision(
                backend: .aether,
                preferStaticDirectStream: true,
                useEngineNativeSubtitles: true,
                reason: "默认由 AetherEngine 原画直连播放"
            )
        }

        if mpvAvailable {
            return PlaybackStreamDecision(
                backend: .mpv,
                preferStaticDirectStream: true,
                useEngineNativeSubtitles: true,
                reason: "默认由 MPVKit 原画直连播放"
            )
        }

        return fallbackToAVPlayer("回退系统 AVPlayer", preferStatic: isDirectExternalURL)
    }
}
