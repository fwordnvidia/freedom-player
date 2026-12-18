import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Jellyfin 客户端：只做这台播放器真正需要的那几个接口。
/// 播放路径永远是 DirectPlay（服务器已全局禁用转码）。
@MainActor
final class JellyfinClient: ObservableObject {

    @Published private(set) var isAuthenticated = false
    @Published private(set) var serverName: String = ""

    private let session: URLSession
    private(set) var baseURL: URL
    private(set) var token: String = ""
    private(set) var userId: String = ""
    private let deviceId: String
    let flavor: JellyfinEndpoints.ServerFlavor

    // 不能硬编码 "tvplayer-tv"：两台 Apple TV 会被服务器当成同一台设备，
    // 播放会话和「继续观看」位置会互相覆盖。DeviceIdentity 首次生成 UUID 并持久化。
    init(baseURL: URL,
         deviceId: String = DeviceIdentity.persistent(),
         flavor: JellyfinEndpoints.ServerFlavor = .jellyfin,
         session: URLSession? = nil) {
        self.baseURL = baseURL
        self.deviceId = deviceId
        self.flavor = flavor
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 15
            cfg.waitsForConnectivity = true
            self.session = URLSession(configuration: cfg)
        }
    }

    /// 请求构造交给纯函数式端点，方便单测
    var endpoints: JellyfinEndpoints {
        JellyfinEndpoints(baseURL: baseURL, token: token, userId: userId, deviceId: deviceId, flavor: flavor)
    }

    var currentToken: String { token }
    var currentUserId: String { userId }

    func restore(token: String, userId: String) {
        self.token = token
        self.userId = userId
        self.isAuthenticated = !token.isEmpty
    }

    /// Debug 自动化只注入 token 时，用 `/Users/Me` 解析当前用户 Id；
    /// 正常登录路径已经有 userId，不会走到这里。
    @discardableResult
    func resolveCurrentUserId() async throws -> String {
        if !userId.isEmpty { return userId }
        let (data, resp) = try await send(endpoints.request("Users/Me"))
        try Self.check(resp, data)
        let user = try JSONDecoder().decode(JFUser.self, from: data)
        userId = user.Id
        isAuthenticated = !token.isEmpty
        return userId
    }

    // MARK: - 认证

    func login(username: String, password: String) async throws {
        let req = try endpoints.loginRequest(username: username, password: password)
        // 这里的 401 是账号密码错，不能当成 token 失效去清凭据
        let (data, resp) = try await send(req, reportAuthFailure: false)
        try Self.check(resp, data)

        let result = try JSONDecoder().decode(JFAuthResult.self, from: data)
        token = result.AccessToken
        userId = result.User.Id
        isAuthenticated = true
        serverName = (try? await publicServerName()) ?? ""
    }

    func publicServerName() async throws -> String {
        let req = endpoints.request("System/Info/Public")
        let (data, _) = try await send(req)
        struct Pub: Codable { var ServerName: String? }
        return (try? JSONDecoder().decode(Pub.self, from: data))?.ServerName ?? ""
    }

    // MARK: - 首页 / 库 / 详情

    func resumeItems(limit: Int = 12) async throws -> [JFItem] {
        // 走 `/Users/{uid}/Items/Resume` 而不是 `Items?Filters=IsResumable`：
        // 前者由服务器直接给出「有进度且没看完」的条目并按最后播放时间排好，
        // 后者是对整库做过滤+排序，库大了会明显慢。
        try await getItems(endpoints.resumeRequest(limit: limit))
    }

    /// `includeItemTypes` 用来把「最近添加」收口到剧集/电影这一层：
    /// 不给它时 Jellyfin 返回的是**逐集**的最新条目 —— 一部剧刚扫完，
    /// 首页那一排就会被它的 20 集占满（用户报的「某部动画剧集 20 集全散着排」）。
    func latestItems(parentId: String? = nil, limit: Int = 20,
                     includeItemTypes: String? = nil) async throws -> [JFItem] {
        var q = ["Limit": "\(limit)", "Fields": "Overview", "ImageTypeLimit": "1"]
        if let p = parentId { q["ParentId"] = p }
        if let t = includeItemTypes { q["IncludeItemTypes"] = t }
        let req = endpoints.request("Users/\(userId)/Items/Latest", query: q)
        let (data, resp) = try await send(req)
        try Self.check(resp, data)
        return try JSONDecoder().decode([JFItem].self, from: data)
    }

    func libraries() async throws -> [JFItem] {
        try await getItems(endpoints.request("Users/\(userId)/Views")).filter(\.isSupportedVideoLibrary)
    }

    func items(parentId: String, limit: Int = 60,
               includeItemTypes: String? = nil) async throws -> [JFItem] {
        try await getItems(endpoints.itemsRequest(parentId: parentId, limit: limit,
                                                  includeItemTypes: includeItemTypes))
    }

    func seasons(seriesId: String) async throws -> [JFItem] {
        try await getItems(endpoints.request("Shows/\(seriesId)/Seasons",
                                             query: ["UserId": userId, "Fields": "Overview"]))
    }

    func episodes(seriesId: String, seasonId: String) async throws -> [JFItem] {
        try await getItems(endpoints.request("Shows/\(seriesId)/Episodes",
                                             query: ["SeasonId": seasonId, "UserId": userId,
                                                     "Fields": "Overview,MediaSources",
                                                     "ImageTypeLimit": "1"]))
    }

    /// 整部剧跨季全集：连播队列的数据源。
    func allEpisodes(seriesId: String) async throws -> [JFItem] {
        try await getItems(endpoints.seriesEpisodesRequest(seriesId: seriesId))
    }

    // MARK: - 全库索引

    /// 拉全库视频条目（几百条），给拼音搜索做本地索引。
    func allVideos(limit: Int = 400) async throws -> [JFItem] {
        try await getItems(endpoints.allVideosRequest(limit: limit))
    }
    // MARK: - 收藏 / 已看

    /// 收藏或取消收藏。返回服务器处理后的 UserData，调用方用它覆盖本地状态
    /// （比「乐观更新后不管」稳：服务器可能因为权限或条目已删而拒绝）。
    @discardableResult
    func setFavorite(itemId: String, isFavorite: Bool) async throws -> JFUserData {
        let req = endpoints.favoriteRequest(itemId: itemId, isFavorite: isFavorite)
        let (data, resp) = try await send(req)
        try Self.check(resp, data)
        return (try? JSONDecoder().decode(JFUserData.self, from: data)) ?? JFUserData()
    }

    @discardableResult
    func setPlayed(itemId: String, played: Bool) async throws -> JFUserData {
        let req = endpoints.playedRequest(itemId: itemId, played: played)
        let (data, resp) = try await send(req)
        try Self.check(resp, data)
        return (try? JSONDecoder().decode(JFUserData.self, from: data)) ?? JFUserData()
    }
    // MARK: - 搜索

    /// 空查询直接返回空数组：服务器对 `searchTerm=` 返回的是"全库前 60 条"，
    /// 用户还在敲键盘时就把它当成搜索结果会闪出一堆无关条目。
    func search(term: String, limit: Int = 60) async throws -> [JFItem] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return try await getItems(endpoints.searchRequest(term: trimmed, limit: limit))
    }

    func item(_ id: String) async throws -> JFItem {
        let req = endpoints.request("Users/\(userId)/Items/\(id)")
        let (data, resp) = try await send(req)
        try Self.check(resp, data)
        return try JSONDecoder().decode(JFItem.self, from: data)
    }

    // MARK: - 播放

    func playbackInfo(itemId: String) async throws -> JFPlaybackInfo {
        // 一定要带 DeviceProfile：空 body 时服务端只会回 mpegts + 音频轨，
        // 响应里也没有 TranscodingUrl，客户端只能自己瞎拼 URL -> 黑屏有声
        let req = endpoints.playbackInfoRequest(itemId: itemId, profile: .appleTV)
        let (data, resp) = try await send(req)
        try Self.check(resp, data)
        return try JSONDecoder().decode(JFPlaybackInfo.self, from: data)
    }

    func directStreamURL(itemId: String, mediaSourceId: String? = nil) -> URL {
        endpoints.streamURL(itemId: itemId, mediaSourceId: mediaSourceId)
    }

    func subtitleURL(itemId: String, streamIndex: Int, format: String = "srt",
                     mediaSourceId: String? = nil) -> URL {
        endpoints.subtitleURL(itemId: itemId, streamIndex: streamIndex,
                              format: format, mediaSourceId: mediaSourceId)
    }

    /// 播放会话上报（Start / Progress / Ping / Stopped）。
    ///
    /// 旧实现把 `"Start"` 直接拼进 `/Sessions/Playing/{event}`，服务器上没有这个端点，
    /// 所以"开始观看"一直是 404 —— 服务器端的 Now Playing 与续播记录全靠后续 Progress 兜底。
    /// 现在路径一律由 `JFSessionEvent` 决定。
    func sessionReport(event: JFSessionEvent,
                       itemId: String,
                       positionTicks: Int64,
                       isPaused: Bool,
                       mediaSourceId: String? = nil,
                       playSessionId: String? = nil,
                       playMethod: String = "DirectPlay",
                       audioStreamIndex: Int? = nil,
                       subtitleStreamIndex: Int? = nil) async {
        // Start 必须允许 0（从头播也要登记会话）；Progress/Ping 为 0 时没有意义
        guard positionTicks >= 0, let base = endpoints.progressRequest(event: event.rawValue) else { return }
        if positionTicks == 0, event == .progress || event == .ping { return }
        var req = base
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body = JellyfinSessionPayload.body(
            event: event,
            itemId: itemId,
            positionTicks: positionTicks,
            isPaused: isPaused,
            mediaSourceId: mediaSourceId,
            playSessionId: playSessionId,
            playMethod: playMethod,
            audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex
        )
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        _ = try? await send(req)
    }

    /// 兼容旧调用：认不出的 event 字符串直接不发请求
    func progressReport(itemId: String, positionTicks: Int64, isPaused: Bool, event: String) async {
        guard let e = JFSessionEvent(legacy: event) else { return }
        await sessionReport(event: e, itemId: itemId, positionTicks: positionTicks, isPaused: isPaused)
    }

    // MARK: - 图片

    func imageURL(itemId: String, type: String = "Primary", tag: String?,
                  maxWidth: Int = 600) -> URL? {
        endpoints.imageURL(itemId: itemId, type: type, tag: tag, maxWidth: maxWidth)
    }

    /// 竖版海报：Primary 优先，缺了退回 Backdrop
    func posterImageURL(_ item: JFItem, width: Int = 500) -> URL? {
        // 截图模式：服务器不存在，用公网占位图，保证界面里有真实比例的图片
        if AppEnvironment.mockMode {
            return AppEnvironment.mockImageURL(item.Id, width: width, height: width * 3 / 2)
        }
        if let pick = item.posterImage {
            return endpoints.imageURL(itemId: item.Id, type: pick.type, tag: pick.tag, maxWidth: width)
        }
        // 单集基本不会有自己的海报：Jellyfin 只给剧集存图，单集靠继承。
        // 不借剧集的图，卡片就是一块灰底 —— 巴比伦柏林的每一集都是这样。
        // 注意这里走不带 tag 的 URL：Episode 身上只有它自己的 ImageTags，没有剧集的。
        if let seriesId = item.SeriesId, !seriesId.isEmpty {
            return endpoints.untaggedImageURL(itemId: seriesId, type: "Primary", maxWidth: width)
        }
        return nil
    }

    /// 首屏/详情页大图：Episode/Season 没有 Backdrop，自动回退到 Primary
    func heroImageURL(_ item: JFItem, width: Int = 1920) -> URL? {
        if AppEnvironment.mockMode {
            return AppEnvironment.mockImageURL("hero-\(item.Id)", width: 1280, height: 720)
        }
        guard let pick = item.heroImage else { return nil }
        return endpoints.imageURL(itemId: item.Id, type: pick.type, tag: pick.tag, maxWidth: width)
    }

    // MARK: - 片头 / 片尾

    /// 拉 MediaSegments（12.4 有这个接口；没装分析插件时返回空数组，不算失败）
    func mediaSegments(itemId: String) async -> [JFMediaSegment] {
        guard let (data, resp) = try? await session.data(for: endpoints.mediaSegmentsRequest(itemId: itemId)),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return (try? JSONDecoder().decode(JFMediaSegmentList.self, from: data))?.Items ?? []
    }

    // MARK: - Quick Connect（电视上不输密码）

    /// 服务器是否开启 Quick Connect
    func quickConnectEnabled() async -> Bool {
        guard let (data, _) = try? await send(endpoints.quickConnectEnabledRequest(), reportAuthFailure: false) else { return false }
        if let b = try? JSONDecoder().decode(Bool.self, from: data) { return b }
        return String(data: data, encoding: .utf8)?.contains("true") ?? false
    }

    /// 申请一个 6 位码
    func quickConnectInitiate() async throws -> JFQuickConnectResult {
        let (data, resp) = try await send(endpoints.quickConnectInitiateRequest(), reportAuthFailure: false)
        try Self.check(resp, data)
        return try JSONDecoder().decode(JFQuickConnectResult.self, from: data)
    }

    func quickConnectPoll(secret: String) async throws -> JFQuickConnectResult {
        let (data, resp) = try await send(endpoints.quickConnectConnectRequest(secret: secret), reportAuthFailure: false)
        try Self.check(resp, data)
        return try JSONDecoder().decode(JFQuickConnectResult.self, from: data)
    }

    /// 用已被网页确认的 secret 换 token
    func loginWithQuickConnect(secret: String) async throws {
        let req = try endpoints.quickConnectAuthenticateRequest(secret: secret)
        let (data, resp) = try await send(req)
        try Self.check(resp, data)
        let result = try JSONDecoder().decode(JFAuthResult.self, from: data)
        token = result.AccessToken
        userId = result.User.Id
        isAuthenticated = true
        serverName = (try? await publicServerName()) ?? ""
    }

    /// 轮询直到用户确认或超时；`onTick` 每秒回调一次已等待秒数（UI 显示倒计时/转圈）
    @discardableResult
    func awaitQuickConnect(_ initiate: JFQuickConnectResult,
                           config: QuickConnectPolling = QuickConnectPolling(),
                           onTick: (Double) -> Void = { _ in }) async throws -> Bool {
        let start = Date()
        while true {
            try Task.checkCancellation()
            let elapsed = Date().timeIntervalSince(start)
            onTick(elapsed)
            let r = try await quickConnectPoll(secret: initiate.Secret)
            if r.Authenticated {
                try await loginWithQuickConnect(secret: initiate.Secret)
                return true
            }
            if QuickConnectPolling.shouldGiveUp(elapsed: elapsed, config: config) { return false }
            try await Task.sleep(nanoseconds: UInt64(config.interval * 1_000_000_000))
        }
    }

    // MARK: - 基础设施

    private func getItems(_ req: URLRequest) async throws -> [JFItem] {
        let (data, resp) = try await send(req)
        try Self.check(resp, data)
        return try JSONDecoder().decode(JFItems<JFItem>.self, from: data).Items
    }

    // MARK: - 统一出口

    /// 任一请求返回 401 时回调上层（token 被服务端清了、设备记录被删、密码改了）。
    ///
    /// 为什么要这层：App 启动就会并发打好几个接口（首页、媒体库、当前用户、图片），
    /// token 一旦失效，每个失败都会各自弹一个「加载失败」—— 用户看到的就是
    /// "一直弹窗、连设置都点不进去"。所以 401 必须**只上报一次**，由上层直接退回登录页。
    var onUnauthorized: (() -> Void)?
    private var authGate = AuthFailureGate()

    /// 所有网络请求都从这里过，401 才有统一处理点
    private func send(_ req: URLRequest, reportAuthFailure: Bool = true) async throws -> (Data, URLResponse) {
        let (data, resp) = try await session.data(for: req)
        if reportAuthFailure, let http = resp as? HTTPURLResponse, http.statusCode == 401 {
            reportUnauthorized()
        }
        return (data, resp)
    }

    private func reportUnauthorized() {
        guard authGate.shouldReport() else { return }
        onUnauthorized?()
    }

    private static func check(_ resp: URLResponse, _ data: Data) throws {
        guard let http = resp as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8)?.prefix(200) ?? ""
            throw NSError(domain: "Jellyfin", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode): \(body)"])
        }
    }
}
