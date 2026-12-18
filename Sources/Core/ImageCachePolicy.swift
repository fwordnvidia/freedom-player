import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 图片缓存的容量与落盘位置。
///
/// 实测（Jellyfin 12.4，2026-11-04）：带 `?tag=` 的图片响应头是
/// ```text
/// Cache-Control: public, max-age=31536000, immutable
/// ETag: "07b133a59fa058c61f316a746a48e987"
/// ```
/// 不带 tag 时只有 `Cache-Control: public`（只能靠启发式缓存）。
/// 也就是说 **`posterImageURL` / `heroImageURL` 生成的 URL 天生可长期缓存**，
/// 缺的只是客户端那边把 `URLCache.shared` 的容量调大（默认磁盘只有几十 MB，海报一多就被挤掉）。
enum ImageCachePolicy {
    /// 内存 64 MB / 磁盘 512 MB：一个 4K 海报 ≈ 200–500 KB，512 MB 够放一千多张
    static let memoryBytes = 64 * 1024 * 1024
    static let diskBytes = 512 * 1024 * 1024

    /// caches 目录下专门给图片用一层，方便用户/我们在设置页里「清空缓存」
    static func cacheDirectory() -> URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        return base.appendingPathComponent("JellyfinImages", isDirectory: true)
    }

    /// 安装成全局 URLCache。`AsyncImage` 用的是 `URLSession.shared`，它读的就是 `URLCache.shared`，
    /// 所以这一行能让全 App 的 `AsyncImage` 都吃到磁盘缓存，不需要改任何视图。
    @discardableResult
    static func install() -> URLCache {
        let cache: URLCache
        if let dir = cacheDirectory() {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            #if canImport(FoundationNetworking) && !canImport(Darwin)
            // Linux 的 URLCache 只有 diskPath 这一个初始化器
            cache = URLCache(memoryCapacity: memoryBytes, diskCapacity: diskBytes,
                             diskPath: dir.path)
            #else
            cache = URLCache(memoryCapacity: memoryBytes, diskCapacity: diskBytes, directory: dir)
            #endif
        } else {
            cache = URLCache(memoryCapacity: memoryBytes, diskCapacity: diskBytes,
                             diskPath: "JellyfinImages")
        }
        URLCache.shared = cache
        return cache
    }

    /// 设置页里的「清空图片缓存」
    static func clear() {
        URLCache.shared.removeAllCachedResponses()
        if let dir = cacheDirectory() {
            try? FileManager.default.removeItem(at: dir)
        }
    }
}
