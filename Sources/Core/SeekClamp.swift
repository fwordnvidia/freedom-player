import Foundation

/// 拖动 / 快进的落点夹取。
///
/// 原来的写法是：
/// ```swift
/// let target = CMTime(seconds: max(0, min(seconds, duration)), preferredTimescale: 600)
/// ```
/// 问题出在 `duration` 起播后头几百毫秒里是 **0**（`AVPlayerItem` 还没拿到时长）。
/// 这时 `min(seconds, 0)` 恒等于 0 —— 用户在片头刚出来时拖一下进度条，画面会跳回开头，
/// 表现成「进度条坏了」，实际是夹取的上界还没准备好。
///
/// 规则：
///   - 时长未知（0 / 负数 / NaN）→ **不夹上界**，信任调用方给的秒数
///   - 时长已知 → 夹到 `[0, duration]`
///   - 输入本身非法 → 0
enum SeekClamp {

    static func target(_ seconds: Double, duration: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        guard duration.isFinite, duration > 0 else { return max(0, seconds) }
        return min(max(seconds, 0), duration)
    }

    /// 快进 / 快退：`current + delta`，再用 `target` 夹一遍
    static func relative(current: Double, delta: Double, duration: Double) -> Double {
        let base = current.isFinite ? max(0, current) : 0
        let d = delta.isFinite ? delta : 0
        return target(base + d, duration: duration)
    }

    /// 进度 0…1 → 秒。时长未知时返回 0（拖动条此时不该可用）
    static func fromRatio(_ ratio: Double, duration: Double) -> Double {
        guard ratio.isFinite, duration.isFinite, duration > 0 else { return 0 }
        return target(ratio * duration, duration: duration)
    }

    /// 当前这一定位是不是「合法的可跳转目标」—— UI 用来决定进度条是否可交互
    static func isSeekable(duration: Double) -> Bool {
        duration.isFinite && duration > 0
    }
}
