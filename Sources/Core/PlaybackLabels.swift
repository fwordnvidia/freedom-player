import Foundation

/// 详情页 / 按钮上的文案：这一条该「继续播放」还是「从头播放」。
///
/// 原来的判断很粗：
/// ```swift
/// Label(item.UserData?.progress != nil ? "继续播放" : "播放", systemImage: "play.fill")
/// ```
/// `progress` 是 `PlayedPercentage / 100`，只要服务器给了百分比（哪怕 0.5%）就写「继续播放」，
/// 而且完全不给用户「从哪继续、还剩多久」的信息——点进去才知道。
///
/// 现在跟播放器共用 `ResumePolicy` 那套门槛（<5 秒 / <2% / ≥95% / 已看完全都从头），
/// 保证「按钮上写的」和「点下去实际从哪开始」永远一致。
enum PlaybackLabels {

    static func storedSeconds(_ item: JFItem) -> Double {
        JFTicks.toSeconds(item.UserData?.PlaybackPositionTicks)
    }

    static func durationSeconds(_ item: JFItem) -> Double {
        JFTicks.toSeconds(item.RunTimeTicks)
    }

    /// 点播放会从第几秒开始（0 = 从头）
    static func resumeSeconds(for item: JFItem) -> Double {
        ResumePolicy.startSeconds(stored: storedSeconds(item),
                                  duration: durationSeconds(item),
                                  played: item.UserData?.Played ?? false)
    }

    static func isResumable(_ item: JFItem) -> Bool {
        resumeSeconds(for: item) > 0
    }

    /// 主按钮文案
    static func buttonTitle(for item: JFItem) -> String {
        isResumable(item) ? L10n.t("继续播放", "Resume") : L10n.t("播放", "Play")
    }

    /// 按钮旁的小字：「从 5:30 继续 · 还剩 18:30」
    static func subtitle(for item: JFItem) -> String? {
        let stored = storedSeconds(item)
        let duration = durationSeconds(item)
        let played = item.UserData?.Played ?? false
        guard let label = ResumePolicy.label(stored: stored, duration: duration, played: played) else {
            return nil
        }
        if let remaining = ResumePolicy.remaining(stored: stored, duration: duration, played: played) {
            return L10n.t("\(label) · 还剩 \(TimeFormat.short(remaining))", "\(label) · \(TimeFormat.short(remaining)) left")
        }
        return label
    }

    /// 剧集行右侧的进度文字：「已看完」/「37%」
    static func episodeProgress(_ item: JFItem) -> String? {
        if item.UserData?.Played == true { return L10n.t("已看完", "Watched") }
        let stored = storedSeconds(item)
        let duration = durationSeconds(item)
        guard stored > 0, duration > 0 else { return nil }
        let pct = Int((stored / duration * 100).rounded())
        guard pct >= 1 else { return nil }
        return "\(min(pct, 100))%"
    }

    /// 播完之后该不该在详情页显示「重看」
    static func replayTitle(for item: JFItem) -> String? {
        guard item.UserData?.Played == true else { return nil }
        return L10n.t("重看", "Play Again")
    }
}
