import Foundation
#if canImport(Security)
import Security
#endif

/// token 存在哪儿。抽成协议是为了能在 Linux / 单元测试里替换成内存实现。
protocol TokenStore: AnyObject {
    func string(forKey key: String) -> String?
    func set(_ value: String, forKey key: String)
    func remove(_ key: String)
}

/// Apple 平台：Keychain（`kSecClassGenericPassword`）。
/// 以前 token 明文躺在 `@AppStorage`（UserDefaults）里，任何能读容器目录的东西都能拿走。
final class KeychainTokenStore: TokenStore {
    private let service: String

    init(service: String = "com.yg.tvplayer.credentials") {
        self.service = service
    }

    private func baseQuery(_ key: String) -> [String: Any] {
        #if canImport(Security)
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: key]
        #else
        return [:]   // Linux 没有 Security 模块；这一份实现只在 Apple 平台生效
        #endif
    }

    func string(forKey key: String) -> String? {
        #if canImport(Security)
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
        #else
        return nil
        #endif
    }

    func set(_ value: String, forKey key: String) {
        #if canImport(Security)
        let data = Data(value.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            // 电视重启后、用户还没解锁时也要能读（Apple TV 本来就没有锁屏）
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        var query = baseQuery(key)
        if SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess {
            SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        } else {
            query.merge(attributes) { _, new in new }
            SecItemAdd(query as CFDictionary, nil)
        }
        #endif
    }

    func remove(_ key: String) {
        #if canImport(Security)
        SecItemDelete(baseQuery(key) as CFDictionary)
        #endif
    }
}

/// 内存实现：单元测试 / Linux 用
final class MemoryTokenStore: TokenStore {
    private var storage: [String: String] = [:]

    func string(forKey key: String) -> String? { storage[key] }
    func set(_ value: String, forKey key: String) { storage[key] = value }
    func remove(_ key: String) { storage.removeValue(forKey: key) }
}

/// 一次性迁移：把老版本留在 UserDefaults 里的明文 token 搬进 Keychain。
/// 设计成纯函数，方便断言（不改全局状态，返回值告诉调用方要不要删明文）。
enum TokenMigration {
    /// 返回真正发生过迁移的 key
    @discardableResult
    static func run(from defaults: [String: Any], to store: TokenStore, keys: [String]) -> [String] {
        var migrated: [String] = []
        for key in keys {
            guard let legacy = defaults[key] as? String, !legacy.isEmpty else { continue }
            if store.string(forKey: key) == nil {
                store.set(legacy, forKey: key)
            }
            migrated.append(key)   // 无论 Keychain 里有没有，UserDefaults 里的明文都该删
        }
        return migrated
    }
}
