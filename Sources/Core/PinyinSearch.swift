import Foundation

/// 拼音首字母搜索。
///
/// 电视遥控器上打中文很痛苦，实际用法是敲首字母：
/// ```text
/// bunny → Big Buck Bunny
/// nh    → 你好，李焕英
/// ```
/// 服务器（Jellyfin 12.4）**完全不认拼音**，`searchTerm=sbpk` 返回 0 条。
/// 所以这条路只能在客户端做：把条目名转成首字母串，在本地比。
///
/// 表在 `PinyinTable.swift`（由 `scripts/gen-pinyin-table.py` 生成，20506 个码位）。
enum PinyinSearch {

    /// 汉字串 → 拼音首字母串。非汉字（数字、英文、标点）全部跳过。
    /// "Big Buck Bunny" → 通用剧名
    static func initials(of text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            if let c = PinyinTable.firstLetter(of: scalar) {
                out.append(c)
            }
        }
        return out
    }

    /// 查询串归一化：去首尾空白、转小写、去掉空格和常见标点。
    /// 遥控器输入时用户可能打「动画 朋克」，中间那个空格不该影响匹配。
    static func normalize(_ s: String) -> String {
        let dropped: Set<Character> = [" ", "\t", "　", "·", "・", ":", "：", "-", "_", ".", "，", ","]
        return String(s.lowercased().filter { !dropped.contains($0) })
    }

    /// 是不是纯 ASCII 字母（决定要不要走拼音这条路）
    static func isAsciiLetters(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        return s.unicodeScalars.allSatisfy { $0 >= "a" && $0 <= "z" }
    }

    /// 这条文本能不能被这个查询命中。
    ///
    /// 两条路都试：
    ///   1. 原文子串（打「动画」直接命中）
    ///   2. 查询是纯字母时，跟首字母串比（打「sbpk」也能命中）
    static func matches(query: String, text: String) -> Bool {
        let q = normalize(query)
        guard !q.isEmpty else { return true }
        let t = normalize(text)
        guard !t.isEmpty else { return false }
        if t.contains(q) { return true }
        guard isAsciiLetters(q) else { return false }
        return initials(of: t).contains(q)
    }

    /// 在候选里找能命中的条目。`fields` 决定拿哪几个属性参与匹配
    /// （剧集要同时看 `SeriesName`，否则搜「动画」找不到里面的单集）。
    static func filter(_ items: [JFItem], query: String) -> [JFItem] {
        let q = normalize(query)
        guard !q.isEmpty else { return [] }
        return items.filter { item in
            if matches(query: q, text: item.Name) { return true }
            if let series = item.SeriesName, matches(query: q, text: series) { return true }
            return false
        }
    }

    /// 高亮用：原文里命中的区间。拼音命中的返回 nil（没有可高亮的字符）。
    static func highlightRange(query: String, text: String) -> Range<String.Index>? {
        let q = normalize(query)
        guard !q.isEmpty else { return nil }
        return text.lowercased().range(of: q)
    }
}
