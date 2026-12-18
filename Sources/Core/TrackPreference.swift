import Foundation

/// 语言码归一化。
///
/// 这是实际踩到的坑，不是理论问题：同一个「日语」在两套 API 里长得完全不同 ——
///   - Jellyfin `/Items` 的 `MediaStreams[].Language`：`jpn`（ISO 639-2/B）
///   - AVFoundation 的 `AVMediaSelectionOption.locale`：`ja`（ISO 639-1，带区域时 `ja-JP`）
///   - 中文字幕更乱：`chi` / `zho` / `zh` / `chs` / `cht` / `zh-Hans` / `zh-Hant`
/// 直接拿字符串相等去比，永远匹配不上，表现就是「记住的轨每次都被丢掉」。
enum LanguageCode {

    /// ISO 639-2/B、639-1、中文常见写法 → 统一的两字母主码。
    private static let table: [String: String] = [
        "ja": "ja", "jpn": "ja", "japanese": "ja", "日语": "ja", "日語": "ja", "日本語": "ja",
        "en": "en", "eng": "en", "english": "en", "英语": "en", "英語": "en",
        "zh": "zh", "chi": "zh", "zho": "zh", "chinese": "zh", "中文": "zh",
        "汉语": "zh", "漢語": "zh", "国语": "zh", "國語": "zh",
        "chts": "zh", "cht": "zh", "chs": "zh", "zh-hans": "zh", "zh-hant": "zh",
        "zh-cn": "zh", "zh-tw": "zh", "zh-hk": "zh", "zh-sg": "zh",
        "ko": "ko", "kor": "ko", "korean": "ko", "韩语": "ko", "韓語": "ko", "한국어": "ko",
        "fr": "fr", "fre": "fr", "fra": "fr", "french": "fr", "法语": "fr", "法語": "fr",
        "de": "de", "ger": "de", "deu": "de", "german": "de", "德语": "de", "德語": "de",
        "es": "es", "spa": "es", "spanish": "es", "西班牙语": "es",
        "ru": "ru", "rus": "ru", "russian": "ru", "俄语": "ru",
        "it": "it", "ita": "it", "italian": "it", "意大利语": "it",
        "pt": "pt", "por": "pt", "portuguese": "pt", "葡萄牙语": "pt",
        "th": "th", "tha": "th", "thai": "th", "泰语": "th",
        "ar": "ar", "ara": "ar", "arabic": "ar", "阿拉伯语": "ar",
        "hi": "hi", "hin": "hi", "hindi": "hi",
        "tr": "tr", "tur": "tr", "turkish": "tr",
        "pl": "pl", "pol": "pl", "polish": "pl",
        "nl": "nl", "dut": "nl", "nld": "nl", "dutch": "nl",
        "sv": "sv", "swe": "sv", "swedish": "sv",
        "da": "da", "dan": "da", "danish": "da",
        "fi": "fi", "fin": "fi", "finnish": "fi",
        "no": "no", "nor": "no", "norwegian": "no",
        "cs": "cs", "cze": "cs", "ces": "cs", "czech": "cs",
        "hu": "hu", "hun": "hu", "hungarian": "hu",
        "vi": "vi", "vie": "vi", "vietnamese": "vi",
        "id": "id", "ind": "id", "indonesian": "id",
        "ms": "ms", "may": "ms", "msa": "ms", "malay": "ms",
    ]

    /// 明确表示「没有语言信息」的写法。这些必须返回 nil ——
    /// 否则一票 `und` 会被当成「用户选了 und 轨」，把真正的偏好顶掉。
    private static let unknownSet: Set<String> = [
        "", "und", "unknown", "none", "null", "root", "zxx", "mul", "mis", "未定义"
    ]

    static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        if unknownSet.contains(key) { return nil }
        if let hit = table[key] { return hit }
        // `ja-JP` / `en-US` 这类带区域的形式，退回主码
        if let dash = key.firstIndex(where: { $0 == "-" || $0 == "_" }) {
            let head = String(key[key.startIndex..<dash])
            if let hit = table[head] { return hit }
            if head.count == 2 { return head }
        }
        // 表里没有的两字母码原样认；三字母（639-2）不认识就不猜，避免误配
        return key.count == 2 ? key : nil
    }
}

/// 一条轨道的最小描述。与 `JFMediaStream` / `AVMediaSelectionOption` 解耦，
/// 这样匹配逻辑能在 Linux 上测。
struct TrackDescriptor: Equatable {
    let index: Int
    /// 已归一化的两字母码（nil = 无语言信息）
    let language: String?
    let title: String?

    init(index: Int, language: String?, title: String?) {
        self.index = index
        self.language = LanguageCode.normalize(language)
        self.title = title
    }

    /// Jellyfin 侧（字幕/音轨元数据）
    init(stream: JFMediaStream) {
        self.init(index: stream.Index,
                  language: stream.Language,
                  title: stream.DisplayTitle)
    }

    /// AVFoundation 侧：传 `option.locale?.identifier` 和 `option.displayName`。
    /// 不直接吃 `AVMediaSelectionOption`，否则这个文件进不了 Linux 测试。
    init(index: Int, localeIdentifier: String?, displayName: String?) {
        self.init(index: index, language: localeIdentifier, title: displayName)
    }
}

