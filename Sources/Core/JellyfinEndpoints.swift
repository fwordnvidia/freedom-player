import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 纯函数式的请求构造器：不碰网络、不碰状态，方便单独测试。
/// 认证矩阵（实测于 Jellyfin 12.4）：
///   - API 端点（Users/*/Items、Views、PlaybackInfo）只认 `Authorization: MediaBrowser ..., Token="..."`
///   - 媒体端点（stream / subtitles / master.m3u8 / Download）必须走 `Authorization: MediaBrowser ...`，裸 `?api_key=` 在 12.4 上会 401
///   - 图片端点两者都行，甚至可以不带认证
struct JellyfinEndpoints {
    enum ServerFlavor: String, Codable, Equatable {
        case jellyfin
        case emby
    }

    let baseURL: URL
    let token: String
    let userId: String
    let deviceId: String
    var flavor: ServerFlavor = .jellyfin

    static let clientName = "Freedom Player"
    static let clientVersion = "0.1"

    // MARK: - 认证头

    func authorization(tokenOverride: String? = nil) -> String {
        let t = tokenOverride ?? token
        return [
            "MediaBrowser Client=\"\(Self.clientName)\"",
            "Device=\"AppleTV\"",
            "DeviceId=\"\(deviceId)\"",
            "Version=\"\(Self.clientVersion)\"",
            "Token=\"\(t)\""
        ].joined(separator: ", ")
    }

    // MARK: - 通用请求

    func request(_ path: String,
                 query: [String: String] = [:],
                 method: String = "GET",
                 tokenOverride: String? = nil) -> URLRequest {
        var comps = URLComponents(url: baseURL.appendingPathComponent(path),
                                  resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        let effectiveToken = tokenOverride ?? token
        req.setValue(authorization(tokenOverride: tokenOverride), forHTTPHeaderField: "Authorization")
        if flavor == .emby, !effectiveToken.isEmpty {
            req.setValue(effectiveToken, forHTTPHeaderField: "X-Emby-Token")
        }
        return req
    }

    // MARK: - 具体端点

    func loginRequest(username: String, password: String) throws -> URLRequest {
        var req = request("Users/AuthenticateByName", method: "POST", tokenOverride: "")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["Username": username, "Pw": password])
        return req
    }

    func itemsRequest(userId: String? = nil, parentId: String? = nil,
                      filters: String? = nil, limit: Int = 60,
                      sortBy: String = "SortName", ascending: Bool = true,
                      includeItemTypes: String? = nil) -> URLRequest {
        var q: [String: String] = [
            "Recursive": "true",
            "SortBy": sortBy,
            "SortOrder": ascending ? "Ascending" : "Descending",
            "Limit": "\(limit)",
            "Fields": "Overview,MediaSources",
            "ImageTypeLimit": "1"
        ]
        if let p = parentId { q["ParentId"] = p }
        if let f = filters { q["Filters"] = f }
        // 收口用：只要 Series/Movie，服务端就不会把一整部剧的每一集当成独立卡片返回。
        // 不给这个参数时，电视库的 Items 是「逐集」的 —— 用户看到的就是
        // 「TV 那一栏 20 集全散着排」。
        if let t = includeItemTypes { q["IncludeItemTypes"] = t }
        return request("Users/\(userId ?? self.userId)/Items", query: q)
    }

    func playbackInfoRequest(itemId: String) -> URLRequest {
        // 实测 POST 带空 body 最稳；GET 在部分版本会 405
        request("Items/\(itemId)/PlaybackInfo", query: ["UserId": userId], method: "POST")
    }

