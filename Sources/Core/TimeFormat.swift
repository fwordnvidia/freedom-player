import Foundation

/// 时间码格式化。
///
/// 原来散在两处，而且格式不一致：
/// ```swift
/// // PlayerView
/// String(format: "%02d:%02d", t / 60, t % 60)      // 05:30
/// // ResumePolicy.clock
/// String(format: "%d:%02d", m, s)                  // 5:30
/// ```
/// 同一个 App 两个写法，扫一眼就能看出不是一批代码写的。
enum TimeFormat {

    /// 播放器时间码：分秒都补零，超过一小时才显示小时位
    static func timecode(_ seconds: Double) -> String {
        let t = wholeSeconds(seconds)
        if t >= 3600 {
            return String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
        }
        return String(format: "%02d:%02d", t / 60, t % 60)
    }

    /// 短标签（「从 5:30 继续」）：分钟位不补零，读起来更自然
    static func short(_ seconds: Double) -> String {
        let t = wholeSeconds(seconds)
        if t >= 3600 {
            return String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
        }
        return String(format: "%d:%02d", t / 60, t % 60)
    }

    /// 四舍五入到整秒；负数 / NaN / 无穷一律当 0。
    /// 时间码在播放器里每 0.1 秒刷新一次，这里不能抛错也不能返回 "nan:nan"。
    static func wholeSeconds(_ seconds: Double) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int(seconds.rounded())
    }
}
