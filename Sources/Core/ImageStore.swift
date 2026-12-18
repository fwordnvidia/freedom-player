import Foundation
import UIKit

/// 海报图内存缓存 + 在途请求去重。
///
/// 为什么必须自己写：
///   1) `AsyncImage` 每次视图重建都会重新发一次请求。Jellyfin 的图片响应**不带
///      `Cache-Control`**，`URLCache` 因此基本不命中 —— 上下滚一遍，同一张海报
///      被反复下载；离屏再回来还要再下一次。
///   2) 每次拿到 `UIImage(data:)` 都是一次 JPEG 解码，且是在渲染线程上做的。
///      20 张卡片同时解码就是明确的主线程卡顿。
///
/// 这个 store 做两件事：内存里留 `UIImage`（带 cost 上限，系统会自动回收），
/// 同一个 URL 的并发请求只发一次（in-flight 去重）。
final class ImageStore: @unchecked Sendable {

    static let shared = ImageStore()

    private let cache: NSCache<NSURL, UIImage>
    private var inflight: [NSURL: Task<UIImage?, Never>] = [:]
    private let lock = NSLock()

    private init() {
        cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 240
        cache.totalCostLimit = 96 * 1024 * 1024
    }

    func cached(_ url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    func image(for url: URL) async -> UIImage? {
        let key = url as NSURL

        lock.lock()
        if let hit = cache.object(forKey: key) {
            lock.unlock()
            return hit
        }
        if let running = inflight[key] {
            lock.unlock()
            return await running.value
        }
        let task = Task<UIImage?, Never> {
            var request = URLRequest(url: url)
            request.timeoutInterval = 25
            guard let (data, _) = try? await URLSession.shared.data(for: request) else {
                return nil
            }
            return UIImage(data: data)
        }
        inflight[key] = task
        lock.unlock()

        let image = await task.value

        lock.lock()
        inflight[key] = nil
        lock.unlock()

        if let image {
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            cache.setObject(image, forKey: key, cost: cost)
        }
        return image
    }
}