    /// 带 DeviceProfile 的 PlaybackInfo —— **这是拿可播 URL 的唯一正确姿势**。
    ///
    /// 不带 profile 时服务端会退回最保守的转码参数：mpegts 封装 + 只出音频轨
    /// （实测 master.m3u8 的 BANDWIDTH 只有 640000，就是 AudioBitrate）。
    /// 带上之后响应里才有 `TranscodingUrl`，那条 URL 的分片是 fMP4、带宽 32 Mbps。
    func playbackInfoRequest(itemId: String, profile: JFDeviceProfile) -> URLRequest {
        var req = request("Items/\(itemId)/PlaybackInfo",
                          query: ["UserId": userId], method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = profile.requestBody(userId: userId)
        return req
    }

    /// 给服务端协商好的 `TranscodingUrl` 追加字幕参数 —— **字幕真正生效的唯一位置**。
    ///
    /// POST PlaybackInfo 的 body 里带同名两个字段会被忽略（实测：返回 URL 无这两个参数、
    /// 实际转码仍按源里 `IsDefault` 的轨走）。但追加到 master.m3u8 的 query 上立刻生效，
    /// 实测三种取值的 ffmpeg 分叉：
    ///
    /// ```text
    /// SubtitleStreamIndex=4&SubtitleMethod=External  → -map -0:s -c:v copy -hls_time 6 → 240 段（不烧）
    /// SubtitleStreamIndex=5&SubtitleMethod=Encode    → -vf subtitles=…/5.sup  -hls_time 3 → 480 段（烧录）
    /// SubtitleStreamIndex=-1                        → -map -0:s -c:v copy -hls_time 6 → 240 段（不烧）
    /// ```
    ///
    /// 注意 `External` 时服务端仍是转码（mkv 容器要重封），只是**不动画面**（`-c:v copy`）。
    /// 帧率、码率、HDR 全部原样保留 —— 这点跟 `Encode` 的代价差一个数量级。
    ///
    /// - Parameters:
    ///   - subtitleStreamIndex: 轨道号；`-1` = 明确不要字幕
    ///   - subtitleMethod: `External`（客户端自绘）/ `Encode`（服务端烧录，位图轨唯一出路）
    static func transcodingURL(_ raw: String,
                               relativeTo base: URL,
                               subtitleStreamIndex: Int?,
                               subtitleMethod: String?) -> URL? {
        guard let absolute = URL(string: raw, relativeTo: base)?.absoluteURL,
              var comps = URLComponents(url: absolute, resolvingAgainstBaseURL: true) else {
            return nil
        }
        var items = (comps.queryItems ?? []).filter { $0.name.lowercased() != "api_key" }
        items.removeAll { $0.name == "SubtitleStreamIndex" || $0.name == "SubtitleMethod" }
        if let subtitleStreamIndex {
            items.append(URLQueryItem(name: "SubtitleStreamIndex", value: "\(subtitleStreamIndex)"))
        }
        if let subtitleMethod, subtitleStreamIndex != nil {
            items.append(URLQueryItem(name: "SubtitleMethod", value: subtitleMethod))
        }
        comps.queryItems = items
        return comps.url
    }

    // MARK: - 搜索

    /// 全库搜索。
    ///
    /// 实测（12.4）：`GET /Users/{uid}/Items?searchTerm=动画&Recursive=true`
    /// 命中 Series/Movie/Episode，返回结构与普通列表完全一致 —— 所以不需要
    /// 另建一套 DTO。另外 `/Search/Hints` 也能用，但它只给 id+名字，
    /// 没有 ImageTags，海报得再逐条回查，反而更多往返。
    ///
    /// 注意空串：`searchTerm=` 是**合法的 200**，返回全库前 60 条。
    /// 所以调用方必须自己拦住空查询，别指望服务器报错。
    func searchRequest(term: String, limit: Int = 60) -> URLRequest {
        request("Users/\(userId)/Items", query: [
            "searchTerm": term,
            "Recursive": "true",
            "Limit": "\(limit)",
            "IncludeItemTypes": "Movie,Series,Episode,BoxSet,Video",
            "Fields": "Overview,MediaSources",
            "ImageTypeLimit": "1",
            "SortBy": "SortName",
            "SortOrder": "Ascending"
        ])
    }

    /// 全库视频条目，给「拼音首字母搜索」做本地索引用。
    ///
    /// 服务器不认拼音（`searchTerm=sbpk` → 0 条），所以只能把库拉下来本地比。
    /// `Limit` 卡在几百条：一个 4K 库的电影+剧集也就这个量级，再多就没意义了
    /// —— 真到了上千条，用户也不会靠首字母翻。
    func allVideosRequest(limit: Int = 400) -> URLRequest {
        request("Users/\(userId)/Items", query: [
            "Recursive": "true",
            "IncludeItemTypes": "Movie,Series,Episode,Video,BoxSet",
            "Fields": "SeriesName,RunTimeTicks",
            "ImageTypeLimit": "1",
            "Limit": "\(limit)",
            "SortBy": "SortName"
        ])
    }
    /// 「继续观看」列表。
    ///
    /// `GET /Users/{uid}/Items/Resume` 是 Jellyfin 专门给这个场景的端点，
    /// 服务器已经按「最后播放时间」排好并且只返回看了一半的条目——
    /// 比客户端自己拉全库再过滤省一个数量级的流量。
    ///
    /// 实测（12.4）：返回的条目 `UserData` 里带 `PlaybackPositionTicks`、
    /// `PlayedPercentage`、`LastPlayedDate`。三者缺一不可：位置用来算「从哪继续」，
    /// 时间用来排序，百分比只在没有位置时兜底。
    func resumeRequest(limit: Int = 20) -> URLRequest {
        request("Users/\(userId)/Items/Resume", query: [
            "Limit": "\(limit)",
            "MediaTypes": "Video",
            "Recursive": "true",
            "Fields": "Overview,MediaSources",
            "ImageTypeLimit": "1"
        ])
    }

    /// 收藏 / 取消收藏。
    ///
    /// Jellyfin 12.4 的实测约定：
    /// ```text
    /// POST   /UserFavoriteItems/{itemId}   → 收藏
    /// DELETE /UserFavoriteItems/{itemId}   → 取消收藏
    /// ```
    /// 两个都是**只返回处理后的 UserData**，不带条目本身；客户端要么拿它更新本地状态，
    /// 要么自己乐观翻转再以响应为准。注意路径里是 `UserFavoriteItems`（复数 Items），
    /// 写成 `UserFavoriteItem` 会 404。
    func favoriteRequest(itemId: String, isFavorite: Bool) -> URLRequest {
        request("UserFavoriteItems/\(itemId)", method: isFavorite ? "POST" : "DELETE")
    }

    /// 标记已看 / 未看。播放器在片尾自动调用；详情页也能手动改。
    func playedRequest(itemId: String, played: Bool) -> URLRequest {
        request("UserPlayedItems/\(itemId)", method: played ? "POST" : "DELETE")
    }

    /// 整部剧的**所有**集（跨季），连播队列用这一份。
    ///
    /// 实测对照：
    ///   `/Shows/{id}/Episodes?UserId=`            → 20 集（跨季，已按 S,E 排好）
    ///   `/Shows/{id}/Episodes?SeasonId={s1}`      → 10 集（只这一季）
    ///   `/Users/{uid}/Items?ParentId={s1}`        → 10 集
    /// 详情页按季分栏用带 SeasonId 的那个；连播必须用不带 SeasonId 的，
    /// 否则 S1E10 播完找不到 S2E1，表现为"第一季看完就停住了"。
    func seriesEpisodesRequest(seriesId: String) -> URLRequest {
        request("Shows/\(seriesId)/Episodes", query: [
            "UserId": userId,
            "Fields": "Overview,MediaSources",
            "ImageTypeLimit": "1"
        ])
    }

    /// 播放会话上报。路径只能来自 `JFSessionEvent`：
    /// 手写字符串会拼出 `/Sessions/Playing/Start` 这种服务器上不存在的端点。
    func sessionRequest(_ event: JFSessionEvent) -> URLRequest {
        request(event.path, method: "POST")
    }

    /// 兼容旧调用点：认不出的事件返回 nil —— 宁可不报，也不要打一个 404。
    func progressRequest(event: String) -> URLRequest? {
        JFSessionEvent(legacy: event).map { sessionRequest($0) }
    }

    // MARK: - 媒体 URL（Authorization 头，禁止 api_key）

    /// 去掉历史遗留的裸 `api_key` 查询参数。凭据只放 `Authorization` 头，
    /// 既满足 Jellyfin 12.4 的鉴权矩阵，也避免 token 落入日志 / URL 缓存。
    static func removingLegacyAPIKey(from url: URL) -> URL {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        let hadItems = comps.queryItems
        comps.queryItems = hadItems?.filter { $0.name.lowercased() != "api_key" }
        if comps.queryItems?.isEmpty == true { comps.queryItems = nil }
        return comps.url ?? url
    }

    /// 任意 Jellyfin 媒体 URL → 带 Authorization 头的请求。
    func mediaRequest(url: URL, method: String = "GET") -> URLRequest {
        var req = URLRequest(url: Self.removingLegacyAPIKey(from: url))
        req.httpMethod = method
        req.setValue(authorization(), forHTTPHeaderField: "Authorization")
        if flavor == .emby, !token.isEmpty {
            req.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        }
        return req
    }

    func streamURL(itemId: String, mediaSourceId: String? = nil) -> URL {
        var comps = URLComponents(url: baseURL.appendingPathComponent("Videos/\(itemId)/stream"),
                                  resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "static", value: "true"),
            URLQueryItem(name: "DeviceId", value: deviceId)
        ]
        if let m = mediaSourceId { items.append(URLQueryItem(name: "MediaSourceId", value: m)) }
        comps.queryItems = items
        return comps.url!
    }

