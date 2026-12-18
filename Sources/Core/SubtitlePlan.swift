import Foundation

/// 字幕轨的"能不能自己画"分类，以及自动选轨策略。
///
/// 起因（实测 Jellyfin 12.4）：
/// 同一个剧集里两条字幕轨的性质完全不同 ——
///
/// ```text
/// idx=4  ass  zho  "简日双语"   IsExternal=false  →  Stream.srt 63991B / .ass 78981B  均 200
/// idx=5  PGS  zho  "简体中字"   IsExternal=false  →  Stream.srt / .vtt / .ass 全部 400
///                                                   服务端栈 SubtitleEditParser.Parse 抛异常
/// ```
///
/// 位图字幕（PGS/DVD/DVB）没法转成文本，只能让服务端烧进画面（`SubtitleMethod=Encode`）。
/// 而烧录会强制整条流走转码，且样式/平移都不可控 —— 所以自动选轨时**文本轨永远优先**。
///
/// 另一个实测结论：`IsExternal` 说的只是"字幕是不是独立文件"，跟"能不能取到文本"无关。
/// 内嵌 ass 的 `IsExternal=false`，文本接口照样 200。老代码用
/// `if stream.IsExternal != false` 当门槛，等于把所有内嵌字幕都跳过了 ——
/// 这正是"内嵌 ASS 选了没反应"的直接原因。
enum SubtitleTrackKind: String, Equatable {
    /// 可以由 `/Videos/{id}/{mediaSourceId}/Subtitles/{index}/Stream.{fmt}` 取出文本，本地自绘
    case text
    /// 位图：文本接口 400，只能服务端烧录，或交给系统轨
    case bitmap
    /// 认不出的 codec：先按文本试一次，失败再退系统轨
    case unknown
}

enum SubtitlePlan {

    /// 能转文本的 codec（Jellyfin 的 `Codec` 字段值，大小写不一，统一 lowercase 比较）
    static let textCodecs: Set<String> = [
        "subrip", "srt", "ass", "ssa", "mov_text", "webvtt", "vtt", "text",
        "microdvd", "subviewer", "subviewer1", "sami", "smi", "jacosub",
        "mpl2", "pjs", "realtext", "stl", "tmplayer", "vplayer", "ttml", "dfxp"
    ]

    /// 只能烧录的位图 codec
    static let bitmapCodecs: Set<String> = [
        "pgssub", "hdmv_pgs_subtitle", "pgs", "sup",
        "dvdsub", "dvd_subtitle", "dvbsub", "dvb_subtitle",
        "xsub", "dvb_teletext", "teletext"
    ]

    static func kind(of codec: String?) -> SubtitleTrackKind {
        guard let c = codec?.lowercased().trimmingCharacters(in: .whitespaces), !c.isEmpty else {
            return .unknown
        }
        if textCodecs.contains(c) { return .text }
        if bitmapCodecs.contains(c) { return .bitmap }
        return .unknown
    }

    static func kind(of stream: JFMediaStream) -> SubtitleTrackKind {
        kind(of: stream.Codec)
    }

    /// 取文本时优先要的格式。
    ///
    /// - ass/ssa：**先要 ass**。本地已有完整 ASS 解析（样式/定位/颜色都认），
    ///   转成 srt 会丢掉 `\pos` 与双行排版，双语字幕会挤成一坨。
    /// - vtt：先要 vtt。
    /// - 其余（subrip 等）：先要 srt。
    /// 每个列表后面都挂了后备格式：服务器偶尔会拒绝某个转出格式，多试一次比黑屏好。
    static func downloadFormats(for codec: String?) -> [String] {
        switch kind(of: codec) {
        case .bitmap:
            return []                      // 位图没有文本可下，别浪费往返
        case .text:
            let c = (codec ?? "").lowercased()
            if c == "ass" || c == "ssa" { return ["ass", "srt", "vtt"] }
            if c == "webvtt" || c == "vtt" { return ["vtt", "srt"] }
            return ["srt", "vtt", "ass"]
        case .unknown:
            return ["srt", "vtt", "ass"]
        }
    }

