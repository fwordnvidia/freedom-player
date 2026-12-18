import Foundation

// 纯 Foundation，不依赖 SwiftUI / UIKit —— 这样这一整个文件可以在 Linux 上跑单元测试。

struct SubtitleCue: Identifiable, Equatable {
    let id: Int
    let start: TimeInterval
    let end: TimeInterval
    let text: String
    /// 来自 ASS 的 `{\pos \an \fad \move}`；SRT / VTT 永远是空
    var overrides: ASSOverrides = ASSOverrides()

    func contains(_ t: TimeInterval) -> Bool { t >= start && t < end }
}

enum SubtitleFormat: String, CaseIterable {
    case srt, vtt, ass

    static func detect(_ raw: String) -> SubtitleFormat {
        let head = raw.prefix(4096).uppercased()
        if head.contains("[EVENTS]") || head.contains("[SCRIPT INFO]") { return .ass }
        if head.contains("WEBVTT") { return .vtt }
        return .srt
    }
}

/// 一份解析好的字幕：cue 列表 + ASS 的脚本分辨率。
///
/// `playResX/Y` 只有 ASS 有；SRT/VTT 是 0，表示「按默认 1920×1080 归一化」。
struct SubtitleDocument: Equatable {
    var cues: [SubtitleCue]
    var playResX: Double
    var playResY: Double

    init(cues: [SubtitleCue], playResX: Double = 0, playResY: Double = 0) {
        self.cues = cues
        self.playResX = playResX
        self.playResY = playResY
    }
}

enum SubtitleParser {

    static func parse(_ raw: String, format: SubtitleFormat? = nil) -> [SubtitleCue] {
        parseDocument(raw, format: format).cues
    }

    /// 解析成 document（带 PlayRes）。`parse` 只是它的简化版。
    static func parseDocument(_ raw: String, format: SubtitleFormat? = nil) -> SubtitleDocument {
        let text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let fmt = format ?? SubtitleFormat.detect(text)
        switch fmt {
        case .srt, .vtt:
            return SubtitleDocument(cues: parseBlockBased(text))
        case .ass:
            return parseASS(text)
        }
    }

    // MARK: SRT / WebVTT

