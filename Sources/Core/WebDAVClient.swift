import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// WebDAV 目录浏览结果
struct WebDAVDirectoryListing {
    let url: URL
    let folders: [WebDAVEntry]
    let videos: [DirectPlayItem]
    let otherFiles: [WebDAVEntry]
    let folderPosterURL: URL?
}

/// 异步 WebDAV 客户端（基于 URLSession + WebDAVProtocol）
final class WebDAVClient {
    let source: SavedMediaSource
    let password: String
    private let session: URLSession

    init(source: SavedMediaSource, password: String, session: URLSession? = nil) {
        self.source = source
        self.password = password
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 15
            cfg.waitsForConnectivity = true
            self.session = URLSession(configuration: cfg)
        }
    }

    var authHeaders: [String: String] {
        guard let h = WebDAVProtocol.basicAuthHeader(username: source.username, password: password) else {
            return [:]
        }
        return ["Authorization": h]
    }

    func testConnection() async throws {
        guard let base = source.normalizedURL else {
            throw URLError(.badURL)
        }
        _ = try await listDirectory(at: base)
    }

    func listDirectory(at directoryURL: URL) async throws -> WebDAVDirectoryListing {
        let req = WebDAVProtocol.propfindRequest(
            url: directoryURL,
            username: source.username,
            password: password
        )
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse {
            guard (200..<300).contains(http.statusCode) || http.statusCode == 207 else {
                let msg: String
                switch http.statusCode {
                case 401, 403: msg = L10n.t("WebDAV 认证失败（HTTP \(http.statusCode)），请检查用户名与密码", "WebDAV authentication failed (HTTP \(http.statusCode)). Check username and password.")
                case 404: msg = L10n.t("目录不存在（HTTP 404）", "Directory not found (HTTP 404)")
                case 405: msg = L10n.t("服务器未开启 WebDAV PROPFIND（HTTP 405）", "WebDAV PROPFIND is not enabled on server (HTTP 405)")
                default: msg = L10n.t("WebDAV 请求失败（HTTP \(http.statusCode)）", "WebDAV request failed (HTTP \(http.statusCode))")
                }
                throw NSError(domain: "WebDAV", code: http.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: msg])
            }
        }

        let entries = WebDAVProtocol.parseMultistatus(data: data, requestURL: directoryURL)
        let folders = entries.filter { $0.isDirectory }
        let headers = authHeaders
        let posterEntry = WebDAVProtocol.folderPoster(in: entries)
        let posterURL = posterEntry.flatMap { WebDAVProtocol.resolveURL(href: $0.href, baseURL: directoryURL) }
        let folderTitle = directoryURL.lastPathComponent == "/" ? source.name : directoryURL.lastPathComponent

        let rawVideos = entries.filter { $0.isVideo }
        let videoItems: [DirectPlayItem] = rawVideos.compactMap { video in
            guard let videoURL = WebDAVProtocol.resolveURL(href: video.href, baseURL: directoryURL) else {
                return nil
            }
            let matchedSubs: [DirectSubtitleFile] = WebDAVProtocol.matchingSubtitles(for: video, in: entries)
                .compactMap { sub in
                    guard let subURL = WebDAVProtocol.resolveURL(href: sub.href, baseURL: directoryURL) else {
                        return nil
                    }
                    return DirectSubtitleFile(
                        id: sub.path,
                        title: sub.name,
                        url: subURL,
                        headers: headers,
                        format: sub.fileExtension
                    )
                }

            return DirectPlayItem.fromRemoteFile(
                sourceId: source.id,
                sourceKind: .webdav,
                fileName: video.name,
                fileURL: videoURL,
                headers: headers,
                fileSize: video.size,
                subtitles: matchedSubs,
                folderPosterURL: posterURL,
                folderTitle: folderTitle
            )
        }

        let sortedVideos = DirectPlayItem.sortedPlaylist(videoItems)
        let others = entries.filter { !$0.isDirectory && !$0.isVideo && !$0.isSubtitle && !$0.isImage }

        return WebDAVDirectoryListing(
            url: directoryURL,
            folders: folders,
            videos: sortedVideos,
            otherFiles: others,
            folderPosterURL: posterURL
        )
    }
}