    /// 中文轨判定：语言码优先，其次看标题里的汉字。
    /// 实测库里的 `Language` 是 `zho`（ISO 639-2/B），也有 `chi`/`zh` 混用。
    static func isChinese(_ stream: JFMediaStream) -> Bool {
        let lang = (stream.Language ?? "").lowercased()
        if lang.contains("zh") || lang.contains("chi") || lang.contains("zho") { return true }
        let title = stream.DisplayTitle ?? ""
        return title.contains("中") || title.contains("简") || title.contains("繁")
            || title.contains("双语") || title.contains("日双")
    }

    /// 该轨是否只能靠服务端烧录（决定二次 PlaybackInfo 用 Encode 还是 External）
    static func needsBurnIn(_ stream: JFMediaStream?) -> Bool {
        guard let stream else { return false }
        return kind(of: stream) == .bitmap
    }

    /// 自动选一条来开。次序（前面的优先）：
    ///
    /// ```text
    /// 1. 文本轨（可自绘：能调样式、能平移、能换编码重解）
    /// 2. 中文（用户要的是中文字幕）
    /// 3. IsDefault（片源自带的默认标记）
    /// 4. 原顺序
    /// ```
    ///
    /// 注意这里**不是**简单取第一条：前 10 集的轨序是
    /// `idx0 外挂 subrip(无语言) / idx4 ass 简日双语(Default) / idx5 PGS 简体中字`，
    /// 取第一条会落到那条没有语言标记的外挂轨上，画面上往往什么都没有。
    static func pickDefault(from streams: [JFMediaStream], preferBitmap: Bool = false) -> JFMediaStream? {
        guard !streams.isEmpty else { return nil }
        var best = streams[0]
        var bestRank = rank(best, preferBitmap: preferBitmap)
        for s in streams.dropFirst() {
            let r = rank(s, preferBitmap: preferBitmap)
            if r < bestRank {
                best = s
                bestRank = r
            }
        }
        return best
    }

    /// 判断一条外挂轨是否只是内封轨的同文件重复。
    ///
    /// 实测 Jellyfin 会把同目录的外挂 `.sup` 单列为 `IsExternal=true` 的 PGS 轨，
    /// 该轨往往没有语言/标题（`未定义 - PGSSUB - 外部`），而内封已经带有同一份 PGS。
    /// 两条都送进 AetherEngine 会造成同屏双重位图；这里对可确认的重复做过滤。
    static func isRedundantExternal(_ stream: JFMediaStream, among candidates: [JFMediaStream]) -> Bool {
        guard stream.IsExternal == true else { return false }
        let extKind = kind(of: stream.Codec)
        guard extKind == .bitmap || extKind == .text else { return false }
        let embedded = candidates.filter { $0.IsExternal != true && kind(of: $0.Codec) == extKind }
        guard !embedded.isEmpty else { return false }

        let extLang = normalizedLanguage(stream.Language)
        let extTitle = normalizedTitle(stream.DisplayTitle)
        return embedded.contains { candidate in
            let langMatch = !extLang.isEmpty && extLang == normalizedLanguage(candidate.Language)
            let candTitle = normalizedTitle(candidate.DisplayTitle)
            let titleMatch = !extTitle.isEmpty && !candTitle.isEmpty
                && (candTitle.contains(extTitle) || extTitle.contains(candTitle))
            // 同目录 .sup 被扫描成外挂轨时，Jellyfin 通常只给出“未定义/Unknown + External”。
            let unknownExternalBitmap = extKind == .bitmap && extLang.isEmpty
                && (extTitle.isEmpty || extTitle.contains("未定义") || extTitle.contains("unknown"))
            return langMatch || titleMatch || unknownExternalBitmap
        }
    }

    static func isRedundantExternal(_ stream: JFMediaStream, among candidates: [JFMediaStream], includeBitmap: Bool) -> Bool {
        if kind(of: stream.Codec) == .bitmap, !includeBitmap { return false }
        return isRedundantExternal(stream, among: candidates)
    }

