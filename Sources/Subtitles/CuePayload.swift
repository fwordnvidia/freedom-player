import Foundation

/// 某一时刻真正要画出来的东西。
///
/// `SubtitleCue.text` 只是文字。位置、对齐、透明度要从 ASS 覆盖块算出来：
/// `\pos` 给绝对坐标、`\move` 给两个点、`\fad` 给淡入淡出、`\an` 给锚点。
///
/// 这些计算以前不存在（覆盖块直接被正则删掉），UI 只会把文字摆在底部居中。
/// 现在集中在这里，纯 Foundation，好在 Linux 上被断言钉住。
struct CuePayload: Equatable {
    let text: String
    /// 这一行像不像歌词（或片头曲台词）。由 `LyricDetector` 在生成 payload 时判定，
    /// UI 据此把它放到画面顶部 —— 见 SubtitleOverlay 的 lyric 分支。
    var isLyric: Bool = false
    /// 小键盘对齐 1…9；没有 `\an` 时是 2（底部居中）
    let alignment: Int
    /// 归一化坐标 0…1（已按 PlayRes 换算）；nil = 走默认底部居中
    let position: SubtitlePoint?
    /// `\fad` 算出的透明度 0…1
    let opacity: Double
    /// `\c&HBBGGRR&` 主色（nil = 默认白）
    let primaryColor: ASSColor.RGB?
    /// `\3c&HBBGGRR&` 描边色
    let outlineColor: ASSColor.RGB?

    static let defaultAlignment = 2

    var isPositioned: Bool { position != nil }
}

/// 从 cue + 时间 → payload
/// 歌词判别。
///
/// 之前第三条判据「中日文 ≤14 字且无句末标点」过于宽松：
/// 正常对白几乎都满足（"事关我女儿"、"你的回答是什么"），
/// 结果整段对话被顶到画面顶部 —— 用户看到的就是"字幕一会儿在上面一会儿在下面"。
///
/// 现在只认两条强信号：
///   1) 带音符记号 ♪ ♫ ♬ —— 字幕组标歌词的通用写法，几乎不会误判；
///   2) 整行拉丁字母、2–8 词、且不以句末标点收尾 —— 英文歌词的形态。
/// 中文对白一律留在底部；宁可漏判，也不要误判。
enum LyricDetector {
    static let marks = ["♪", "♫", "♬", "🎵", "🎶"]

    static func looksLikeLyric(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if marks.contains(where: { t.contains($0) }) { return true }

        // 对话行通常以破折号开头（双语字幕），歌词不会
        if t.hasPrefix("-") || t.hasPrefix("—") || t.hasPrefix("－") { return false }

        let isLatin = t.unicodeScalars.allSatisfy {
            ($0.value >= 32 && $0.value < 127) || $0 == "’"
        }
        guard isLatin else { return false }

        let sentenceEnd = CharacterSet(charactersIn: "。.？?！!")
        let endsSentence = t.unicodeScalars.last.map { sentenceEnd.contains($0) } ?? false
        let words = t.split(whereSeparator: { $0 == " " }).count
        return words >= 2 && words <= 8 && !endsSentence
    }
}

enum CueLayoutEngine {

    /// ASS 的默认脚本分辨率。`PlayResX/Y` 不写时大多数字幕组按 384×288，
    /// 但 1920×1080 的现代片源更常见，且归一化后差别只在比例，不影响观感。
    static let defaultPlayResX: Double = 1920
    static let defaultPlayResY: Double = 1080

    static func payload(for cue: SubtitleCue,
                        at time: TimeInterval,
                        playResX: Double = defaultPlayResX,
                        playResY: Double = defaultPlayResY) -> CuePayload {
        CuePayload(text: cue.text,
                   isLyric: LyricDetector.looksLikeLyric(cue.text),
                   alignment: cue.overrides.alignment ?? CuePayload.defaultAlignment,
                   position: normalizedPoint(for: cue, at: time, playResX: playResX, playResY: playResY),
                   opacity: opacity(for: cue, at: time),
                   primaryColor: cue.overrides.primaryColor,
                   outlineColor: cue.overrides.outlineColor)
    }