/// 记住的那一条轨。存的是「怎么认出它」，不是「它排第几」——
/// 同一部剧不同集的音轨顺序会变（有的集有评论轨），但语言和标题是稳定的。
struct TrackPreference: Codable, Equatable {
    var language: String?
    var title: String?
    var index: Int?
    /// 用户明确选了「关闭字幕」。有这个标记就不要再自动开回来。
    var disabled: Bool?

    init(language: String? = nil, title: String? = nil, index: Int? = nil, disabled: Bool? = nil) {
        self.language = language
        self.title = title
        self.index = index
        self.disabled = disabled
    }

    static let disabledPreference = TrackPreference(disabled: true)

    var isUsable: Bool {
        disabled != true && (language != nil || (title?.isEmpty == false) || index != nil)
    }
}

/// 偏好 ↔ 候选列表的匹配。
///
/// 顺序是刻意的：**语言 > 标题 > 序号**。
/// 只按序号记是最省事但最脆的做法 —— 加了评论轨之后序号整体后移，
/// 用户的「日语」就会变成「导演评论」。语言不稳时（`und`）才退到标题，
/// 标题也没有才用序号兜底。
enum TrackMatcher {

    static func describe(_ d: TrackDescriptor) -> TrackPreference {
        TrackPreference(language: d.language,
                        title: d.title?.isEmpty == true ? nil : d.title,
                        index: d.index)
    }

    static func match(_ pref: TrackPreference?, in candidates: [TrackDescriptor]) -> TrackDescriptor? {
        guard let pref, pref.disabled != true, !candidates.isEmpty else { return nil }

        // 1) 语言：先缩小到同语言，再用标题在同语言内部细分简/繁这类差异
        if let lang = pref.language {
            var sameLang = candidates.filter { $0.language == lang }
            if sameLang.count > 1, let t = keyword(pref.title) {
                let narrowed = sameLang.filter { contains($0.title, t) }
                if !narrowed.isEmpty { sameLang = narrowed }
            }
            if let first = sameLang.first { return first }
        }

        // 2) 标题关键词：跨语言也能命中（`简体中文 (ASS)` 这种）
        if let t = keyword(pref.title) {
            let byTitle = candidates.filter { contains($0.title, t) }
            if byTitle.count == 1 { return byTitle[0] }
            if let first = byTitle.first, pref.language == nil { return first }
        }

        // 3) 序号：同一集内轨序通常稳定，作为最后兜底
        if let idx = pref.index, let hit = candidates.first(where: { $0.index == idx }) {
            return hit
        }

        return nil
    }

    /// 标题关键词：去掉括号里的格式说明（`(ASS)` / `[SRT]`）和空白，
    /// 只留「简体中文」这种主干。太长的标题直接放弃，避免误命中。
    static func keyword(_ title: String?) -> String? {
        guard let title else { return nil }
        var s = title
        for (open, close) in [("(", ")"), ("（", "）"), ("[", "]"), ("【", "】")] {
            while let a = s.range(of: open), let b = s.range(of: close, range: a.upperBound..<s.endIndex) {
                s.removeSubrange(a.lowerBound..<b.upperBound)
            }
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 24 else { return nil }
        return s
    }

    private static func contains(_ haystack: String?, _ needle: String) -> Bool {
        guard let haystack, !haystack.isEmpty else { return false }
        return haystack.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

/// 偏好存哪儿、用什么 key。
///
/// 作用域按 **剧集（SeriesId）** 记，不是按单集：
/// 一部剧里 20 集的语言配比是一致的，按集记等于每次都要重新学。
/// 电影没有 SeriesId，退回 ItemId。
enum TrackPreferenceKey {
    static let audioPrefix = "tvplayer.audio."
    static let subtitlePrefix = "tvplayer.sub."
    static let speed = "tvplayer.rate"
    static let autoNext = "tvplayer.autoNext"

    static func scope(seriesId: String?, itemId: String) -> String {
        if let s = seriesId, !s.isEmpty { return s }
        return itemId
    }

    static func audio(scope: String) -> String { audioPrefix + scope }
    static func subtitle(scope: String) -> String { subtitlePrefix + scope }
}

/// 偏好的序列化 + 存取，后端抽象成一个 `[String: String]`。
/// 生产环境用 UserDefaults 包一层；Linux 上直接喂字典就能测。
enum TrackPreferenceCodec {

    static func encode(_ pref: TrackPreference) -> String? {
        guard let data = try? JSONEncoder().encode(pref) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(_ raw: String?) -> TrackPreference? {
        guard let raw, !raw.isEmpty, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(TrackPreference.self, from: data)
    }

    /// 读 → 匹配 → 返回该选哪条（nil 表示「按服务器默认」）
    static func resolve(raw: String?, candidates: [TrackDescriptor]) -> TrackDescriptor? {
        TrackMatcher.match(decode(raw), in: candidates)
    }

    /// 用户选了某条轨，返回要写进存储的 (key 由调用方给, value)
    static func remember(_ track: TrackDescriptor) -> String? {
        encode(TrackMatcher.describe(track))
    }

    static func rememberDisabled() -> String? {
        encode(.disabledPreference)
    }
}
