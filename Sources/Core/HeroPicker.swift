import Foundation

/// 首页顶部大图挑哪一条。
///
/// 原来的规则是一行：
/// ```swift
/// hero = rr.first ?? ll.first
/// ```
/// 两个问题：
///   1. `rr.first`（继续观看第一条）不一定适合当封面——它可能只有竖版海报，
///      在 4K 屏上铺满会糊成一片
///   2. 没有继续观看时，`ll.first` 是"最新添加"的第一条，很可能是一条单集，
///      标题是「0+2=1」这种，放在首页正中很奇怪
///
/// 现在按「能不能撑起一屏」打分。
enum HeroPicker {

    /// 能不能当横版大图。`heroImageURL` 用的是 Backdrop，没有它就只能放大竖海报。
    static func hasBackdrop(_ item: JFItem) -> Bool {
        !(item.BackdropImageTags?.isEmpty ?? true)
    }

    /// 有没有简介。Hero 右侧那块文字不能空着。
    static func hasOverview(_ item: JFItem) -> Bool {
        !(item.Overview?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    /// 打分：越高越适合当封面
    static func score(_ item: JFItem) -> Int {
        var s = 0
        if hasBackdrop(item) { s += 100 }        // 横图最重要，权重压过其它一切
        if hasOverview(item) { s += 40 }
        switch item.itemType {
        case "Movie", "Series": s += 20          // 剧/电影比单集更适合当封面
        case "BoxSet":          s += 10
        default:                break            // Episode / Video 不加分
        }
        if item.ProductionYear != nil { s += 5 }
        return s
    }

    /// 同分时保留原顺序（稳定排序），否则每次刷新首页封面都在跳
    static func best(_ items: [JFItem]) -> JFItem? {
        var bestItem: JFItem?
        var bestScore = Int.min
        for item in items {
            let s = score(item)
            if s > bestScore {
                bestItem = item
                bestScore = s
            }
        }
        return bestItem
    }

    /// 首页大图：继续观看优先，但只在它"撑得起一屏"的时候。
    ///
    /// 三层退化：
    ///   - 继续观看里有横图 → 用它（用户正在看的东西最有资格当封面）
    ///   - 继续观看全是竖版海报，但最新添加里有横图 → 用最新添加
    ///   - 两边都没有横图 → 还是用继续观看（宁可糊一点，也别放着用户正在看的剧不管）
    static func pick(resume: [JFItem], latest: [JFItem]) -> JFItem? {
        if let r = best(resume) {
            if hasBackdrop(r) { return r }
            if let l = best(latest), hasBackdrop(l) { return l }
            return r
        }
        return best(latest)
    }

    /// 给 UI 的说明（排障时能看出为什么挑了这一条）
    static func reason(_ item: JFItem) -> String {
        var parts: [String] = []
        parts.append(hasBackdrop(item) ? L10n.t("有横图", "Backdrop") : L10n.t("只有竖图", "Poster only"))
        parts.append(hasOverview(item) ? L10n.t("有简介", "Overview") : L10n.t("无简介", "No overview"))
        parts.append(item.itemType ?? L10n.t("未知类型", "Unknown"))
        return parts.joined(separator: " · ")
    }
}