    private static func parseBlockBased(_ text: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        var idx = 0
        let blocks = text.components(separatedBy: "\n\n")

        for block in blocks {
            let lines = block.components(separatedBy: "\n").filter { !$0.isEmpty }
            guard let tIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            guard let (start, end) = timing(lines[tIdx]) else { continue }
            // 时间行就是最后一行时没有正文，直接跳过（否则切片越界会崩）
            guard tIdx + 1 < lines.count else { continue }

            let body = lines[(tIdx + 1)...].joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty, end > start else { continue }

            cues.append(SubtitleCue(id: idx, start: start, end: end, text: body))
            idx += 1
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// 解析 "00:00:01,000 --> 00:00:03,500 align:start position:0%" 这类时间行
    /// 返回秒数。小数位数按实际位数换算，所以 ,5 / ,50 / ,500 都对。
    static func timing(_ line: String) -> (TimeInterval, TimeInterval)? {
        guard let arrow = line.range(of: "-->") else { return nil }
        let left = String(line[line.startIndex..<arrow.lowerBound]).trimmingCharacters(in: .whitespaces)
            .split(separator: " ").first.map(String.init) ?? ""
        let rightRaw = String(line[arrow.upperBound...]).trimmingCharacters(in: .whitespaces)
        let right = rightRaw.split(separator: " ").first.map(String.init) ?? ""
        guard let a = clock(left), let b = clock(right) else { return nil }
        return (a, b)
    }

    /// "H:MM:SS.mmm" 或 "MM:SS.mmm" 或 "H:MM:SS,mmm"
    static func clock(_ s: String) -> TimeInterval? {
        guard !s.isEmpty else { return nil }
        let parts = s.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let nums = parts.map { Double($0) }
        guard nums.allSatisfy({ $0 != nil }) else { return nil }
        let v = nums.map { $0! }
        if v.count == 3 { return v[0] * 3600 + v[1] * 60 + v[2] }
        return v[0] * 60 + v[1]
    }

    // MARK: ASS / SSA

    private static func parseASS(_ text: String) -> SubtitleDocument {
        var cues: [SubtitleCue] = []
        var fields: [String] = []
        var idx = 0
        var playResX: Double = 0
        var playResY: Double = 0

        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let lower = line.lowercased()

            // [Script Info] 里的脚本分辨率：\pos / \move 的坐标都按它算
            if lower.hasPrefix("playresx:") {
                playResX = Double(line.dropFirst("playresx:".count).trimmingCharacters(in: .whitespaces)) ?? 0
                continue
            }
            if lower.hasPrefix("playresy:") {
                playResY = Double(line.dropFirst("playresy:".count).trimmingCharacters(in: .whitespaces)) ?? 0
                continue
            }

            if lower.hasPrefix("format:") {
                fields = line.dropFirst("format:".count)
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                continue
            }
            guard line.lowercased().hasPrefix("dialogue:"),
                  fields.contains("start"), fields.contains("end"), fields.contains("text") else { continue }

            let payload = line.dropFirst("dialogue:".count)
            let split = payload.split(separator: ",", maxSplits: fields.count - 1,
                                      omittingEmptySubsequences: false)
            guard split.count == fields.count else { continue }

            func value(_ key: String) -> String? {
                guard let i = fields.firstIndex(of: key), i < split.count else { return nil }
                return String(split[i]).trimmingCharacters(in: .whitespaces)
            }
            guard let start = assTime(value("start")), let end = assTime(value("end")),
                  let body = value("text") else { continue }

            let overrides = ASSOverride.parse(ASSOverride.extractOverrideText(from: body))
            let clean = body
                .replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, end > start else { continue }

            cues.append(SubtitleCue(id: idx, start: start, end: end, text: clean, overrides: overrides))
            idx += 1
        }
        return SubtitleDocument(cues: cues.sorted { $0.start < $1.start },
                                playResX: playResX,
                                playResY: playResY)
    }

    static func assTime(_ s: String?) -> TimeInterval? {
        guard let s, !s.isEmpty else { return nil }
        let parts = s.split(separator: ":")
        guard parts.count == 3,
              let h = Double(parts[0]), let m = Double(parts[1]),
              let sec = Double(parts[2].replacingOccurrences(of: ",", with: ".")) else { return nil }
        return h * 3600 + m * 60 + sec
    }
}

final class SubtitleTrack {
    private(set) var cues: [SubtitleCue] = []
    private(set) var format: SubtitleFormat = .srt
    private(set) var encoding: SubtitleTextEncoding = .utf8
    /// ASS 的脚本分辨率；SRT/VTT 是 0（按默认值归一化）
    private(set) var playResX: Double = 0
    private(set) var playResY: Double = 0

    /// 字幕相对画面整体平移的秒数。正数 = 字幕出现得更晚。
    /// 改这个只是挪查询用的时间轴，不碰 cues（顺序不变，二分照常）。
    var offset: TimeInterval = 0

    /// 播放器 seek 的落地误差（指数平滑，单位秒）。
    ///
    /// 非精确 seek 只能对齐到关键帧，落地时间与请求时间可以差将近 1 秒。
    /// 记下来不是为了好看：把它打印进调试面板，就能区分
    /// 「字幕文件本身偏了」和「播放器落地偏了」——这两种情况以前被混为一谈。
    private(set) var seekDrift: TimeInterval = 0

    /// seek 落地后调用：用实际落地时间和请求时间校准。
    func autoCalibrate(at landed: TimeInterval, requested: TimeInterval) {
        guard landed.isFinite, requested.isFinite else { return }
        let d = landed - requested
        // 只采信"关键帧误差"量级；差得多说明是别的问题，别污染统计
        guard abs(d) > 0.05, abs(d) < 5 else { return }
        seekDrift = seekDrift * 0.6 + d * 0.4
    }

    var isEmpty: Bool { cues.isEmpty }

