import Foundation

/// 设备标识。
///
/// Jellyfin 用 `DeviceId` 区分客户端。原来我们把它硬编码成 `"tvplayer-tv"`，
/// 这会导致几个实际问题：
///
///   1. 同一个账号在客厅和卧室两台 Apple TV 上装这个 App，服务器当成**同一台设备** ——
///      后一台开始播，前一台的会话就被顶掉，「继续观看」的位置也会互相覆盖
///   2. 服务器端的「设备」列表里永远只有一条，排障时看不出是谁在播
///   3. `TranscodingUrl` 和播放会话是按 DeviceId 关联的，两台机器会抢同一个转码任务
///
/// 正确做法：首次启动生成一个 UUID 并**持久化**，之后一直用它。
/// 不随机化（每次启动换一个会让服务器把设备列表塞满）。
enum DeviceIdentity {

    static let storageKey = "tvplayer.deviceId"

    /// 取当前设备标识；第一次调用时生成并写入
    static func current(_ defaults: UserDefaults = .standard) -> String {
        if let existing = defaults.string(forKey: storageKey),
           !existing.trimmingCharacters(in: .whitespaces).isEmpty {
            return existing
        }
        let id = UUID().uuidString
        defaults.set(id, forKey: storageKey)
        return id
    }

    /// 清掉（退出登录时不该调 —— 退出登录换的是账号，不是设备）
    static func reset(_ defaults: UserDefaults = .standard, store: TokenStore? = nil) {
        defaults.removeObject(forKey: storageKey)
        store?.remove(storageKey)
    }

    /// App 实际调用的版本：**Keychain 优先**。
    ///
    /// 起因（2026-11-05 实测）：从 atvloadly 重推 ipa 是「卸载 + 重装」，App 容器的
    /// UserDefaults 被整个清空 → deviceId 重新生成；同时 Keychain 里的旧 token 还在，
    /// 服务端却已经不认它了（ApiKeys/Devices 表里查不到这台设备）。
    /// 两个后果叠在一起就是：一进首页并发请求全部 401，弹窗糊满屏幕，连设置都进不去。
    ///
    /// 把 deviceId 也放进 Keychain（同一签名下重装保留），设备标识就稳定了；
    /// UserDefaults 保留一份做排障线索。Linux 上 Keychain 是空实现，自动退回原行为。
    static func persistent(store: TokenStore = KeychainTokenStore(),
                           defaults: UserDefaults = .standard) -> String {
        if let saved = store.string(forKey: storageKey),
           !saved.trimmingCharacters(in: .whitespaces).isEmpty {
            defaults.set(saved, forKey: storageKey)
            return saved
        }
        let id = current(defaults)        // 老版本只写过 UserDefaults，这里顺带迁移
        store.set(id, forKey: storageKey)
        return id
    }

    /// 给服务器看的设备名（Jellyfin 的设备列表里显示这个）
    static func deviceName() -> String {
        #if os(tvOS)
        return "Apple TV"
        #else
        return "Freedom Player"
        #endif
    }
}
