import Foundation

/// 图片缓存键。
///
/// 参考 Swiftfin 的做法（`ImagePipeline.cacheKey(for:)`）：
///
/// ```swift
/// // 去掉 host，只留 path + query；maxWidth 单独剥出来做后缀
/// let urlSHA = newURL.pathAndQuery.sha1
/// return maxWidth.map { urlSHA + "-\($0)" } ?? urlSHA
/// ```
///
/// 为什么要这么绕：
///   1. **Jellyfin 的图片 URL 里已经有 `tag`**（内容哈希），所以 path+query 本身就唯一，
///      host 只是「从哪个地址访问」，不该影响缓存命中 —— 家里的服务器换 IP、
///      或者内外网两个地址，同一张海报不该缓存两份
///   2. **maxWidth 决定的是缩略图尺寸**，同一张图的不同尺寸必须分开存，
///      否则海报墙上拿了 400px 的图，详情页再要 1000px 时会命中那张糊的
///   3. 纯 `URL.hashValue` 每次进程启动都不一样（Swift 的 hash 带随机种子），
///      不能用来做持久化键 —— 这里用 FNV-1a，稳定且够用（不是加密场景）
enum ImageCacheKey {

    /// `maxWidth` 从 query 里剥出来当后缀，不参与主哈希
    static let widthParam = "maxWidth"

    /// 缓存键；URL 没有 path 时返回 nil
    static func key(for url: URL) -> String? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        guard !comps.path.isEmpty else { return nil }

        var width: String?
        var kept: [URLQueryItem] = []
        for item in comps.queryItems ?? [] {
            if item.name == widthParam {
                width = item.value
            } else {
                kept.append(item)
            }
        }

        // 排序：同一个 URL 的参数顺序不同不该产生不同键
        let query = kept
            .sorted { $0.name == $1.name ? ($0.value ?? "") < ($1.value ?? "") : $0.name < $1.name }
            .map { "\($0.name)=\($0.value ?? "")" }
            .joined(separator: "&")

        let base = query.isEmpty ? comps.path : "\(comps.path)?\(query)"
        let digest = fnv1a(base)
        guard let width, !width.isEmpty else { return digest }
        return "\(digest)-\(width)"
    }

    /// FNV-1a 64 位，输出 16 进制。稳定、无依赖、够快。
    static func fnv1a(_ s: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in s.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    /// 同一个键在内存与磁盘上一致 —— 两处都用这个函数生成，不要各写一份
    static func diskName(for url: URL) -> String? {
        key(for: url)
    }
}