    func load(_ raw: String, format: SubtitleFormat? = nil) {
        // 参数名与属性同名，必须显式写 self.，否则编译器会当成给 let 赋值
        let fmt = format ?? SubtitleFormat.detect(raw)
        self.format = fmt
        let doc = SubtitleParser.parseDocument(raw, format: fmt)
        cues = doc.cues
        playResX = doc.playResX
        playResY = doc.playResY
    }

    /// 直接从文件字节加载：先判编码再解析。
    /// 走这条路才能吃到 GB18030 的字幕；`load(String)` 留给已经解码好的文本。
    func load(data: Data, format: SubtitleFormat? = nil) {
        let decoded = SubtitleEncoding.decode(data)
        encoding = decoded.encoding
        load(decoded.text, format: format)
    }

    /// 已经解好的文本 + 指定编码：用户手动换编码时走这条，
    /// 免得 `load(data:)` 又按自动探测把用户的选择覆盖回去。
    func load(text: String, encoding: SubtitleTextEncoding, format: SubtitleFormat? = nil) {
        self.encoding = encoding
        load(text, format: format)
    }

    /// 播放中每 100ms 调一次 —— 必须二分
    func cue(at time: TimeInterval) -> SubtitleCue? {
        guard !cues.isEmpty else { return nil }
        let t = time - offset
        var lo = 0, hi = cues.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let c = cues[mid]
            if t < c.start { hi = mid - 1 }
            else if t >= c.end { lo = mid + 1 }
            else { return c }
        }
        return nil
    }

    /// 这一时刻该画什么：文字 + 位置 + 透明度。
    /// 位置来自 `\pos`/`\move`，透明度来自 `\fad`；都没有就是「底部居中、不透明」。
    func payload(at time: TimeInterval) -> CuePayload? {
        let t = time - offset
        let hits = cuesCovering(t)
        guard let base = hits.first else { return nil }

        // 双语字幕的常见做法是「日文一条、中文一条，起止时间完全相同」。
        // 只取第一条就只剩半句 —— 用户看到的就是「一大串日语后面跟着很短的中文」。
        // 同时出现的全部拼起来，一行一条。
        let cue: SubtitleCue
        if hits.count > 1 {
            cue = SubtitleCue(id: base.id, start: base.start, end: base.end,
                              text: hits.map(\.text).joined(separator: "\n"),
                              overrides: base.overrides)
        } else {
            cue = base
        }

        return CueLayoutEngine.payload(
            for: cue,
            at: t,
            playResX: playResX > 0 ? playResX : CueLayoutEngine.defaultPlayResX,
            playResY: playResY > 0 ? playResY : CueLayoutEngine.defaultPlayResY
        )
    }

    /// 覆盖这一时刻的**全部** cue。
    ///
    /// `cue(at:)` 的二分只能命中一条；这里以它为起点向两侧扩展。
    /// 限制扫描条数，避免长字幕（几分之一秒一条的路人字幕）把循环拖长。
    private func cuesCovering(_ t: TimeInterval) -> [SubtitleCue] {
        guard !cues.isEmpty else { return [] }

        var lo = 0, hi = cues.count - 1, idx = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= t { idx = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard idx >= 0 else { return [] }

        var out: [SubtitleCue] = []
        var scanned = 0
        var i = idx
        while i >= 0, scanned < 16 {
            let c = cues[i]
            if c.start <= t, c.end > t { out.append(c) }
            if c.start < t - 12 { break }        // 字幕不会跨十几秒，扫太远没意义
            i -= 1
            scanned += 1
        }

        var j = idx + 1
        while j < cues.count, cues[j].start <= t, out.count < 12 {
            if cues[j].end > t { out.append(cues[j]) }
            j += 1
        }

        return out.sorted { $0.start < $1.start }
    }

    /// 偏移的几档常用值，给播放器的字幕菜单用（秒）。
    static let offsetSteps: [TimeInterval] = [-3, -2, -1, -0.5, 0, 0.5, 1, 2, 3]
}

