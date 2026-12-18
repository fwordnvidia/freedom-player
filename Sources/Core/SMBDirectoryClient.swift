import Foundation

#if canImport(AetherBridge)
import AetherBridge
#endif

/// SMB 目录浏览结果
struct SMBDirectoryListing {
    let url: URL
    let folders: [SMBEntry]
    let videos: [DirectPlayItem]
    let supportsDirectoryListing: Bool
    let notice: String?
}

struct SMBEntry: Identifiable, Equatable, Hashable {
    var id: String { url.absoluteString }
    let name: String
    let url: URL
    let isDirectory: Bool
    let size: Int64?
}

/// SMB 目录浏览、URL 构造与外挂字幕临时下载（基于 `SMBClient` / Network.framework）
enum SMBDirectoryClient {

    static var supportsBrowsing: Bool {
        #if canImport(AetherBridge)
        return true
        #else
        return false
        #endif
    }

    static func buildSMBURL(baseURL: URL, username: String, password: String) -> URL {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        comps.scheme = "smb"
        let u = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !u.isEmpty {
            comps.user = u
            if !password.isEmpty {
                comps.password = password
            }
        }
        return comps.url ?? baseURL
    }

    static func childURL(parent: URL, name: String) -> URL {
        parent.appendingPathComponent(name, isDirectory: false)
    }

    static func listDirectory(source: SavedMediaSource,
                              password: String,
                              directoryURL: URL) async throws -> SMBDirectoryListing {
        let authURL = buildSMBURL(baseURL: directoryURL, username: source.username, password: password)

        #if canImport(AetherBridge)
        guard let parsed = MediaSourceStore.parseSMBDirectoryURL(directoryURL) else {
            throw NSError(domain: "SMB", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: L10n.t("无效的 SMB 目录地址", "Invalid SMB directory URL")])
        }

