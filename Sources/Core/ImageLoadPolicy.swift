import Foundation

/// 网络状况的粗分类。
///
/// 映射关系（UI 层从 `NWPathMonitor` 读，这里只定义语义）：
/// ```text
/// !path.isSatisfied                          → offline
/// path.isExpensive || path.isConstrained     → constrained   （蜂窝 / 低数据模式）
/// 其余                                        → normal
/// ```
enum NetworkQuality: String, CaseIterable {
    case unknown
    case offline
    case constrained
    case normal
}

/// 这一张图该走哪条路
enum ImageTier: String, Equatable {
    /// 内存或磁盘命中，直接给，不发请求
    case cached
    /// 离线且没缓存，给占位图，不发请求
    case placeholder
    /// 弱网：只要缩略图
    case lowRes
    /// 正常网络：正常图
    case fullRes
}

struct ImageLoadPlan: Equatable {
    let tier: ImageTier
    /// 请求超时（秒）。`cached` / `placeholder` 是 0，因为它们不发请求。
    let timeout: TimeInterval
    let allowsNetwork: Bool
    /// 传给 Jellyfin 的 `maxWidth`（0 = 不限制）
    let maxPixelWidth: Int
    let allowsRetry: Bool
}

/// 弱网下的图片加载策略。
///
/// 原来只有一个 `URLCache` 容量设置，等于「不管网络怎么样都去要原图」。
/// 弱网时的实际表现：一排海报同时发请求，每个都要等十几秒，整页转圈。
///
/// 这里的规则很短，但每一条都能断言：
///   - 内存命中 → 根本不该产生请求
///   - 离线 + 有磁盘缓存 → 用缓存（`URLCache` 会自己回，这里只是别设超时去等）
///   - 离线 + 没缓存 → 占位图，别让 UI 一直转
///   - 弱网 → 只要 400px 的缩略图，超时压到 6 秒，失败不重试
///   - 正常 → 原图，15 秒超时，允许重试
enum ImageLoadPolicy {

    static let lowResPixelWidth = 400
    static let normalTimeout: TimeInterval = 15
    static let constrainedTimeout: TimeInterval = 6

    static func plan(quality: NetworkQuality,
                     hasMemoryCache: Bool,
                     hasDiskCache: Bool,
                     wantsLarge: Bool) -> ImageLoadPlan {
        // 内存命中永远是最快的，跟网络无关
        if hasMemoryCache {
            return ImageLoadPlan(tier: .cached, timeout: 0, allowsNetwork: false,
                                 maxPixelWidth: 0, allowsRetry: false)
        }

        switch quality {
        case .offline:
            if hasDiskCache {
                return ImageLoadPlan(tier: .cached, timeout: 0, allowsNetwork: false,
                                     maxPixelWidth: 0, allowsRetry: false)
            }
            return ImageLoadPlan(tier: .placeholder, timeout: 0, allowsNetwork: false,
                                 maxPixelWidth: 0, allowsRetry: false)

        case .constrained:
            if hasDiskCache {
                return ImageLoadPlan(tier: .cached, timeout: 0, allowsNetwork: false,
                                     maxPixelWidth: 0, allowsRetry: false)
            }
            return ImageLoadPlan(tier: .lowRes, timeout: constrainedTimeout,
                                 allowsNetwork: true, maxPixelWidth: lowResPixelWidth,
                                 allowsRetry: false)

        case .normal, .unknown:
            // 缩略图位（海报墙里的小图）本来就不需要原图，顺手压一下
            let width = wantsLarge ? 0 : lowResPixelWidth
            return ImageLoadPlan(tier: .fullRes, timeout: normalTimeout,
                                 allowsNetwork: true, maxPixelWidth: width,
                                 allowsRetry: true)
        }
    }

    /// 弱网下这一屏要不要延后加载（首屏先出 6 张够了）
    static func firstScreenBatch(quality: NetworkQuality) -> Int {
        switch quality {
        case .offline:     return 0
        case .constrained: return 6
        case .normal:      return 20
        case .unknown:     return 12
        }
    }
}

/// 同一个 URL 连续失败就冷却一阵子，别让整页反复转圈。
///
/// 场景：服务器上某张海报 404 了（媒体库刚扫描过、文件被删），
/// 每次滚到那一格都会再请求一次、再失败一次。有这张表就安静了。
struct ImageFailureTracker {
    /// 连续失败几次进冷却
    var maxFailures: Int = 2
    /// 冷却时长
    var cooldown: TimeInterval = 60

    private var state: [String: (count: Int, last: Date)] = [:]

    mutating func recordFailure(_ key: String, at now: Date) {
        let count = (state[key]?.count ?? 0) + 1
        state[key] = (count, now)
    }

    mutating func recordSuccess(_ key: String) {
        state.removeValue(forKey: key)
    }

    func shouldSkip(_ key: String, at now: Date) -> Bool {
        guard let entry = state[key], entry.count >= maxFailures else { return false }
        return now.timeIntervalSince(entry.last) < cooldown
    }

    var trackedCount: Int { state.count }

    /// 冷却过期 / 太久没动的清掉，免得字典无限长
    mutating func prune(now: Date, olderThan: TimeInterval = 3600) {
        state = state.filter { now.timeIntervalSince($0.value.last) < olderThan }
    }
}