    // MARK: - 透明度

    /// `\fad(in,out)` 是毫秒。淡入从 cue.start 算，淡出从 cue.end 往回算。
    /// 两者重叠时取较小的那个（很短的字幕会出现这种情况）。
    static func opacity(for cue: SubtitleCue, at time: TimeInterval) -> Double {
        guard let fade = cue.overrides.fade else { return 1 }
        let inSec = Double(max(0, fade.inMS)) / 1000
        let outSec = Double(max(0, fade.outMS)) / 1000
        let span = cue.end - cue.start
        guard span > 0 else { return 1 }

        var alpha = 1.0
        if inSec > 0, time < cue.start + inSec {
            alpha = min(alpha, (time - cue.start) / inSec)
        }
        if outSec > 0, time > cue.end - outSec {
            alpha = min(alpha, (cue.end - time) / outSec)
        }
        return min(max(alpha, 0), 1)
    }

    // MARK: - 位置

    /// 归一化到 0…1。`\move` 按时间线性插值，`\pos` 直接用。
    /// 两条都有时 `\move` 赢（ASS 里它们是互斥的，但坏字幕会同时写）。
    static func normalizedPoint(for cue: SubtitleCue,
                                at time: TimeInterval,
                                playResX: Double = defaultPlayResX,
                                playResY: Double = defaultPlayResY) -> SubtitlePoint? {
        guard let raw = rawPoint(for: cue, at: time) else { return nil }
        return normalize(raw, playResX: playResX, playResY: playResY)
    }

    /// 还没换算的原始坐标（PlayRes 尺度）
    static func rawPoint(for cue: SubtitleCue, at time: TimeInterval) -> SubtitlePoint? {
        if let move = cue.overrides.move {
            let span = cue.end - cue.start
            guard span > 0 else { return move.from }
            let t = min(max((time - cue.start) / span, 0), 1)
            return SubtitlePoint(x: move.from.x + (move.to.x - move.from.x) * t,
                                 y: move.from.y + (move.to.y - move.from.y) * t)
        }
        return cue.overrides.position
    }

    static func normalize(_ p: SubtitlePoint, playResX: Double, playResY: Double) -> SubtitlePoint {
        let w = playResX > 0 ? playResX : defaultPlayResX
        let h = playResY > 0 ? playResY : defaultPlayResY
        return SubtitlePoint(x: min(max(p.x / w, 0), 1),
                             y: min(max(p.y / h, 0), 1))
    }

    // MARK: - 对齐

    /// 小键盘对齐 → 归一化锚点（x, y 都是 0…1）
    ///
    /// ```
    /// 7 8 9      1 2 3
    /// 4 5 6  ←→  4 5 6
    /// 1 2 3      7 8 9
    /// ```
    /// ASS 的 1 在左下（跟屏幕坐标一致：y 向下），不是数字键盘画的左上。
    static func anchor(for alignment: Int) -> SubtitlePoint {
        switch alignment {
        case 1: return SubtitlePoint(x: 0, y: 1)
        case 2: return SubtitlePoint(x: 0.5, y: 1)
        case 3: return SubtitlePoint(x: 1, y: 1)
        case 4: return SubtitlePoint(x: 0, y: 0.5)
        case 5: return SubtitlePoint(x: 0.5, y: 0.5)
        case 6: return SubtitlePoint(x: 1, y: 0.5)
        case 7: return SubtitlePoint(x: 0, y: 0)
        case 8: return SubtitlePoint(x: 0.5, y: 0)
        case 9: return SubtitlePoint(x: 1, y: 0)
        default: return anchor(for: CuePayload.defaultAlignment)
        }
    }

    /// 一句话要不要改用绝对定位。`\pos`/`\move` 有就绝对定位，
    /// 只有 `\an` 的话还是走底部队列（换对齐方式即可）。
    static func needsAbsoluteLayout(_ cue: SubtitleCue) -> Bool {
        cue.overrides.position != nil || cue.overrides.move != nil
    }
}