        return try await withAuthenticatedClient(
            host: parsed.host,
            port: parsed.port,
            username: source.username,
            password: password
        ) { client in
            guard let share = parsed.share else {
                let shares = try await client.listShares()
                let folders: [SMBEntry] = shares
                    .filter { s in
                        !s.name.isEmpty
                            && !s.name.hasSuffix("$")
                            && !s.type.contains(.ipc)
                            && !s.type.contains(.printQueue)
                            && !s.type.contains(.device)
                            && !s.type.contains(.special)
                    }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    .map { s in
                        SMBEntry(
                            name: s.name,
                            url: directoryURL.appendingPathComponent(s.name, isDirectory: true),
                            isDirectory: true,
                            size: nil
                        )
                    }
                return SMBDirectoryListing(
                    url: directoryURL,
                    folders: folders,
                    videos: [],
                    supportsDirectoryListing: true,
                    notice: folders.isEmpty ? L10n.t("该 SMB 服务器上未发现可浏览的共享目录。", "No browsable SMB shares found on this server.") : nil
                )
            }

            try await client.connectShare(share)
            let rawEntries = try await client.listDirectory(path: parsed.subpath)
            let visible = rawEntries.filter { entry in
                let name = entry.name
                return !name.isEmpty
                    && name != "."
                    && name != ".."
                    && !name.hasPrefix(".")
                    && !name.hasSuffix("$")
                    && !entry.isHidden
                    && !entry.isSystem
            }

            let folders: [SMBEntry] = visible
                .filter { $0.isDirectory }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .map { entry in
                    SMBEntry(
                        name: entry.name,
                        url: directoryURL.appendingPathComponent(entry.name, isDirectory: true),
                        isDirectory: true,
                        size: nil
                    )
                }

            let files = visible.filter { !$0.isDirectory }
            let subFiles = files.filter {
                WebDAVProtocol.subtitleExtensions.contains(($0.name as NSString).pathExtension.lowercased())
            }
            let videoEntries = files.filter {
                WebDAVProtocol.videoExtensions.contains(($0.name as NSString).pathExtension.lowercased())
            }
            let folderTitle = directoryURL.lastPathComponent == "/" ? source.name : directoryURL.lastPathComponent

            let videos: [DirectPlayItem] = videoEntries.map { v in
                let vStem = (v.name as NSString).deletingPathExtension.lowercased()
                let subs: [DirectSubtitleFile] = subFiles.compactMap { sub in
                    let sStem = (sub.name as NSString).deletingPathExtension.lowercased()
                    guard sStem == vStem
                            || sStem.hasPrefix(vStem + ".")
                            || sStem.hasPrefix(vStem + "_")
                            || sStem.hasPrefix(vStem + "-") else {
                        return nil
                    }
                    let subURL = authURL.appendingPathComponent(sub.name, isDirectory: false)
                    return DirectSubtitleFile(
                        id: subURL.absoluteString,
                        title: sub.name,
                        url: subURL,
                        format: (sub.name as NSString).pathExtension.lowercased()
                    )
                }
                let fileURL = authURL.appendingPathComponent(v.name, isDirectory: false)
                return DirectPlayItem.fromRemoteFile(
                    sourceId: source.id,
                    sourceKind: .smb,
                    fileName: v.name,
                    fileURL: fileURL,
                    fileSize: Int64(v.size),
                    subtitles: subs,
                    folderTitle: folderTitle
                )
            }

            return SMBDirectoryListing(
                url: directoryURL,
                folders: folders,
                videos: DirectPlayItem.sortedPlaylist(videos),
                supportsDirectoryListing: true,
                notice: nil
            )
        }
        #else
        let ext = directoryURL.pathExtension.lowercased()
        if WebDAVProtocol.videoExtensions.contains(ext) {
            let item = DirectPlayItem.fromRemoteFile(
                sourceId: source.id,
                sourceKind: .smb,
                fileName: directoryURL.lastPathComponent,
                fileURL: authURL,
                folderTitle: source.name
            )
            return SMBDirectoryListing(
                url: directoryURL,
                folders: [],
                videos: [item],
                supportsDirectoryListing: false,
                notice: nil
            )
        }
        return SMBDirectoryListing(
            url: directoryURL,
            folders: [],
            videos: [],
            supportsDirectoryListing: false,
            notice: L10n.t(
                "当前构建未包含 SMBClient，可在上方输入相对文件名（如 Movie.mkv）或完整 smb:// 文件直链。",
                "SMB browsing is unavailable in this build. Enter a relative file path (e.g. Movie.mkv) or full smb:// URL above."
            )
        )
        #endif
    }

    #if canImport(AetherBridge)
    /// 下载 SMB 外挂字幕到临时本地文件（供 AetherEngine 以 `file://` 加载）
    static func downloadToTemporaryFile(smbURL: URL) async throws -> URL {
        let parsed = try SMBURL.parse(smbURL.absoluteString)
        guard let host = parsed.server.host, !host.isEmpty else {
            throw NSError(domain: "SMB", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: L10n.t("SMB 字幕地址缺少主机名", "Missing host in SMB subtitle URL")])
        }
        let port = parsed.server.port ?? 445
        let data = try await withAuthenticatedClient(
            host: host,
            port: port,
            username: parsed.user,
            password: parsed.password
        ) { client in
            try await client.connectShare(parsed.share)
            return try await client.download(path: parsed.path)
        }

        let ext = (parsed.path as NSString).pathExtension
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FreedomSMBSubtitles", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let keyHash = Data(smbURL.absoluteString.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .prefix(24)
        let filename = ext.isEmpty ? "sub_\(keyHash)" : "sub_\(keyHash).\(ext)"
        let localURL = dir.appendingPathComponent(filename)
        try data.write(to: localURL, options: .atomic)
        return localURL
    }

    private static func withAuthenticatedClient<T>(
        host: String,
        port: Int,
        username: String,
        password: String,
        _ body: (SMBClient) async throws -> T
    ) async throws -> T {
        let client = SMBClient(host: host, port: port)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let account: String? = trimmedUser.isEmpty ? nil : trimmedUser
        let secret: String? = password.isEmpty ? nil : password

        do {
            do {
                try await client.login(username: account ?? "guest", password: secret)
            } catch where account == nil {
                try await client.login(username: nil, password: nil)
            }
            let result = try await body(client)
            _ = try? await client.logoff()
            client.session.disconnect()
            return result
        } catch {
            _ = try? await client.logoff()
            client.session.disconnect()
            throw error
        }
    }
    #endif
}
