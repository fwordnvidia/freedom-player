import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 片头/片尾跳过。
///
/// 数据来自 Jellyfin 的 `/MediaSegments/{itemId}`（10.10+ 的正式接口，
/// Intro Skipper / Chapter Segments 插件都往这里写）：
/// ```text
/// GET /MediaSegments/{id}?includeSegmentTypes=Intro,Outro
/// → {"Items":[{"Id":"…","ItemId":"…","Type":"Intro","StartTicks":0,"EndTicks":900000000}],
///    "TotalRecordCount":1}
/// ```
/// 实测你这台（12.4）接口存在但返回空列表 —— 因为还没装分析插件。
/// 所以这里再给一条**离线兜底**：没有 segment 时按章节名猜（OP/ED/片头/片尾）。
struct JFMediaSegment: Codable, Equatable {
    var Id: String
    var ItemId: String
    var segmentType: String   // JSON: "Type" —— Intro / Outro / Preview / Recap
    var StartTicks: Int64
    var EndTicks: Int64

    enum CodingKeys: String, CodingKey {
        case Id, ItemId, StartTicks, EndTicks
        case segmentType = "Type"      // `Type` 不能直接当成员名（会和 .Type 元类型表达式冲突）
    }
}

struct JFMediaSegmentList: Codable {
    var Items: [JFMediaSegment]
    var TotalRecordCount: Int?
}

enum SkipKind: String, Equatable {
    case intro
    case outro

    var label: String {
        switch self {
        case .intro: return L10n.t("跳过片头", "Skip Intro")
        case .outro: return L10n.t("跳过片尾", "Skip Credits")
        }
    }

    var segmentType: String {
        switch self {
        case .intro: return "Intro"
        case .outro: return "Outro"
        }
    }
}

struct SkipSuggestion: Equatable {
    var kind: SkipKind
    /// 点一下要跳到的位置（秒）—— 段尾
    var target: Double
    /// 距离段尾还有多久（秒），UI 上可以显示倒计时
    var remaining: Double
    var label: String { kind.label }
}

enum IntroSkip {
    /// 段结束前留一点余量：只剩 2 秒还弹按钮没有意义
    static let minimumRemaining: Double = 2

    /// 当前播放位置是否落在某个段里，且值得提示跳过
    static func suggestion(at seconds: Double, segments: [JFMediaSegment]) -> SkipSuggestion? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        for seg in segments {
            let kind: SkipKind
            switch seg.segmentType.lowercased() {
            case "intro", "recap", "preview": kind = .intro
            case "outro", "credits": kind = .outro
            default: continue
            }
            let start = JFTicks.toSeconds(seg.StartTicks)
            let end = JFTicks.toSeconds(seg.EndTicks)
            guard end > start else { continue }
            guard seconds >= start, seconds < end else { continue }
            let remaining = end - seconds
            guard remaining >= minimumRemaining else { return nil }
            return SkipSuggestion(kind: kind, target: end, remaining: remaining)
        }
        return nil
    }

    /// 没有 segment 数据时的兜底：从章节名推断。
    /// 只认第一章/最后一章，且时长合理（片头 < 3 分钟、片尾 < 5 分钟），
    /// 免得把"第 1 集"这种正常章节也当成片头。
    static func segmentsFromChapters(_ chapters: [JFChapter]) -> [JFMediaSegment] {
        guard chapters.count >= 2 else { return [] }
        var out: [JFMediaSegment] = []

        func make(_ chapter: JFChapter, type: String) -> JFMediaSegment? {
            let start = chapter.StartPositionTicks ?? 0
            let end = chapter.EndPositionTicks ?? 0
            guard end > start else { return nil }
            return JFMediaSegment(Id: "chapter-\(start)", ItemId: "",
                                  segmentType: type, StartTicks: start, EndTicks: end)
        }

        let introPattern = try? NSRegularExpression(
            pattern: #"^(op|opening|intro|片头|主题曲|片头曲)|(片头|opening)"#, options: [.caseInsensitive])
        let outroPattern = try? NSRegularExpression(
            pattern: #"^(ed|ending|outro|credits|片尾|片尾曲)|(片尾|ending)"#, options: [.caseInsensitive])

        func matches(_ name: String?, _ re: NSRegularExpression?) -> Bool {
            guard let name, !name.isEmpty, let re else { return false }
            let range = NSRange(name.startIndex..<name.endIndex, in: name)
            return re.firstMatch(in: name, options: [], range: range) != nil
        }

        if let first = chapters.first, matches(first.Name, introPattern),
           let seg = make(first, type: "Intro"),
           JFTicks.toSeconds(seg.EndTicks - seg.StartTicks) <= 180 {
            out.append(seg)
        }
        if let last = chapters.last, last.Name != chapters.first?.Name,
           matches(last.Name, outroPattern),
           let seg = make(last, type: "Outro"),
           JFTicks.toSeconds(seg.EndTicks - seg.StartTicks) <= 300 {
            out.append(seg)
        }
        return out
    }
}

extension JellyfinEndpoints {
    /// `/MediaSegments/{id}?includeSegmentTypes=Intro,Outro`
    func mediaSegmentsRequest(itemId: String) -> URLRequest {
        request("MediaSegments/\(itemId)",
                query: ["includeSegmentTypes": "Intro,Outro,Recap,Preview,Credits"])
    }
}
