import Foundation

/// 搜索结果的排序与输入归一化。
///
/// 实测（Jellyfin 12.4，`searchTerm=动画`）：
/// ```text
/// GET /Users/{uid}/Items?searchTerm=动画&Recursive=true    → TotalRecordCount = 1（只有 Series）
/// GET /Search/Hints?searchTerm=动画&userId=&limit=5        → 1 条 Series
/// GET /Users/{uid}/Items?searchTerm=                     → 200 + 全库前 60 条
/// ```
/// 也就是说「集标题里含关键词」才会把 Episode 带进来 —— 这台库里集名叫
/// 「0+2=1」「记忆留痕」，不含"动画"，所以没混。但一旦集名叫
/// 「Big Buck Bunny 第 1 集」，结果就是 1 部剧 + N 条单集混排，
/// 而服务器**不保证**把剧集排在前面（返回顺序由 Lucene 打分决定）。
/// 所以下面这套按类型分组的排序是防御性的，不是当前数据凑巧需要。
enum SearchRanking {

    /// 条目类型权重：越小越靠前
    static func weight(_ itemType: String?) -> Int {
        switch itemType {
        case "Series":  return 0
        case "Movie":   return 1
        case "BoxSet":  return 2
        case "Video":   return 3
        case "Episode": return 4
        default:        return 5
        }
    }

    /// 稳定排序：类型分组优先，同组内保持服务器给的顺序。
    /// 同类型同名的两条（多版本）不重排 —— 重排会导致每次搜索顺序都不一样。
    static func rank(_ items: [JFItem]) -> [JFItem] {
        items.enumerated()
            .sorted { lhs, rhs in
                let l = weight(lhs.element.itemType)
                let r = weight(rhs.element.itemType)
                if l != r { return l < r }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// 去掉首尾空白；空串返回 nil。
    /// 服务器对 `searchTerm=` 的响应是 **200 + 全库前 60 条**（实测），
    /// 所以"空查询"必须由我们拦下来，不能指望它报错。
    static func normalize(_ term: String) -> String? {
        let t = term.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// 输入去抖窗口（秒）。遥控器上逐字输入时每次都发请求没有意义。
    static let debounceSeconds: Double = 0.4

    /// 结果里有没有"能直接播"的条目 —— 决定 UI 上要不要显示空状态
    static func hasPlayable(_ items: [JFItem]) -> Bool {
        items.contains { $0.isPlayable }
    }
}
