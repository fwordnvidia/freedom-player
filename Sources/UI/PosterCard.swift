import SwiftUI
import UIKit

// MARK: - 海报卡

struct PosterCard: View {
    let client: JellyfinClient
    let item: JFItem
    var showProgress: Bool = false
    // 236 而不是 250：1920 宽的分辨率下，250 会让首屏放下一整排 + 标题后顶到屏幕底
    var width: CGFloat = Theme.Metrics.cardWidth
    /// 音乐用方形封面，剧集/电影用 2:3 海报
    var square: Bool = false
    /// 搜索时传查询串，标题里命中的片段会加粗
    var highlight: String? = nil

    /// tvOS 会把焦点状态经 environment 传进按钮的 label 子树。
    /// 读不到时只是不画光环，不影响焦点与点击本身。
    @Environment(\.isFocused) private var isFocused
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue

    private var title: String {
        if item.itemType == "Episode", let s = item.SeriesName {
            return "\(s) · \(item.episodeLabel ?? "")"
        }
        return item.Name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 尺寸钉在海报本身上，角标/进度条用 overlay 定位。
            //
            // 早期写法是 `ZStack { 海报; 角标.frame(maxWidth: .infinity, maxHeight: .infinity) }`：
            // ZStack 没有自己的尺寸，`maxWidth: .infinity` 会把它撑到**父容器（整条横排）的宽度**，
            // 于是角标飞到屏幕中间、进度条跑到卡片外面、同一排卡片高度还各不相同。
            // 渲染图（render-cards.png）里三个症状同时出现，就是这一处造成的。
            posterArtwork
                .frame(width: width, height: square ? width : width * 1.5)
                .overlay(alignment: .bottom) {
                    // 底部压暗：剧名/进度条压在浅色海报上也读得清
                    Theme.cardScrim
                        .frame(height: 96)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .bottom) {
                    if showProgress, let p = item.UserData?.progress, p > 0.01 {
                        VStack(alignment: .leading, spacing: 6) {
                            if let remaining = remainingText {
                                // 继续观看时最想知道「还剩多久」
                                Text(remaining)
                                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Theme.textPrimary)
                                    .padding(.horizontal, 10).padding(.vertical, 4)
                                    .tvGlassCapsule(tint: .black.opacity(0.50))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                            ProgressBar(progress: p, width: width - 24)
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let n = item.UserData?.UnplayedItemCount, n > 0 {
                        Text("\(n)")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .tvGlassCapsule(tint: .black.opacity(0.58))
                            .padding(10)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                .tvFocusRing(isFocused, radius: Theme.radius)

            highlightedTitle
                .font(.system(size: 19, weight: .medium))
                .lineLimit(2)
                .foregroundStyle(.white.opacity(isFocused ? 1.0 : 0.84))
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
                .frame(width: width, alignment: .top)
                .shadow(color: .black.opacity(0.9), radius: 6, y: 1)
        }
    }

    /// 还剩多久。`RunTimeTicks` 是 100ns 单位，乘 (1-progress) 就是剩余 ticks。
    private var remainingText: String? {
        guard let ticks = item.RunTimeTicks, ticks > 0,
              let p = item.UserData?.progress, p > 0.01, p < 0.995 else { return nil }
        let remainSeconds = Double(ticks) / 10_000_000 * (1 - p)
        guard remainSeconds > 30 else { return nil }
        if remainSeconds >= 3600 {
            return String(format: L10n.t("还剩 %d:%02d:%02d", "%d:%02d:%02d left"), Int(remainSeconds) / 3600,
                          (Int(remainSeconds) % 3600) / 60, Int(remainSeconds) % 60)
        }
        return String(format: L10n.t("还剩 %d:%02d", "%d:%02d left"), Int(remainSeconds) / 60, Int(remainSeconds) % 60)
    }

    /// 海报图。
    ///
    /// 不用 `AsyncImage`：它对 nil URL 会永远停在 `.empty`（一个永不停止的转圈），
    /// 而且每次视图重建都重新发请求 + 重新解码。这里走 `ImageStore` 的内存缓存。
    /// 抽成 `@ViewBuilder` 计算属性是必须的：`if/else` 是语句，后面不能直接接 `.frame(...)`。
    /// 海报图。
    ///
    /// 不用 `AsyncImage`：它每次视图重建都重新发请求、重新解码，
    /// 而 Jellyfin 的图片响应没有 `Cache-Control`，`URLCache` 命中率接近 0。
    /// 改成 `ImageStore`（内存缓存 + 在途去重），滚动回来直接复用同一张解码好的位图。
    @ViewBuilder
    private var posterArtwork: some View {
        ZStack {
            if let loaded = loadedPoster {
                Image(uiImage: loaded)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                placeholder
            }
        }
        .task(id: posterURL) {
            guard let url = posterURL else { loadedPoster = nil; return }
            if let hit = ImageStore.shared.cached(url) {
                loadedPoster = hit
                return
            }
            loadedPoster = await ImageStore.shared.image(for: url)
        }
    }

    private var posterURL: URL? {
        client.posterImageURL(item, width: Int(width * 2))
    }

    /// 命中片段加粗。汉语没有词边界，靠 `highlightRange` 给的那一段直接加样式最省事；
    /// 拼音命中的情况拿不到区间，就原样显示。
    private var highlightedTitle: Text {
        guard let hl = highlight, !hl.isEmpty,
              let range = PinyinSearch.highlightRange(query: hl, text: title) else {
            return Text(title)
        }
        let ns = NSRange(range, in: title)
        var attr = AttributedString(title)
        if let ar = Range(ns, in: attr) {
            attr[ar].inlinePresentationIntent = .stronglyEmphasized
        }
        return Text(attr)
    }

    @State private var loadedPoster: UIImage?

    private var blurHash: String? {
        guard let tag = item.ImageTags?.Primary else { return nil }
        return item.ImageBlurHashes?.blurHash(for: "Primary", tag: tag)
    }

    /// 占位：能用 blurhash 就用 blurhash 画一张模糊小图（看得出海报大概配色），
    /// 不能就退回服务端算好的平均色。
    @ViewBuilder
    private var placeholder: some View {
        ZStack {
            if let hash = blurHash, let cg = BlurHashImage.cached(hash) {
                // 32×20 的 blurhash 本身就是一张很平滑的渐变图，
                // 再对它做 blur(12) 在视觉上没有任何收益，但每张卡片多一次离屏模糊。
                Image(decorative: cg, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .overlay(Color.black.opacity(0.18))
            } else {
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .fill(averageColor)
            }
            Image(systemName: "film")
                .font(.system(size: 40))
                .foregroundStyle(.white.opacity(0.20))
        }
        .clipped()
    }

    private var averageColor: Color {
        guard let hash = blurHash else { return Color(white: 0.12) }
        if let hit = PosterColorCache.shared.color(for: hash) { return hit }
        guard let unit = BlurHash.averageColorUnit(hash) else {
            return Color(white: 0.12)
        }
        let color = Color(red: unit.r, green: unit.g, blue: unit.b)
        PosterColorCache.shared.store(color, for: hash)
        return color
    }
}

struct ProgressBar: View {
    let progress: Double
    let width: CGFloat
    var height: CGFloat = 5

    var body: some View {
        Capsule()
            .fill(.white.opacity(0.24))
            .frame(width: width, height: height)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Color.white)
                    .frame(width: width * min(max(progress, 0), 1))
            }
    }
}

// MARK: - 16:9 宽屏继续观看卡片（Apple TV+ 风格）

struct WidescreenCard: View {
    let client: JellyfinClient
    let item: JFItem
    var width: CGFloat = Theme.Metrics.wideCardWidth
    var height: CGFloat = Theme.Metrics.wideCardHeight

    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    @State private var loadedImage: UIImage?

    private var headline: String {
        item.SeriesName ?? item.Name
    }

    private var subtitle: String {
        if item.itemType == "Episode" {
            let parts = [item.episodeLabel, item.Name].compactMap { $0 }.filter { !$0.isEmpty }
            if !parts.isEmpty { return parts.joined(separator: " · ") }
        }
        let meta = [item.ProductionYear.map(String.init), item.runtimeText].compactMap { $0 }
        return meta.isEmpty ? L10n.t("继续观看", "Continue Watching") : meta.joined(separator: " · ")
    }

    private var remainingText: String? {
        guard let ticks = item.RunTimeTicks, ticks > 0,
              let p = item.UserData?.progress, p > 0.01, p < 0.995 else { return nil }
        let remainSeconds = Double(ticks) / 10_000_000 * (1 - p)
        guard remainSeconds > 30 else { return nil }
        if remainSeconds >= 3600 {
            return String(format: L10n.t("还剩 %d:%02d:%02d", "%d:%02d:%02d left"), Int(remainSeconds) / 3600,
                          (Int(remainSeconds) % 3600) / 60, Int(remainSeconds) % 60)
        }
        return String(format: L10n.t("还剩 %d:%02d", "%d:%02d left"), Int(remainSeconds) / 60, Int(remainSeconds) % 60)
    }

    private var imageURL: URL? {
        client.heroImageURL(item, width: Int(width * 2)) ?? client.posterImageURL(item, width: Int(width * 2))
    }

    private var blurHash: String? {
        if let tag = item.BackdropImageTags?.first,
           let h = item.ImageBlurHashes?.blurHash(for: "Backdrop", tag: tag) {
            return h
        }
        if let tag = item.ImageTags?.Primary {
            return item.ImageBlurHashes?.blurHash(for: "Primary", tag: tag)
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            ZStack {
                if let loadedImage {
                    Image(uiImage: loadedImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else if let hash = blurHash, let cg = BlurHashImage.cached(hash) {
                    Image(decorative: cg, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .overlay(Color.black.opacity(0.20))
                } else {
                    LinearGradient(
                        colors: [Color(white: 0.14), Color(white: 0.07)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .overlay(
                        Image(systemName: "play.rectangle.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(.white.opacity(0.18))
                    )
                }
            }
            .frame(width: width, height: height)
            .clipped()
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.80)],
                               startPoint: .center, endPoint: .bottom)
                    .frame(height: 98)
                    .allowsHitTesting(false)
            }
            .overlay {
                Image(systemName: "play.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 58, height: 58)
                    .tvGlassCircle(interactive: false)
                    .opacity(isFocused ? 1.0 : 0.0)
                    .scaleEffect(isFocused ? 1.0 : 0.88)
                    .animation(reduceMotion ? Theme.Motion.reducedFade : Theme.Motion.focusEnter, value: isFocused)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                if let p = item.UserData?.progress, p > 0.01 {
                    VStack(alignment: .trailing, spacing: 8) {
                        if let remaining = remainingText {
                            Text(remaining)
                                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 4)
                                .tvGlassCapsule(tint: .black.opacity(0.52))
                        }
                        ProgressBar(progress: p, width: width - 32, height: 5)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.wideCardCorner, style: .continuous))
            .tvFocusRing(isFocused, radius: Theme.Metrics.wideCardCorner)
            .task(id: imageURL) {
                guard let url = imageURL else { loadedImage = nil; return }
                if let hit = ImageStore.shared.cached(url) {
                    loadedImage = hit
                    return
                }
                loadedImage = await ImageStore.shared.image(for: url)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(headline)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(.white.opacity(isFocused ? 1.0 : 0.90))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
        }
    }
}

// MARK: - 焦点动效

/// 系统卡片样式（tvOS 原生缩放 + 高光）
struct FocusCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 想要更夸张的自绘焦点（缩放 + 阴影 + 描边）时用这个替代 Button
struct FocusablePoster<Content: View>: View {
    var scale: CGFloat = 1.08
    var onSelect: () -> Void
    @ViewBuilder var content: () -> Content

    @FocusState private var focused: Bool

    var body: some View {
        content()
            .scaleEffect(focused ? scale : 1.0)
            .shadow(color: .black.opacity(focused ? 0.65 : 0.25),
                    radius: focused ? 28 : 10, y: focused ? 16 : 6)
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(.white.opacity(focused ? 0.55 : 0), lineWidth: 2)
            )
            .animation(.spring(response: 0.28, dampingFraction: 0.7), value: focused)
            .focusable()
            .focused($focused)
            .onTapGesture(perform: onSelect)
    }
}

/// blurhash 平均色缓存。`averageColorUnit` 同样要遍历一遍 DC 项，
/// 而 `averageColor` 是 body 的一部分，不缓存就是每帧重算。
final class PosterColorCache {
    static let shared = PosterColorCache()
    private var map: [String: Color] = [:]
    private let lock = NSLock()

    func color(for hash: String) -> Color? {
        lock.lock(); defer { lock.unlock() }
        return map[hash]
    }

    func store(_ color: Color, for hash: String) {
        lock.lock(); defer { lock.unlock() }
        if map.count > 512 { map.removeAll(keepingCapacity: true) }
        map[hash] = color
    }
}
