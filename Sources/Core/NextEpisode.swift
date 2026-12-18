import Foundation

/// 一集的最小描述。刻意不依赖 Jellyfin 的 `JFItem` / AVFoundation ——
/// 这样「下一集是谁」这条纯逻辑能在 Linux 上直接跑断言，
/// 也方便以后接入本地文件库（不是 Jellyfin 的源）。
struct EpisodeRef: Equatable, Identifiable {
    let id: String
    let season: Int?
    let index: Int?
    let name: String
    /// 时长（秒）。0 表示未知。
    let runtimeSeconds: Double

    /// `S02E03`；季/集号缺失时退回名字，UI 上不留空白。
    var label: String {
        guard let s = season, let e = index else { return name }
        return String(format: "S%02dE%02d", s, e)
    }

    init(id: String, season: Int?, index: Int?, name: String, runtimeSeconds: Double = 0) {
        self.id = id
        self.season = season
        self.index = index
        self.name = name
        self.runtimeSeconds = runtimeSeconds
    }

    /// 从 Jellyfin 条目转过来。
    init?(_ item: JFItem) {
        guard !item.Id.isEmpty else { return nil }
        self.init(id: item.Id,
                  season: item.ParentIndexNumber,
                  index: item.IndexNumber,
                  name: item.Name,
                  runtimeSeconds: JFTicks.toSeconds(item.RunTimeTicks))
    }
}

/// 连播队列：给定整部剧的集列表，算出「下一个播什么」。
///
/// 实测数据（Jellyfin 12.4，某部动画剧集 20 集 2 季）：
/// `GET /Shows/{id}/Episodes?UserId=` 不带 SeasonId 时返回**全部 20 集**，
/// 且已按 (ParentIndexNumber, IndexNumber) 排好；带 SeasonId 则只返回 10 集。
/// 连播要跨季，所以队列取的是不带 SeasonId 的那份。
enum NextEpisode {

    /// 稳定排序：季 → 集。
    /// Swift 的 `sorted(by:)` 不保证稳定，同 (季,集) 的两条（多版本、特别篇）
    /// 顺序会随机跳 —— 所以显式带上原始下标做次级键。
    static func ordered(_ episodes: [EpisodeRef]) -> [EpisodeRef] {
        episodes.enumerated()
            .sorted { lhs, rhs in
                let l = (lhs.element.season ?? 0, lhs.element.index ?? 0, lhs.offset)
                let r = (rhs.element.season ?? 0, rhs.element.index ?? 0, rhs.offset)
                if l.0 != r.0 { return l.0 < r.0 }
                if l.1 != r.1 { return l.1 < r.1 }
                return l.2 < r.2
            }
            .map(\.element)
    }

    /// 当前集的下一个。已经是最后一集 / 找不到当前集时返回 nil。
    static func next(after currentId: String, in episodes: [EpisodeRef]) -> EpisodeRef? {
        let sorted = ordered(episodes)
        guard let i = sorted.firstIndex(where: { $0.id == currentId }) else { return nil }
        let j = sorted.index(after: i)
        guard j < sorted.endIndex else { return nil }
        return sorted[j]
    }

    /// 上一个（给「上一集」按钮用；-10 秒的倒退在剧集边界上不够用）。
    static func previous(before currentId: String, in episodes: [EpisodeRef]) -> EpisodeRef? {
        let sorted = ordered(episodes)
        guard let i = sorted.firstIndex(where: { $0.id == currentId }), i > sorted.startIndex else { return nil }
        return sorted[sorted.index(before: i)]
    }

    /// 当前集在整部剧里的位置，UI 显示 `3/20`。
    static func position(of currentId: String, in episodes: [EpisodeRef]) -> (index: Int, total: Int)? {
        let sorted = ordered(episodes)
        guard let i = sorted.firstIndex(where: { $0.id == currentId }) else { return nil }
        return (i + 1, sorted.count)
    }
}

/// 自动连播的判定策略。抽出来是为了能在 Linux 上把边界钉死 ——
/// 「片尾 15 秒弹出下一集」这种逻辑一旦写错，表现是「人还在看就被切走」，
/// 在电视上没人会去报这个 bug。
enum UpNextPolicy {
    /// 距离结束多少秒时弹出「即将播放」。片尾字幕通常 20~30 秒，
    /// 15 秒既给用户取消的机会，又不至于打断正片。
    static let leadTime: Double = 15

    /// 倒数到 0 就切集；UI 上的数字就是它。
    static func countdown(at seconds: Double, duration: Double) -> Int? {
        guard duration.isFinite, duration > 0, seconds.isFinite, seconds >= 0 else { return nil }
        let remaining = duration - seconds
        guard remaining > 0, remaining <= leadTime else { return nil }
        return max(1, Int(remaining.rounded(.up)))
    }

    /// 该不该在播完的瞬间自动切到下一集。
    /// - `autoPlay` 是用户设置（默认开）
    /// - `hasNext` 决定队列里还有没有东西
    /// - `userCancelled` 让「这一集我就要看完片尾」这一票生效
    static func shouldAdvance(autoPlay: Bool, hasNext: Bool, userCancelled: Bool, nearEnd: Bool) -> Bool {
        autoPlay && hasNext && !userCancelled && nearEnd
    }

    /// 片尾曲已跳过（跳到 duration）时也算 nearEnd —— 否则跳过片尾之后要干等。
    static func isNearEnd(seconds: Double, duration: Double, tolerance: Double = 2) -> Bool {
        guard duration.isFinite, duration > 0 else { return false }
        return seconds >= duration - tolerance
    }
}
