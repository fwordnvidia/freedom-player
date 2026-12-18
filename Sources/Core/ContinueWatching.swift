import Foundation

/// 首页「继续观看」的一格。
struct ContinueEntry: Equatable {
    let item: JFItem
    /// 0…1
    let progress: Double
    /// 「从 5:30 继续」
    let label: String
    /// 「还剩 18:30」
    let remaining: String?
    /// 解析出来的最后播放时间（排序用；解析失败是 nil）
    let lastPlayed: Date?

    static func == (lhs: ContinueEntry, rhs: ContinueEntry) -> Bool {
        lhs.item.Id == rhs.item.Id && lhs.label == rhs.label
    }
}

/// 首页「继续观看」横排的组装规则。
///
/// 服务器给的 `/Items/Resume` 已经排好序，但客户端还是要自己过一遍：
///
///   1. **过滤**：位置在 95% 以上或不到 5 秒的，服务器会照样返回（它只看
///      `PlaybackPositionTicks != 0`），这类点进去必然从头开始，不该占一行
///   2. **去重**：同一部剧只留最近看的那一集。否则一部 20 集的剧看到第 12 集时，
///      首页可能整排都是它
///   3. **排序**：按 `LastPlayedDate` 降序。服务器顺序在增量更新后不一定可信
///   4. **截断**：首页横排一行放不下太多
enum ContinueWatching {

    static let defaultLimit = 12

    /// Jellyfin 的日期是 ISO 8601，但小数位有时是 3 位、有时是 7 位（.NET 的 tick 精度）。
    /// `ISO8601DateFormatter` 默认只认前一种，所以两条路都试。
    static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }

        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFraction.date(from: raw) { return d }

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: raw) { return d }

        // .NET 有时给 7 位小数，两个 formatter 都不认 —— 手动裁到 3 位
        if let dot = raw.firstIndex(of: "."), let z = raw.lastIndex(of: "Z") {
            let head = raw[raw.startIndex..<dot]
            let frac = raw[raw.index(after: dot)..<z]
            let trimmed = String(frac.prefix(3))
            return withFraction.date(from: "\(head).\(trimmed)Z")
        }
        return nil
    }

    /// 一条记录该不该出现在「继续观看」里
    static func qualifies(_ item: JFItem) -> Bool {
        PlaybackLabels.isResumable(item)
    }

    /// 同一部剧的去重键。电影/单集用自身 Id，剧集用 SeriesId。
    static func dedupeKey(_ item: JFItem) -> String {
        item.SeriesId ?? item.Id
    }

    static func build(from items: [JFItem],
                      limit: Int = defaultLimit,
                      dedupeSeries: Bool = true) -> [ContinueEntry] {
        guard limit > 0 else { return [] }

        var entries: [ContinueEntry] = []
        for item in items where qualifies(item) {
            let duration = PlaybackLabels.durationSeconds(item)
            let stored = PlaybackLabels.storedSeconds(item)
            let progress = duration > 0 ? min(max(stored / duration, 0), 1) : 0
            guard let label = ResumePolicy.label(stored: stored, duration: duration,
                                                 played: item.UserData?.Played ?? false) else { continue }
            let remaining = ResumePolicy.remaining(stored: stored, duration: duration,
                                                   played: item.UserData?.Played ?? false)
            entries.append(ContinueEntry(
                item: item,
                progress: progress,
                label: label,
                remaining: remaining.map { L10n.t("还剩 \(TimeFormat.short($0))", "\(TimeFormat.short($0)) left") },
                lastPlayed: parseDate(item.UserData?.LastPlayedDate)
            ))
        }

        // 排序：时间新的在前；解析不出来的排最后（保持服务器给的相对顺序）
        entries.sort { a, b in
            switch (a.lastPlayed, b.lastPlayed) {
            case let (x?, y?): return x > y
            case (_?, nil):    return true
            case (nil, _?):    return false
            case (nil, nil):   return false
            }
        }

        if dedupeSeries {
            var seen = Set<String>()
            var unique: [ContinueEntry] = []
            for e in entries {
                let key = dedupeKey(e.item)
                if seen.contains(key) { continue }
                seen.insert(key)
                unique.append(e)
            }
            entries = unique
        }

        return Array(entries.prefix(limit))
    }

    /// 一排里最多放几张（按屏宽估的，给布局用）
    static func visibleCount(forWidth width: Double, cardWidth: Double = 250, spacing: Double = 24) -> Int {
        guard width > 0, cardWidth > 0 else { return 0 }
        let usable = width - 160          // 左右边距
        return max(0, Int((usable + spacing) / (cardWidth + spacing)))
    }
}
