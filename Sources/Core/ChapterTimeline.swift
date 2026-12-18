import Foundation

/// 进度条上的一根章节刻度。
///
/// 只做数据，不碰 SwiftUI —— 这样整段逻辑能在 Linux 上被断言，
/// 也就不用为了画几根竖线去开 Xcode。
struct ChapterMark: Equatable {
    let title: String
    /// 相对片头的秒数
    let start: TimeInterval
    /// 章节结束（已被 clamp 到总时长）
    let end: TimeInterval
    /// 0…1，画刻度时的横坐标
    let fraction: Double

    var duration: TimeInterval { max(0, end - start) }
}

enum ChapterTimeline {

    static var fallbackPrefix: String { L10n.t("章节", "Chapter") }

    /// Jellyfin 的 `Chapters` → 刻度数组。
    ///
    /// 会丢掉三种坏数据：
    ///   - 起点在总时长之外（服务器偶尔给出比 RunTimeTicks 还大的值）
    ///   - 起点为负 / NaN
    ///   - 总时长未知（0），这时候任何比例都没意义
    ///
    /// **0:00 的章节保留**，因为 `currentTitle(at: 0)` 要靠它；
    /// 只是 `ticks()` 会把 fraction 太小的那根过滤掉，不实际画出来。
    static func marks(from chapters: [JFChapter], duration: TimeInterval) -> [ChapterMark] {
        guard duration.isFinite, duration > 0 else { return [] }

        var out: [ChapterMark] = []
        for (i, c) in chapters.enumerated() {
            // 负 ticks 必须在这里挡掉：JFTicks.toSeconds 对负数返回 0，
            // 放过去会变成一根「起点 0:00」的假刻度，跟真正的第一章撞车。
            if let raw = c.StartPositionTicks, raw < 0 { continue }

            let start = JFTicks.toSeconds(c.StartPositionTicks)
            guard start.isFinite, start >= 0, start < duration else { continue }

            let rawEnd = JFTicks.toSeconds(c.EndPositionTicks)
            let end = rawEnd > start ? min(rawEnd, duration) : duration

            let name = (c.Name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = name.isEmpty ? "\(fallbackPrefix) \(i + 1)" : name

            out.append(ChapterMark(title: title,
                                   start: start,
                                   end: end,
                                   fraction: start / duration))
        }
        out.sort { $0.start < $1.start }
        return out
    }

    /// 真正要画出来的刻度：太靠近的两根会糊成一片，按比例间隔筛一遍。
    ///
    /// `minFraction = 0.02` 对应「一小时的片子间隔不足 72 秒就不画」，
    /// 这是进度条宽度（约 1000pt）除以 20 像素的保守估计。
    static func ticks(_ marks: [ChapterMark], minFraction: Double = 0.02) -> [ChapterMark] {
        guard minFraction > 0 else { return marks }
        var out: [ChapterMark] = []
        for m in marks {
            if m.fraction < minFraction { continue }
            if let last = out.last, m.fraction - last.fraction < minFraction { continue }
            out.append(m)
        }
        return out
    }

    /// 当前所在的章节下标（二分；`time` 落在所有章节之前时给 nil）
    static func index(at time: TimeInterval, in marks: [ChapterMark]) -> Int? {
        guard !marks.isEmpty, time.isFinite, time >= 0 else { return nil }
        var lo = 0
        var hi = marks.count - 1
        var found: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if marks[mid].start <= time {
                found = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return found
    }

    static func currentTitle(at time: TimeInterval, in marks: [ChapterMark]) -> String? {
        guard let i = index(at: time, in: marks) else { return nil }
        return marks[i].title
    }

    /// 往后跳一章的落点。已经在最后一章里就返回 nil（UI 据此禁用按钮）。
    /// 拿 `+0.5` 当容差，避免"刚好站在章节起点上"点一下原地不动。
    static func nextStart(after time: TimeInterval, in marks: [ChapterMark]) -> TimeInterval? {
        guard time.isFinite else { return nil }
        for m in marks where m.start > time + 0.5 { return m.start }
        return nil
    }

    /// 往前跳一章：回到当前章的起点，若已经在起点附近则回上一章起点。
    static func previousStart(before time: TimeInterval, in marks: [ChapterMark]) -> TimeInterval? {
        guard time.isFinite, !marks.isEmpty else { return nil }
        guard let i = index(at: time, in: marks) else { return nil }
        if time - marks[i].start > 2 { return marks[i].start }
        return i > 0 ? marks[i - 1].start : nil
    }
}
