import Foundation

/// 支持的媒体源类型（服务器型 + 直连文件协议型）
enum MediaSourceKind: String, Codable, CaseIterable, Identifiable {
    case jellyfin
    case emby
    case webdav
    case smb
    case directURL

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .jellyfin: return "Jellyfin"
        case .emby: return "Emby"
        case .webdav: return "WebDAV"
        case .smb: return L10n.t("SMB 共享", "SMB Share")
        case .directURL: return L10n.t("网络直链", "Direct URL")
        }
    }

    var systemImage: String {
        switch self {
        case .jellyfin: return "play.tv"
        case .emby: return "tv.circle"
        case .webdav: return "externaldrive.connected.to.line.below"
        case .smb: return "server.rack"
        case .directURL: return "link"
        }
    }

    var isFolderBrowserSource: Bool {
        self == .webdav || self == .smb
    }

    var isMediaServer: Bool {
        self == .jellyfin || self == .emby
    }
}

/// 保存的一条媒体源配置（密码/凭据不落 UserDefaults，统一存 Keychain TokenStore）
struct SavedMediaSource: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var kind: MediaSourceKind
    var name: String
    var baseURL: String
    var username: String
    var shareName: String?
    var rootPath: String?
    var lastUsedAt: Date?

    init(id: String = UUID().uuidString,
         kind: MediaSourceKind,
         name: String,
         baseURL: String,
         username: String = "",
         shareName: String? = nil,
         rootPath: String? = nil,
         lastUsedAt: Date? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.baseURL = baseURL
        self.username = username
        self.shareName = shareName
        self.rootPath = rootPath
        self.lastUsedAt = lastUsedAt
    }

    /// 规范化后的访问地址（补全协议头 / 去掉多余尾部斜杠）
    var normalizedURL: URL? {
        let raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        switch kind {
        case .smb:
            var hostPart = raw
            if hostPart.lowercased().hasPrefix("smb://") {
                hostPart = String(hostPart.dropFirst(6))
            }
            hostPart = hostPart.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            var pathComponents: [String] = []
            if let share = shareName?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), !share.isEmpty {
                pathComponents.append(share)
            }
            if let root = rootPath?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), !root.isEmpty {
                pathComponents.append(root)
            }
            let tail = pathComponents.isEmpty ? "" : "/" + pathComponents.joined(separator: "/")
            return URL(string: "smb://\(hostPart)\(tail)")
        case .webdav, .jellyfin, .emby:
            var str = raw
            if !str.contains("://") {
                str = "http://\(str)"
            }
            if kind == .webdav, let root = rootPath?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), !root.isEmpty {
                if !str.hasSuffix("/") { str += "/" }
                str += root
            }
            return URL(string: str)
        case .directURL:
            return URL(string: raw)
        }
    }

    var hostLabel: String {
        if let u = normalizedURL, let h = u.host, !h.isEmpty {
            if let port = u.port { return "\(h):\(port)" }
            return h
        }
        return baseURL
    }
}

/// 已保存媒体源的持久化仓库（可注入 UserDefaults + TokenStore，方便单元测试）
enum MediaSourceStore {
    static let storageKey = "tvplayer.mediaSources.v1"
    private static let secretPrefix = "source.secret."

    static func secretKey(for sourceId: String) -> String {
        secretPrefix + sourceId
    }

    static func load(defaults: UserDefaults = .standard) -> [SavedMediaSource] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([SavedMediaSource].self, from: data) else {
            return []
        }
        return decoded
    }

    static func save(_ sources: [SavedMediaSource], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(sources) else { return }
        defaults.set(data, forKey: storageKey)
    }

    @discardableResult
    static func upsert(_ source: SavedMediaSource,
                       password: String? = nil,
                       defaults: UserDefaults = .standard,
                       tokenStore: TokenStore = KeychainTokenStore()) -> [SavedMediaSource] {
        var list = load(defaults: defaults)
        if let idx = list.firstIndex(where: { $0.id == source.id }) {
            list[idx] = source
        } else {
            list.insert(source, at: 0)
        }
        save(list, defaults: defaults)
        if let password {
            if password.isEmpty {
                tokenStore.remove(secretKey(for: source.id))
            } else {
                tokenStore.set(password, forKey: secretKey(for: source.id))
            }
        }
        return list
    }

    @discardableResult
    static func remove(id: String,
                       defaults: UserDefaults = .standard,
                       tokenStore: TokenStore = KeychainTokenStore()) -> [SavedMediaSource] {
        var list = load(defaults: defaults)
        list.removeAll { $0.id == id }
        save(list, defaults: defaults)
        tokenStore.remove(secretKey(for: id))
        return list
    }

    static func password(for sourceId: String, tokenStore: TokenStore = KeychainTokenStore()) -> String {
        tokenStore.string(forKey: secretKey(for: sourceId)) ?? ""
    }

    @discardableResult
    static func touchLastUsed(id: String,
                              date: Date = Date(),
                              defaults: UserDefaults = .standard) -> [SavedMediaSource] {
        var list = load(defaults: defaults)
        if let idx = list.firstIndex(where: { $0.id == id }) {
            list[idx].lastUsedAt = date
            save(list, defaults: defaults)
        }
        return list
    }
}

/// 纯 Foundation 的 SMB 目录路径解析结果（供目录枚举与单元测试共用）
struct SMBPathComponents: Equatable {
    let host: String
    let port: Int
    let share: String?
    let subpath: String
}

extension MediaSourceStore {
    static func parseSMBDirectoryURL(_ url: URL) -> SMBPathComponents? {
        guard let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty else {
            return nil
        }
        let port = url.port ?? 445
        let segments = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let share = segments.first else {
            return SMBPathComponents(host: host, port: port, share: nil, subpath: "")
        }
        let subpath = segments.dropFirst().joined(separator: "/")
        return SMBPathComponents(host: host, port: port, share: share, subpath: subpath)
    }
}