    private static func normalizedLanguage(_ raw: String?) -> String {
        (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func normalizedTitle(_ raw: String?) -> String {
        (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 越小越优先。`preferBitmap == true` 时（如 AetherEngine 内封多轨模式），同语种下优先选图形精修 PGS。
    static func rank(_ s: JFMediaStream, preferBitmap: Bool = false) -> Int {
        var r = 0
        if preferBitmap {
            if isChinese(s) { r -= 200 }
            if kind(of: s.Codec) == .bitmap { r -= 100 }
            else if kind(of: s.Codec) == .text { r += 50 }
        } else {
            if kind(of: s.Codec) == .text { r -= 100 }
            if kind(of: s.Codec) == .bitmap { r += 50 }
            if isChinese(s) { r -= 10 }
        }
        if s.IsDefault == true { r -= 1 }
        return r
    }

    /// 菜单里显示的名字。
    /// `DisplayTitle` 形如 `简日双语 - Chinese - 默认 - ASS (ASS)`：直接用信息量最足，
    /// 只在位图轨后面补一句"需烧录"，免得用户选了发现要等转码还不知道为什么。
    static func label(_ s: JFMediaStream) -> String {
        label(s, supportsBitmapDirect: false)
    }

    static func label(_ s: JFMediaStream, supportsBitmapDirect: Bool) -> String {
        let title = (s.DisplayTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var out = title.isEmpty ? L10n.t("字幕 \(s.Index)", "Subtitle \(s.Index)") : title
        if kind(of: s.Codec) == .bitmap, !out.contains("位图"), !out.contains("Bitmap") {
            out += supportsBitmapDirect ? L10n.t("（位图·本地直渲）", " (Bitmap · Local)") : L10n.t("（位图·需烧录）", " (Bitmap · Burn-in)")
        }
        return out
    }

    /// 从条目/所选源里汇总候选字幕轨。
    ///
    /// 优先用**所选源**的 `MediaStreams`：字幕索引只在同一个 MediaSource 内有意义，
    /// 跨源混用会把 idx 指向另一条轨道。只有当所选源一条都没有时，才退回条目级的。
    static func candidates(source: JFMediaSource?, item: JFItem?) -> [JFMediaStream] {
        let fromSource = (source?.MediaStreams ?? []).filter { $0.isSubtitle }
        if !fromSource.isEmpty { return fromSource }
        return (item?.MediaStreams ?? []).filter { $0.isSubtitle }
    }
}

// MARK: - 字幕叠层几何与防碰撞排布（纯值类型，跨平台可单测）

enum SubtitleAnchorHorizontal: Equatable {
    case leading
    case center
    case trailing
}

enum SubtitleAnchorVertical: Equatable {
    case top
    case middle
    case bottom
}

struct SubtitleOverlayRect: Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var minX: Double { x }
    var maxX: Double { x + width }
    var minY: Double { y }
    var maxY: Double { y + height }
}

enum SubtitleOverlayLayout {

    /// 按 AetherEngine 文档契约，用 `sourceTime - delay` 过滤当前时刻真正应显示的字幕 cue
    static func isCueActive(startTime: Double, endTime: Double, at sourceTime: Double, delaySeconds: Double = 0) -> Bool {
        let t = sourceTime - delaySeconds
        guard sourceTime.isFinite, delaySeconds.isFinite, t.isFinite else { return false }
        return startTime <= t && t < endTime
    }

    /// 解析 ASS 9 宫格对齐号（1~9；空值或非法值按 2 底部居中处理）
    static func anchors(for assAlignment: Int?) -> (horizontal: SubtitleAnchorHorizontal, vertical: SubtitleAnchorVertical) {
        let code = (assAlignment ?? 2)
        let valid = (1...9).contains(code) ? code : 2
        let horizontal: SubtitleAnchorHorizontal
        switch (valid - 1) % 3 {
        case 0: horizontal = .leading
        case 2: horizontal = .trailing
        default: horizontal = .center
        }
        let vertical: SubtitleAnchorVertical
        if valid >= 7 {
            vertical = .top
        } else if valid >= 4 {
            vertical = .middle
        } else {
            vertical = .bottom
        }
        return (horizontal, vertical)
    }

    /// 在容器内按 Aspect-Fit 计算有效视频画面区域（无视频宽高时回退 16:9）
    static func aspectFitRect(videoWidth: Double,
                              videoHeight: Double,
                              pixelAspectRatio: Double = 1.0,
                              containerWidth: Double,
                              containerHeight: Double) -> SubtitleOverlayRect {
        guard containerWidth > 0, containerHeight > 0 else {
            return SubtitleOverlayRect(x: 0, y: 0, width: max(0, containerWidth), height: max(0, containerHeight))
        }
        let par = pixelAspectRatio > 0 ? pixelAspectRatio : 1.0
        let videoAspect: Double
        if videoWidth > 0, videoHeight > 0 {
            videoAspect = (videoWidth * par) / videoHeight
        } else {
            videoAspect = 16.0 / 9.0
        }
        let containerAspect = containerWidth / containerHeight
        if videoAspect > containerAspect {
            let h = containerWidth / videoAspect
            return SubtitleOverlayRect(x: 0, y: (containerHeight - h) * 0.5, width: containerWidth, height: h)
        } else {
            let w = containerHeight * videoAspect
            return SubtitleOverlayRect(x: (containerWidth - w) * 0.5, y: 0, width: w, height: containerHeight)
        }
    }

    struct UnpositionedCueInput: Equatable {
        let id: Int
        let alignment: Int?
        let estimatedWidth: Double
        let estimatedHeight: Double
    }

    struct UnpositionedCuePlacement: Equatable {
        let id: Int
        let rect: SubtitleOverlayRect
        let alignment: Int
        let horizontal: SubtitleAnchorHorizontal
        let vertical: SubtitleAnchorVertical
    }

    struct TextCueBox: Equatable {
        let id: Int
        let rect: SubtitleOverlayRect
        let isPositioned: Bool
    }

    struct PositionedCueInput: Equatable {
        let id: Int
        let normalizedX: Double
        let normalizedY: Double
        let alignment: Int?
        let estimatedWidth: Double
        let estimatedHeight: Double
    }

    struct PositionedCuePlacement: Equatable {
        let id: Int
        let rect: SubtitleOverlayRect
        let anchorX: Double
        let horizontal: SubtitleAnchorHorizontal
        let vertical: SubtitleAnchorVertical
    }

    /// 无 `\pos` 的文本 cue：先按 ASS 九宫格对齐号分组，组内自上而下堆叠，
    /// 再按该组的 top/middle/bottom 与 leading/center/trailing 锚点整组落位。
    /// 同一组内各框在垂直方向严格保留 `spacing` 间距，不依赖 SwiftUI ZStack 的隐式叠放。
    static func layoutUnpositionedCues(_ inputs: [UnpositionedCueInput],
                                       in containerSize: (width: Double, height: Double),
                                       horizontalPadding: Double = 48,
                                       verticalPadding: Double = 36,
                                       spacing: Double = 10) -> [UnpositionedCuePlacement] {
        let width = containerSize.width
        let height = containerSize.height
        guard !inputs.isEmpty, width > 0, height > 0 else { return [] }

        let hp = min(max(0, horizontalPadding), max(0, width / 4))
        let vp = min(max(0, verticalPadding), max(0, height / 4))
        let maxGroupWidth = max(1, width - hp * 2)
        let maxGroupHeight = max(1, height - vp * 2)

        let indexed = Array(inputs.enumerated())
        let grouped = Dictionary(grouping: indexed) { row -> Int in
            let code = row.element.alignment ?? 2
            return (1...9).contains(code) ? code : 2
        }

        var byOffset: [Int: UnpositionedCuePlacement] = [:]

        for (code, rows) in grouped {
            let ordered = rows.sorted { $0.offset < $1.offset }
            let (horizontal, vertical) = anchors(for: code)
            let count = ordered.count

            let widths = ordered.map { row in
                min(max(1, row.element.estimatedWidth), maxGroupWidth)
            }
            let rawHeights = ordered.map { row in max(1, row.element.estimatedHeight) }

            // 极端拥挤时先压缩行距与行高，保证整组仍落在容器边界内。
            let gapBudget = max(0, maxGroupHeight - Double(count))
            let effectiveSpacing = count > 1
                ? max(0, min(spacing, gapBudget / Double(count - 1)))
                : 0
            let totalSpacing = effectiveSpacing * Double(max(0, count - 1))
            let heightBudget = max(1, maxGroupHeight - totalSpacing)
            let rawTotalHeight = rawHeights.reduce(0, +)
            let heightScale = rawTotalHeight > heightBudget ? heightBudget / rawTotalHeight : 1.0
            let heights = rawHeights.map { max(1, $0 * heightScale) }
            let totalHeight = min(maxGroupHeight, heights.reduce(0, +) + totalSpacing)

            let groupWidth = min(maxGroupWidth, max(widths.max() ?? 1, 1))
            let rawGroupX: Double
            switch horizontal {
            case .leading: rawGroupX = hp
            case .center: rawGroupX = (width - groupWidth) * 0.5
            case .trailing: rawGroupX = width - hp - groupWidth
            }
            let groupX = max(0, min(width - groupWidth, rawGroupX))

            let rawGroupY: Double
            switch vertical {
            case .top: rawGroupY = vp
            case .middle: rawGroupY = (height - totalHeight) * 0.5
            case .bottom: rawGroupY = height - vp - totalHeight
            }
            let groupY = max(0, min(height - totalHeight, rawGroupY))

            var cursorY = groupY
            for (i, row) in ordered.enumerated() {
                let w = widths[i]
                let h = heights[i]
                let x: Double
                switch horizontal {
                case .leading: x = groupX
                case .center: x = groupX + (groupWidth - w) * 0.5
                case .trailing: x = groupX + groupWidth - w
                }
                byOffset[row.offset] = UnpositionedCuePlacement(
                    id: row.element.id,
                    rect: SubtitleOverlayRect(x: x, y: cursorY, width: w, height: h),
                    alignment: code,
                    horizontal: horizontal,
                    vertical: vertical
                )
                cursorY += h + effectiveSpacing
            }
        }

        return (0..<inputs.count).compactMap { byOffset[$0] }
    }

    /// 把无坐标分组与带坐标特效字幕放进同一个求解器：无坐标组先落位并作为障碍物，
    /// 定位字幕再做九宫格归位与 AABB 防重叠推挤，最终所有框两两不相交且位于容器内。
    static func layoutTextCues(unpositioned: [UnpositionedCueInput],
                               positioned: [PositionedCueInput],
                               in containerSize: (width: Double, height: Double),
                               horizontalPadding: Double = 48,
                               verticalPadding: Double = 36,
                               spacing: Double = 10,
                               positionedSpacing: Double = 6,
                               edgePadding: Double = 14) -> [TextCueBox] {
        let groups = layoutUnpositionedCues(unpositioned,
                                            in: containerSize,
                                            horizontalPadding: horizontalPadding,
                                            verticalPadding: verticalPadding,
                                            spacing: spacing)
        let blocks = groups.map(\.rect)
        let placed = deoverlapPositionedCues(positioned,
                                             in: containerSize,
                                             spacing: positionedSpacing,
                                             edgePadding: edgePadding,
                                             obstacles: blocks)
        return groups.map { TextCueBox(id: $0.id, rect: $0.rect, isPositioned: false) }
            + placed.map { TextCueBox(id: $0.id, rect: $0.rect, isPositioned: true) }
    }

    /// 对同屏定位字幕进行 ASS 锚点归位、屏幕边界钳制及 AABB 防碰撞推挤。
    /// 推挤顺序自上而下；与已落位框（含无坐标分组）水平投影重叠且垂直间距不足时，
    /// 从候选位置中选择离原始位置最近且不碰撞的 y；下方不够时自然回退到上方空位。
    static func deoverlapPositionedCues(_ inputs: [PositionedCueInput],
                                        in containerSize: (width: Double, height: Double),
                                        spacing: Double = 6.0,
                                        edgePadding: Double = 16.0,
                                        obstacles: [SubtitleOverlayRect] = []) -> [PositionedCuePlacement] {
        let width = containerSize.width
        let height = containerSize.height
        guard !inputs.isEmpty, width > 0, height > 0 else { return [] }

        let xPad = min(max(0, edgePadding), max(0, width / 2 - 1))
        let yPad = min(max(0, edgePadding), max(0, height / 2 - 1))
        let maxW = max(1, width - xPad * 2)
        let maxH = max(1, height - yPad * 2)

        struct WorkingItem {
            let originalOrder: Int
            let input: PositionedCueInput
            let horizontal: SubtitleAnchorHorizontal
            let vertical: SubtitleAnchorVertical
            let anchorX: Double
            var box: SubtitleOverlayRect
        }

        var working: [WorkingItem] = inputs.enumerated().map { idx, item in
            let (hAnchor, vAnchor) = anchors(for: item.alignment)
            let w = min(max(1, item.estimatedWidth), maxW)
            let h = min(max(1, item.estimatedHeight), maxH)
            let rawX = max(0, min(1, item.normalizedX)) * width
            let rawY = max(0, min(1, item.normalizedY)) * height
            let clampedAnchorX = max(xPad, min(width - xPad, rawX))

            let initialMinX: Double
            switch hAnchor {
            case .leading: initialMinX = clampedAnchorX
            case .center: initialMinX = clampedAnchorX - w * 0.5
            case .trailing: initialMinX = clampedAnchorX - w
            }
            let minX = max(xPad, min(width - xPad - w, initialMinX))

            let initialMinY: Double
            switch vAnchor {
            case .top: initialMinY = rawY
            case .middle: initialMinY = rawY - h * 0.5
            case .bottom: initialMinY = rawY - h
            }
            let minY = max(yPad, min(height - yPad - h, initialMinY))

            return WorkingItem(
                originalOrder: idx,
                input: item,
                horizontal: hAnchor,
                vertical: vAnchor,
                anchorX: clampedAnchorX,
                box: SubtitleOverlayRect(x: minX, y: minY, width: w, height: h)
            )
        }

        // 自上而下、自左向右稳定排序做碰撞推挤
        working.sort { lhs, rhs in
            if abs(lhs.box.minY - rhs.box.minY) > 0.5 { return lhs.box.minY < rhs.box.minY }
            if abs(lhs.box.minX - rhs.box.minX) > 0.5 { return lhs.box.minX < rhs.box.minX }
            return lhs.originalOrder < rhs.originalOrder
        }

        var placedRects: [SubtitleOverlayRect] = obstacles.filter { $0.width > 0 && $0.height > 0 }

        func horizontallyOverlaps(_ a: SubtitleOverlayRect, _ b: SubtitleOverlayRect) -> Bool {
            min(a.maxX, b.maxX) - max(a.minX, b.minX) > 4.0
        }

        func collides(x: Double, y: Double, w: Double, h: Double) -> Bool {
            let candidate = SubtitleOverlayRect(x: x, y: y, width: w, height: h)
            return placedRects.contains { placed in
                guard horizontallyOverlaps(candidate, placed) else { return false }
                let candidateMaxY = candidate.maxY
                // 两个框的垂直间距必须 >= spacing，才算真正避开。
                return candidateMaxY > placed.minY - spacing && candidate.minY < placed.maxY + spacing
            }
        }

        for i in 0..<working.count {
            let initY = working[i].box.minY
            let x = working[i].box.minX
            let w = working[i].box.width
            let h = working[i].box.height
            let minAllowedY = yPad
            let maxAllowedY = max(yPad, height - yPad - h)

            if !collides(x: x, y: initY, w: w, h: h) {
                placedRects.append(working[i].box)
                continue
            }

            var candidates: [Double] = [minAllowedY, maxAllowedY]
            for placed in placedRects where horizontallyOverlaps(
                SubtitleOverlayRect(x: x, y: initY, width: w, height: h), placed
            ) {
                candidates.append(placed.maxY + spacing)
                candidates.append(placed.minY - spacing - h)
            }
            candidates = candidates.map { max(minAllowedY, min(maxAllowedY, $0)) }

            var uniqueCandidates: [Double] = []
            for c in candidates where !uniqueCandidates.contains(where: { abs($0 - c) < 0.25 }) {
                uniqueCandidates.append(c)
            }
            uniqueCandidates.sort { lhs, rhs in
                let dl = abs(lhs - initY)
                let dr = abs(rhs - initY)
                if abs(dl - dr) > 0.25 { return dl < dr }
                // 距离相同时优先向下排，保持从上到下的阅读顺序。
                let lhsAbove = lhs < initY
                let rhsAbove = rhs < initY
                if lhsAbove != rhsAbove { return !lhsAbove }
                return lhs < rhs
            }

            if let freeY = uniqueCandidates.first(where: { !collides(x: x, y: $0, w: w, h: h) }) {
                working[i].box.y = freeY
            } else {
                // 极端拥挤：保持边界内；调用方可从碰撞断言发现这种情况。
                working[i].box.y = max(minAllowedY, min(maxAllowedY, initY))
            }
            placedRects.append(working[i].box)
        }

        // 还原输入顺序
        working.sort { $0.originalOrder < $1.originalOrder }

        return working.map { item in
            PositionedCuePlacement(
                id: item.input.id,
                rect: item.box,
                anchorX: item.anchorX,
                horizontal: item.horizontal,
                vertical: item.vertical
            )
        }
    }
}