    func streamRequest(itemId: String, mediaSourceId: String? = nil) -> URLRequest {
        mediaRequest(url: streamURL(itemId: itemId, mediaSourceId: mediaSourceId))
    }

    /// AVPlayer 不吃的容器（实测：mkv 直接播会黑屏/无音轨）
    static let remuxContainers: Set<String> = ["mkv", "ts", "avi", "wmv", "flv", "mpg", "mpeg"]

    /// 该源是否需要服务器重封。
    /// 需要的话不能再走 static=true（服务器会把裸 mkv 丢过来，AVPlayer 解不了）。
    static func needsRemux(container: String?) -> Bool {
        guard let c = container?.lowercased(), !c.isEmpty else { return false }
        return remuxContainers.contains(c)
    }

    /// HLS 重封：视频直拷 + 音轨转 E-AC3，分片走 fMP4。
    /// 实测 Jellyfin 12.4：master.m3u8 只认 Authorization 头（api_key 会 401），
    /// 播放器必须带上 header 才能取到 playlist。
    func hlsMasterURL(itemId: String, mediaSourceId: String, playSessionId: String,
                      audioCodec: String = "eac3", audioBitrate: Int = 640_000,
                      maxAudioChannels: Int = 6,
                      subtitleStreamIndex: Int? = nil,
                      subtitleMethod: String? = nil) -> URL {
        var comps = URLComponents(url: baseURL.appendingPathComponent("Videos/\(itemId)/master.m3u8"),
                                  resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "MediaSourceId", value: mediaSourceId),
            // 关键：不能写 "h264"。写 h264 等于让服务器把 4K HEVC/DV 转成 H.264，
            // 转码极慢甚至失败，表现就是「只有声音没画面」。写 copy 只换容器、视频轨原样直传。
            URLQueryItem(name: "VideoCodec", value: "copy"),
            URLQueryItem(name: "AudioCodec", value: audioCodec),
            URLQueryItem(name: "AudioBitrate", value: "\(audioBitrate)"),
            URLQueryItem(name: "AudioChannels", value: "\(maxAudioChannels)"),
            URLQueryItem(name: "TranscodeReasons", value: "ContainerNotSupported"),
            URLQueryItem(name: "DeviceId", value: deviceId),
            URLQueryItem(name: "PlaySessionId", value: playSessionId)
        ]
        if let subtitleStreamIndex {
            items.append(URLQueryItem(name: "SubtitleStreamIndex", value: "\(subtitleStreamIndex)"))
            if let subtitleMethod {
                items.append(URLQueryItem(name: "SubtitleMethod", value: subtitleMethod))
            }
        }
        comps.queryItems = items
        return comps.url!
    }

    /// AVPlayer 能直接吃的容器
    static let nativeContainers: Set<String> = SourcePicker.nativeContainers

    /// 从多个版本里挑一个能直连的。
    /// Jellyfin 把同名不同标签的文件（如 `X.mkv` 与 `X - ATV.mp4`）归成**同一个条目**的多个 MediaSource，
    /// 所以我们只要挑容器是 mp4/mov 的那一个，就能走 static 直连、拿到毫秒级启动和原生切换音轨。
    ///
    /// 真正的比较逻辑在 `SourcePicker`：直连 > 原生容器 > 分辨率 > 码率 > 原顺序。
    /// 原来只按容器挑，一部片同时有 1080p 和 2160p 的 mp4 时，谁排前面就播谁。
    static func pickSource(_ sources: [JFMediaSource]?, preferSubtitles: Bool = false) -> JFMediaSource? {
        SourcePicker.pick(sources, preferSubtitles: preferSubtitles)
    }

    /// 取一条字幕轨的文本。
    ///
    /// 路径第二段是 **MediaSourceId**，不是 itemId。条目只有一个源时两者相同，
    /// 所以老代码一直没露馅；一旦库里同时有 `X.mkv` 和 `X - ATV.mov`，
    /// 拿 itemId 去请求会落到错的那个源上 —— 服务器按该源的流索引找不到轨道就 404。
    func subtitleURL(itemId: String, streamIndex: Int, format: String = "srt",
                     mediaSourceId: String? = nil) -> URL {
        let source = mediaSourceId ?? itemId
        return baseURL.appendingPathComponent(
            "Videos/\(itemId)/\(source)/Subtitles/\(streamIndex)/Stream.\(format)")
    }

    func subtitleRequest(itemId: String, streamIndex: Int, format: String = "srt",
                         mediaSourceId: String? = nil) -> URLRequest {
        mediaRequest(url: subtitleURL(itemId: itemId, streamIndex: streamIndex,
                                      format: format, mediaSourceId: mediaSourceId))
    }

    /// 不带 tag 的图片地址。
    ///
    /// 单集要借剧集海报时手里没有剧集的 `ImageTags`（Episode 只带自己的），
    /// 而 `imageURL` 强制要 tag；Jellyfin 允许不带 tag 取图，代价只是少了缓存键。
    func untaggedImageURL(itemId: String, type: String = "Primary", maxWidth: Int = 600) -> URL {
        var comps = URLComponents(url: baseURL.appendingPathComponent("Items/\(itemId)/Images/\(type)"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "maxWidth", value: "\(maxWidth)"),
            URLQueryItem(name: "quality", value: "90")
        ]
        return comps.url!
    }

    func imageURL(itemId: String, type: String = "Primary", tag: String?, maxWidth: Int = 600) -> URL? {
        guard let tag, !tag.isEmpty else { return nil }
        var comps = URLComponents(url: baseURL.appendingPathComponent("Items/\(itemId)/Images/\(type)"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "tag", value: tag),
            URLQueryItem(name: "maxWidth", value: "\(maxWidth)"),
            URLQueryItem(name: "quality", value: "90")
        ]
        return comps.url
    }
}
