import Foundation

/// 「点进去从哪一秒开始」和「退出时报到哪一秒」的规则。
///
/// 以前的写法是：
/// ```swift
/// let startSeconds = JFTicks.toSeconds(playing.UserData?.PlaybackPositionTicks)
/// ```
/// 直接信任服务器存的进度。三个场景会出问题：
///
///   1. 看完一集（98%）再点进去 → 从 98% 开始，还剩两分钟，用户以为「上次没看完」
///   2. 刚点开 3 秒就退出 → 下次从 3 秒开始
///   3. 服务器已经标 `Played: true`，但 `PlaybackPositionTicks` 还留着上一次的值
///
/// 这三个都能用纯逻辑修，也都能断言。
enum ResumePolicy {

    /// 低于这个比例当没看过（避免「看片头 5 秒」被当成进度）
    static let minProgressRatio: Double = 0.02
    /// 高于这个比例当看完（与 `JFTicks.isFinished` 的 95% 对齐）
    static let finishedRatio: Double = 0.95
    /// 绝对下限：再短也算没看过
    static let minSeconds: Double = 5

    /// 起播位置（秒）
    static func startSeconds(stored: Double, duration: Double, played: Bool = false) -> Double {
        guard stored.isFinite, stored > 0 else { return 0 }
        if played { return 0 }                       // 服务器说看完了，别再续
        guard duration.isFinite, duration > 0 else { return stored }   // 时长未知：信任服务器
        if stored < minSeconds { return 0 }
        let ratio = stored / duration
        if ratio < minProgressRatio { return 0 }
        if ratio >= finishedRatio { return 0 }
        return min(stored, duration)
    }

    /// 界面上要不要显示「继续观看」角标
    static func isResumable(stored: Double, duration: Double, played: Bool = false) -> Bool {
        startSeconds(stored: stored, duration: duration, played: played) > 0
    }

    /// 「从 12:34 继续」这种标签；不值得续的时候返回 nil
    static func label(stored: Double, duration: Double, played: Bool = false) -> String? {
        let start = startSeconds(stored: stored, duration: duration, played: played)
        guard start > 0 else { return nil }
        return L10n.t("从 \(clock(start)) 继续", "Resume \(clock(start))")
    }

    /// 还剩多久看完（给详情页的进度条用）；不可续时返回 nil
    static func remaining(stored: Double, duration: Double, played: Bool = false) -> Double? {
        let start = startSeconds(stored: stored, duration: duration, played: played)
        guard start > 0, duration > start else { return nil }
        return duration - start
    }

    /// 1:05 / 1:02:03 —— 格式化统一在 `TimeFormat`，这里只是给它起个场景化的名字
    static func clock(_ seconds: Double) -> String {
        TimeFormat.short(seconds)
    }
}

/// 退出 / 切集时报给服务器的位置。
///
/// 切集时原来报的是 `engine.currentTime`：一集播到 99% 切下一集，
/// 服务器收到的位置是 99%，于是「继续观看」里这一集永远差最后几十秒。
/// 越过 95% 应该直接报片尾，让服务器把这一集标成已看。
enum SessionStopPosition {

    static func position(currentTime: Double, duration: Double) -> Double {
        guard currentTime.isFinite, currentTime > 0 else { return 0 }
        guard duration.isFinite, duration > 0 else { return currentTime }
        if currentTime / duration >= ResumePolicy.finishedRatio {
            return duration
        }
        return min(currentTime, duration)
    }

    /// 报完之后服务器会不会认为这一集看完了
    static func marksFinished(currentTime: Double, duration: Double) -> Bool {
        guard duration.isFinite, duration > 0, currentTime.isFinite else { return false }
        return currentTime / duration >= ResumePolicy.finishedRatio
    }
}
