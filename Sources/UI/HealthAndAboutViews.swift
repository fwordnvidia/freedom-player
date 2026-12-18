import AVFoundation
import AVKit
import SwiftUI
import UIKit

// MARK: - 首页/登录页所用的轻量品牌组件

/// 登录页（未连接服务器）上的三张核心能力卡。使用大白话解释产品定位。
struct WelcomeFeatureCard: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.opticalBlue)
                .frame(width: 30, height: 28)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(detail)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.white.opacity(0.075))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
    }
}

/// 首页与设置页顶部的遥控器可聚焦入口。
struct EngineHealthCapsuleButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Circle()
                    .fill(Theme.positive)
                    .frame(width: 8, height: 8)
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 15, weight: .semibold))
                Text(L10n.t("三引擎直通就绪 · 音画体检", "Three engines ready · A/V Check"))
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
        }
        .tvGlassButton()
        .buttonBorderShape(.capsule)
        .accessibilityLabel(L10n.t("打开本机音画链路与引擎状态自检", "Open local A/V pipeline and engine check"))
    }
}

// MARK: - 本机音画链路与引擎状态自检

struct AudioVideoHealthPanelView: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var closeFocused: Bool
    @State private var systemMatchEnabled: Bool?
    @State private var panelSupportsDV = false
    @State private var panelMode = PreferenceStorage.dolbyVisionPanelMode

    private var isLegacyA10X: Bool { DeviceHardware.isLegacyA10XAppleTV }
    private var machineId: String { DeviceHardware.machineIdentifier }

    private var deviceDisplayName: String {
        if machineId == "arm64" || machineId == "x86_64" {
            return L10n.t("Apple TV 模拟器", "Apple TV Simulator")
        }
        switch machineId {
        case "AppleTV6,2": return L10n.t("Apple TV 4K（第 1 代 · A10X）", "Apple TV 4K (1st gen · A10X)")
        case "AppleTV11,1": return L10n.t("Apple TV 4K（第 2 代 · A12）", "Apple TV 4K (2nd gen · A12)")
        case "AppleTV14,1": return L10n.t("Apple TV 4K（第 3 代 · A15）", "Apple TV 4K (3rd gen · A15)")
        default: return machineId
        }
    }

    private var videoStrategyText: String {
        if machineId == "arm64" || machineId == "x86_64" {
            return L10n.t(
                "模拟器环境：实际音画通路由真机芯片与面板能力决定，可按机型注入测试分流",
                "Simulator: actual A/V routing depends on real hardware and display capabilities; inject a model to test routing"
            )
        }
        if isLegacyA10X {
            return L10n.t(
                "默认：DV 8.1 硬件直通 + 7.1.4 全景声渲染（FEL 曲线折叠可按需开启）",
                "Default: DV 8.1 hardware passthrough + 7.1.4 Atmos rendering (FEL Curve Fold optional)"
            )
        }
        return L10n.t(
            "默认：FEL 曲线折叠 + 7.1.4 全景声渲染",
            "Default: FEL Curve Fold + 7.1.4 Atmos rendering"
        )
    }

    private var capabilities: String {
        let summary = AetherPlaybackController.builtInCapabilitiesSummary
        return summary.isEmpty ? L10n.t("基础内核（未检测到可选能力标记）", "Base engine (no optional capabilities detected)") : summary
    }

    private var panelModeTitle: String {
        panelMode == .forceEnabled
            ? L10n.t("恢复自动检测", "Use Auto Detect")
            : L10n.t("强制声明 DV 面板", "Force DV Panel")
    }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            AmbientBackdrop().ignoresSafeArea()

            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.t("本机音画链路与引擎状态自检", "Local A/V Pipeline & Engine Check"))
                            .font(.system(size: 42, weight: .bold))
                            .foregroundStyle(Theme.textPrimary)
                        Text(L10n.t("先看系统匹配，再看面板与音频链路，最后对照三引擎分工。", "Check system matching, then display/audio links, then the three-engine routing table."))
                            .font(.system(size: 18))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button(L10n.t("关闭", "Close")) { dismiss() }
                        .tvGlassButton()
                        .buttonBorderShape(.capsule)
                        .focused($closeFocused)
                }

                HStack(alignment: .top, spacing: 18) {
                    VStack(spacing: 14) {
                        hardwareCard
                        systemMatchCard
                        panelAndAudioCard
                    }
                    .frame(maxWidth: .infinity)

                    engineRoutingCard
                        .frame(width: 620)
                }
            }
            .padding(.horizontal, 56)
            .padding(.vertical, 44)
        }
        .onAppear {
            refreshReadings()
            closeFocused = true
        }
    }

    private var hardwareCard: some View {
        healthCard(L10n.t("本机硬件档位", "Device Capability"), icon: "cpu") {
            Text("\(deviceDisplayName) · \(machineId)")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
            Text(videoStrategyText)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var systemMatchCard: some View {
        healthCard(L10n.t("tvOS 系统匹配开关", "tvOS Content Matching"), icon: "display") {
            if let enabled = systemMatchEnabled {
                if enabled {
                    Label(
                        L10n.t("动态范围与帧率匹配：已开启（电视可自动切换杜比视界 / 24Hz 电影帧率）",
                               "Dynamic Range & Frame Rate Matching: On (TV can switch to Dolby Vision / 24Hz)"),
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.positive)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(
                            L10n.t("动态范围匹配未开启 → 请前往 tvOS「设置 - 视频和音频 - 匹配内容」开启“匹配动态范围”与“匹配帧速率”",
                                   "Content matching is off → Go to tvOS Settings > Video and Audio > Match Content and enable Match Dynamic Range and Match Frame Rate"),
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.orange)
                        Text(L10n.t("日常桌面建议设为 4K SDR，播放时再由系统自动切换。", "Tip: keep the Apple TV home screen at 4K SDR; let the player trigger switching."))
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            } else {
                Text(L10n.t("正在读取系统显示匹配状态…", "Reading content-matching status…"))
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private var panelAndAudioCard: some View {
        healthCard(L10n.t("显示面板与音频链路", "Display & Audio Chain"), icon: "speaker.wave.2") {
            HStack(alignment: .center, spacing: 12) {
                Label(
                    panelSupportsDV
                        ? L10n.t("HDMI 链路：检测到杜比视界能力", "HDMI link: Dolby Vision capability detected")
                        : L10n.t("HDMI 链路：暂未检测到杜比视界能力（或回音壁握手尚未完成）",
                                 "HDMI link: no Dolby Vision capability detected yet (or soundbar handshake pending)"),
                    systemImage: panelSupportsDV ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(panelSupportsDV ? Theme.positive : .orange)
                Spacer(minLength: 8)
                Button(panelModeTitle) {
                    let next: DolbyVisionPanelMode = panelMode == .forceEnabled ? .auto : .forceEnabled
                    PreferenceStorage.dolbyVisionPanelMode = next
                    panelMode = next
                }
                .tvGlassButton()
                .buttonBorderShape(.capsule)
            }
            Text("\(L10n.t("当前面板声明策略", "Current panel declaration"))：\(panelMode.title)")
                .font(.system(size: 15))
                .foregroundStyle(Theme.textSecondary)
            Text(L10n.t("空间音频与视频模块：", "Spatial audio / video modules: ") + capabilities)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var engineRoutingCard: some View {
        healthCard(L10n.t("三引擎分工速查", "Three-Engine Routing"), icon: "arrow.triangle.branch") {
            engineRow(
                "AetherEngine",
                icon: "sparkles.tv",
                detail: L10n.t("4K DoVi P7、TrueHD Atmos / DTS:X、高码率原盘与字体复杂字幕", "4K DoVi P7, TrueHD Atmos / DTS:X, high-bitrate remuxes and styled subtitles")
            )
            Divider().overlay(Color.white.opacity(0.08))
            engineRow(
                "MPVKit (libass)",
                icon: "captions.bubble",
                detail: L10n.t("重度 ASS/SSA 特效番剧、多格式兼容与起播容灾", "Heavy ASS/SSA effects, broad format compatibility and fallback")
            )
            Divider().overlay(Color.white.opacity(0.08))
            engineRow(
                "AVPlayer",
                icon: "play.rectangle",
                detail: L10n.t("日常 H.264/HEVC MP4、HLS 与系统兼容流", "Everyday H.264/HEVC MP4, HLS and system-compatible streams")
            )
            Text(L10n.t("自动模式按片源、音轨与字幕能力分流，可在设置中强制指定引擎。", "Auto mode routes by source, audio and subtitle needs; override it in Settings."))
                .font(.system(size: 14))
                .foregroundStyle(Theme.textTertiary)
                .padding(.top, 4)
        }
    }

    private func healthCard<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Theme.opticalBlue)
            content()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tvGlassSurface(corner: 24)
    }

    private func engineRow(_ name: String, icon: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.opticalBlue)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                Text(detail)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func refreshReadings() {
        panelMode = PreferenceStorage.dolbyVisionPanelMode
        #if os(tvOS)
        panelSupportsDV = AVPlayer.availableHDRModes.contains(.dolbyVision)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let window = activeScene?.windows.first(where: { $0.isKeyWindow }) ?? activeScene?.windows.first
        systemMatchEnabled = window?.avDisplayManager.isDisplayCriteriaMatchingEnabled
        #endif
    }
}

// MARK: - 关于与开源致谢

struct AboutOpenSourceView: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var closeFocused: Bool

    private struct Credit: Identifiable {
        let id = UUID()
        let name: String
        let version: String
        let author: String
        let license: String
        let purpose: String
        let url: String
    }

    private let credits: [Credit] = [
        Credit(name: "AetherEngine", version: "7.83.1", author: "Vincent Herbst",
               license: "LGPL-3.0 with Apple Store / DRM Exception",
               purpose: "tvOS 播放内核：杜比视界 Profile 7、FEL 曲线折叠、TrueHD / DTS:X 空间音频与原生 SMB。",
               url: "https://github.com/superuser404notfound/AetherEngine"),
        Credit(name: "FFmpegBuild", version: "4.1.4", author: "FFmpeg contributors · Vincent Herbst packaging",
               license: "LGPL-2.1-or-later",
               purpose: "FFmpeg 解复用 / 解码动态库与 tvOS 构建补丁。",
               url: "https://github.com/superuser404notfound/FFmpegBuild"),
        Credit(name: "LibTrueHD", version: "3.2.1", author: "truehdd contributors · Vincent Herbst packaging",
               license: "MIT + Apache-2.0 NOTICE",
               purpose: "TrueHD / Dolby Atmos 解码与对象音频元数据解析。",
               url: "https://github.com/superuser404notfound/LibTrueHD"),
        Credit(name: "LibDovi", version: "2.2.0", author: "quietvoid / dovi_tool · Vincent Herbst packaging",
               license: "MIT（上游 MIT / Apache-2.0）",
               purpose: "Dolby Vision RPU 解析、Profile 7 转换与重写。",
               url: "https://github.com/superuser404notfound/LibDovi"),
        Credit(name: "MPVKit", version: "1.1.0-n9.0.2 · MPVKit-GPL", author: "MPVKit contributors",
               license: "GPL-3.0",
               purpose: "libmpv / libass / FFmpeg 等复杂 ASS/SSA 字幕与兼容播放管线。",
               url: "https://github.com/mpvkit/MPVKit"),
        Credit(name: "SMBClient", version: "0.3.1", author: "Kishikawa Katsumi",
               license: "MIT",
               purpose: "纯 Swift SMB2 / SMB3 客户端与共享目录浏览。",
               url: "https://github.com/kishikawakatsumi/SMBClient"),
        Credit(name: "Jellyfin & Swiftfin", version: "协议与交互参考", author: "Jellyfin contributors",
               license: "GPL-2.0 / MPL-2.0",
               purpose: "媒体服务器 API 规范、Jellyfin 12.4 行为与交互设计启发。",
               url: "https://jellyfin.org"),
        Credit(name: "BlurHash", version: "规范实现", author: "Wolt",
               license: "MIT",
               purpose: "Jellyfin 图片占位所用的模糊哈希解码算法。",
               url: "https://github.com/woltapp/blurhash")
    ]

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            AmbientBackdrop().ignoresSafeArea()

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L10n.t("关于与开源致谢", "About & Open-Source Notices"))
                            .font(.system(size: 42, weight: .bold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("Freedom Player · \(L10n.t("版本", "Version")) \(SettingsView.versionText) · GPL-3.0")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Theme.opticalBlue)
                        Text("https://github.com/fwordnvidia/freedom-player")
                            .font(.system(size: 15, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button(L10n.t("关闭", "Close")) { dismiss() }
                        .tvGlassButton()
                        .buttonBorderShape(.capsule)
                        .focused($closeFocused)
                }

                Text(L10n.t("Freedom Player 站在众多优秀开源项目的肩膀上整合打磨而成。以下为实际链接或参考的上游项目；完整版权声明、许可证文本与源码获取指引见仓库根目录的 THIRD_PARTY_NOTICES.md 与 LICENSE。",
                            "Freedom Player builds on the shoulders of many open-source projects. Below are the upstream projects actually linked or referenced; see THIRD_PARTY_NOTICES.md and LICENSE in the repository for full notices, license texts and source instructions."))
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 8) {
                    ForEach(credits) { credit in
                        HStack(alignment: .top, spacing: 14) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(credit.name) \(credit.version)")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(Theme.textPrimary)
                                Text(credit.author)
                                    .font(.system(size: 14))
                                    .foregroundStyle(Theme.opticalBlue)
                                Text(credit.purpose)
                                    .font(.system(size: 14))
                                    .foregroundStyle(Theme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(credit.license)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.textPrimary.opacity(0.86))
                                Text(credit.url)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Theme.textTertiary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.white.opacity(0.055))
                        )
                    }
                }

                Text(L10n.t("本应用整体按 GNU GPL v3.0 发布；各上游组件仍遵循各自许可证。Dolby、Dolby Atmos 与 Dolby TrueHD 是 Dolby Laboratories 的商标。",
                            "This application is distributed under GNU GPL v3.0; upstream components retain their own licenses. Dolby, Dolby Atmos and Dolby TrueHD are trademarks of Dolby Laboratories."))
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 56)
            .padding(.vertical, 36)
        }
        .onAppear { closeFocused = true }
    }
}
