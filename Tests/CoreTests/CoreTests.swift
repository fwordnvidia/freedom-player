import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import TVPlayerCore

/// 这套 XCTest 是给 CI 用的入口（`swift test`）。
/// 更细的 195 条断言仍在 `scripts/linux-check.sh` —— 那边不依赖 XCTest，
/// 在没装完整工具链的机器上也能跑。
final class TicksTests: XCTestCase {

    func testSecondsToTicks() {
        XCTAssertEqual(JFTicks.perSecond, 10_000_000)
        XCTAssertEqual(JFTicks.from(seconds: 5), 50_000_000)
        XCTAssertEqual(JFTicks.from(seconds: 0), 0)
        XCTAssertEqual(JFTicks.from(seconds: -3), 0, "负数必须收敛到 0，不能产出负 ticks")
        XCTAssertEqual(JFTicks.from(seconds: .nan), 0)
        XCTAssertEqual(JFTicks.from(seconds: .infinity), 0)
    }

    func testTicksToSeconds() {
        XCTAssertEqual(JFTicks.toSeconds(nil), 0)
        XCTAssertEqual(JFTicks.toSeconds(723_450_000), 72.345, accuracy: 0.0001)
        XCTAssertEqual(JFTicks.toSeconds(JFTicks.from(seconds: 123.456)), 123.456, accuracy: 0.0001)
    }

    func testFinishedHeuristic() {
        XCTAssertTrue(JFTicks.isFinished(seconds: 100, duration: 100))
        XCTAssertTrue(JFTicks.isFinished(seconds: 96, duration: 100))
        XCTAssertFalse(JFTicks.isFinished(seconds: 94, duration: 100))
        XCTAssertFalse(JFTicks.isFinished(seconds: 10, duration: 0), "时长未知时不能判成看完")
    }
}

final class ThrottleTests: XCTestCase {

    func testOneReportPerFiveSeconds() {
        var th = PlaybackThrottle(interval: 5)
        var reports = 0
        for i in 0...600 where th.consume(position: Double(i) / 10.0) { reports += 1 }
        XCTAssertEqual(reports, 13, "60 秒 / 0.1 秒回调 → 0,5,…,60 共 13 次")
    }

    func testTwoHourMovie() {
        var th = PlaybackThrottle(interval: 5)
        var reports = 0
        for i in 0...(7200 * 10) where th.consume(position: Double(i) / 10.0) { reports += 1 }
        XCTAssertEqual(reports, 1441, "旧实现 `Int(secs) % 5 == 0` 会发约 7200 次")
    }

    func testPausedDoesNotReport() {
        var th = PlaybackThrottle(interval: 5)
        _ = th.consume(position: 30)
        var reports = 0
        for _ in 0..<100 where th.consume(position: 30) { reports += 1 }
        XCTAssertEqual(reports, 0)
    }

    func testSeekReportsImmediately() {
        var th = PlaybackThrottle(interval: 5, seekThreshold: 10)
        _ = th.consume(position: 100)
        XCTAssertFalse(th.consume(position: 100.3), "0.3 秒的漂移不该报")
        XCTAssertTrue(th.consume(position: 400), "向前跳 300 秒必须立刻报")
        XCTAssertTrue(th.consume(position: 5), "往回拖 395 秒也必须报")
        XCTAssertTrue(th.consume(position: 5, force: true), "force（暂停/退出）必须立刻报")
    }

    func testInvalidPositions() {
        var th = PlaybackThrottle()
        XCTAssertFalse(th.consume(position: .nan))
        XCTAssertFalse(th.consume(position: -1))
    }

    func testResetAfterNewItem() {
        var th = PlaybackThrottle(interval: 5)
        _ = th.consume(position: 0)
        th.reset()
        XCTAssertTrue(th.consume(position: 0), "换片之后第一帧要重新报")
    }
}

final class SessionEventTests: XCTestCase {

    func testPaths() {
        XCTAssertEqual(JFSessionEvent.start.path, "Sessions/Playing")
        XCTAssertEqual(JFSessionEvent.progress.path, "Sessions/Playing/Progress")
        XCTAssertEqual(JFSessionEvent.stopped.path, "Sessions/Playing/Stopped")
        XCTAssertEqual(JFSessionEvent.ping.path, "Sessions/Playing/Ping")
        XCTAssertFalse(JFSessionEvent.allCases.map(\.path).contains("Sessions/Playing/Start"),
                       "这个端点服务器上不存在 —— 旧实现拼的就是它")
    }

    func testLegacyMapping() {
        XCTAssertEqual(JFSessionEvent(legacy: "Start"), .start)
        XCTAssertEqual(JFSessionEvent(legacy: "stop"), .stopped)
        XCTAssertNil(JFSessionEvent(legacy: "Wat"))
    }
}

final class QuickConnectTests: XCTestCase {

    private var ep: JellyfinEndpoints {
        JellyfinEndpoints(baseURL: URL(string: "http://h:8096")!,
                          token: "TOK", userId: "UID", deviceId: "DEV")
    }

    func testInitiateNeedsAuthHeader() {
        let r = ep.quickConnectInitiateRequest()
        XCTAssertEqual(r.httpMethod, "POST", "GET 实测 405")
        XCTAssertEqual(r.url?.path, "/QuickConnect/Initiate")
        XCTAssertTrue(r.value(forHTTPHeaderField: "Authorization")?.contains("MediaBrowser") ?? false,
                      "不带头会 400 Error processing request. —— 实测行为")
    }

    func testEnabledAndPoll() {
        XCTAssertEqual(ep.quickConnectEnabledRequest().url?.path, "/QuickConnect/Enabled")
        let poll = ep.quickConnectConnectRequest(secret: "S1")
        XCTAssertEqual(poll.httpMethod, "GET")
        XCTAssertEqual(poll.url?.absoluteString, "http://h:8096/QuickConnect/Connect?secret=S1")
    }

    func testAuthorizeAndAuthenticate() throws {
        let a = ep.quickConnectAuthorizeRequest(code: "149107", userId: "U1")
        XCTAssertEqual(a.httpMethod, "POST")
        XCTAssertTrue(a.url?.absoluteString.contains("code=149107") ?? false)

        let ex = try ep.quickConnectAuthenticateRequest(secret: "S1")
        XCTAssertEqual(ex.url?.path, "/Users/AuthenticateWithQuickConnect")
        XCTAssertEqual(ex.httpMethod, "POST")
        struct Body: Decodable { let Secret: String }
        let body = try JSONDecoder().decode(Body.self, from: ex.httpBody ?? Data())
        XCTAssertEqual(body.Secret, "S1")
    }

    func testDecodeRealInitiateResponse() throws {
        let json = """
        {"Authenticated":false,"Secret":"1D4FCBCC8E29A06D1EF4D726EEA30823","Code":"149107",
         "DeviceId":"qc-probe","DeviceName":"AppleTV","AppName":"TVPlayer","AppVersion":"0.1",
         "DateAdded":"2026-11-04T06:36:48.6550104Z"}
        """
        let r = try JSONDecoder().decode(JFQuickConnectResult.self, from: Data(json.utf8))
        XCTAssertEqual(r.Code, "149107")
        XCTAssertEqual(r.Secret.count, 32)
        XCTAssertFalse(r.Authenticated)
        XCTAssertEqual(r.DeviceName, "AppleTV")
    }

    func testPollingTimeout() {
        var cfg = QuickConnectPolling()
        cfg.timeout = 300
        XCTAssertFalse(QuickConnectPolling.shouldGiveUp(elapsed: 299, config: cfg))
        XCTAssertTrue(QuickConnectPolling.shouldGiveUp(elapsed: 300, config: cfg))
    }
}

final class EndpointTests: XCTestCase {

    private var ep: JellyfinEndpoints {
        JellyfinEndpoints(baseURL: URL(string: "http://h:8096")!,
                          token: "TOK", userId: "UID", deviceId: "DEV")
    }

    func testSessionRequestUsesToken() {
        let r = ep.sessionRequest(.start)
        XCTAssertTrue(r.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"TOK\"") ?? false)
        XCTAssertEqual(r.url?.path, "/Sessions/Playing")
    }

    func testLegacyProgressRequest() {
        XCTAssertEqual(ep.progressRequest(event: "Progress")?.url?.path, "/Sessions/Playing/Progress")
        XCTAssertNil(ep.progressRequest(event: "Wat"), "认不出的事件返回 nil，宁可不报也不打 404")
    }

    func testDirectStreamHasNoApiKeyOnApiCalls() {
        let r = ep.itemsRequest(limit: 3)
        XCTAssertFalse(r.url?.absoluteString.contains("api_key") ?? true,
                       "API 调用必须走 Authorization 头，不能带 api_key（实测 401）")
    }

    func testStreamAndSubtitleRequestsUseAuthorizationHeaderOnly() {
        let stream = ep.streamRequest(itemId: "ITEM", mediaSourceId: "SRC")
        XCTAssertTrue(stream.url?.absoluteString.contains("/Videos/ITEM/stream") ?? false)
        XCTAssertTrue(stream.value(forHTTPHeaderField: "Authorization")?.contains("MediaBrowser") ?? false)
        XCTAssertTrue(stream.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"TOK\"") ?? false)
        XCTAssertFalse(stream.url?.absoluteString.contains("api_key") ?? true)
        XCTAssertFalse(stream.url?.absoluteString.contains("TOK") ?? true, "token 不应进入 URL")

        let sub = ep.subtitleRequest(itemId: "ITEM", streamIndex: 7, format: "sup", mediaSourceId: "SRC")
        XCTAssertTrue(sub.url?.absoluteString.hasSuffix("/Videos/ITEM/SRC/Subtitles/7/Stream.sup") ?? false)
        XCTAssertTrue(sub.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"TOK\"") ?? false)
        XCTAssertFalse(sub.url?.absoluteString.contains("api_key") ?? true)
    }

    func testLegacyAPIKeyIsRemovedFromMediaURLs() {
        let legacy = URL(string: "http://h:8096/Videos/ITEM/stream?static=true&api_key=SECRET&MediaSourceId=SRC")!
        let cleaned = JellyfinEndpoints.removingLegacyAPIKey(from: legacy)
        XCTAssertFalse(cleaned.absoluteString.contains("api_key"))
        XCTAssertFalse(cleaned.absoluteString.contains("SECRET"))
        XCTAssertTrue(cleaned.absoluteString.contains("static=true"))
        XCTAssertTrue(cleaned.absoluteString.contains("MediaSourceId=SRC"))

        let transcode = JellyfinEndpoints.transcodingURL(
            "/videos/ITEM/master.m3u8?api_key=SECRET&MediaSourceId=SRC",
            relativeTo: URL(string: "http://h:8096")!,
            subtitleStreamIndex: 5,
            subtitleMethod: "External"
        )
        XCTAssertFalse(transcode?.absoluteString.contains("api_key") ?? true)
        XCTAssertTrue(transcode?.absoluteString.contains("SubtitleStreamIndex=5") ?? false)
    }
}

final class TokenStoreTests: XCTestCase {

    func testMemoryRoundtrip() {
        let s = MemoryTokenStore()
        XCTAssertNil(s.string(forKey: "token"))
        s.set("abc", forKey: "token")
        XCTAssertEqual(s.string(forKey: "token"), "abc")
        s.set("xyz", forKey: "token")
        XCTAssertEqual(s.string(forKey: "token"), "xyz", "重复写要覆盖，不是新增一条")
        s.remove("token")
        XCTAssertNil(s.string(forKey: "token"))
    }

    func testMigrationMovesLegacyAndReports() {
        let s = MemoryTokenStore()
        let legacy: [String: Any] = ["token": "OLD-TOK", "userId": "OLD-UID", "serverURL": "http://h"]
        let migrated = TokenMigration.run(from: legacy, to: s, keys: ["token", "userId"])
        XCTAssertEqual(s.string(forKey: "token"), "OLD-TOK")
        XCTAssertEqual(s.string(forKey: "userId"), "OLD-UID")
        XCTAssertEqual(migrated.sorted(), ["token", "userId"])
        XCTAssertNil(s.string(forKey: "serverURL"), "不相关的键不该被搬")
    }

    func testMigrationKeepsExistingKeychainValue() {
        let s = MemoryTokenStore()
        s.set("NEW", forKey: "token")
        TokenMigration.run(from: ["token": "OLD"], to: s, keys: ["token"])
        XCTAssertEqual(s.string(forKey: "token"), "NEW", "Keychain 里已有的值优先，不能被旧明文覆盖")
    }

    func testMigrationSkipsEmptyLegacy() {
        let s = MemoryTokenStore()
        let migrated = TokenMigration.run(from: ["token": ""], to: s, keys: ["token"])
        XCTAssertTrue(migrated.isEmpty)
        XCTAssertNil(s.string(forKey: "token"))
    }
}

final class ImageCachePolicyTests: XCTestCase {

    func testInstallSetsSharedCache() {
        let cache = ImageCachePolicy.install()
        XCTAssertTrue(URLCache.shared === cache, "必须是同一个实例，AsyncImage 才会用到")
        XCTAssertEqual(cache.memoryCapacity, ImageCachePolicy.memoryBytes)
        XCTAssertEqual(cache.diskCapacity, ImageCachePolicy.diskBytes)
        XCTAssertGreaterThanOrEqual(cache.diskCapacity, 512 * 1024 * 1024, "至少 512MB，才装得下一千张海报")
    }

    func testCacheDirectoryIsUnderCaches() throws {
        guard let dir = ImageCachePolicy.cacheDirectory() else {
            throw XCTSkip("这台机器没有 caches 目录")
        }
        XCTAssertEqual(dir.lastPathComponent, "JellyfinImages")
    }

    func testClearRemovesCachedResponses() {
        ImageCachePolicy.install()
        let url = URL(string: "http://example.invalid/a.jpg")!
        let req = URLRequest(url: url)
        let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                   headerFields: ["Cache-Control": "public, max-age=31536000"])!
        URLCache.shared.storeCachedResponse(CachedURLResponse(response: resp, data: Data([1, 2, 3])), for: req)
        ImageCachePolicy.clear()
        XCTAssertNil(URLCache.shared.cachedResponse(for: req), "清空后必须查不到")
    }
}

final class DualEngineAndMultiSourceTests: XCTestCase {
    private func makeStream(index: Int = 0, type: String, codec: String?, videoRangeType: String? = nil) -> JFMediaStream {
        JFMediaStream(
            Index: index, streamType: type, Codec: codec, Language: "zho",
            DisplayTitle: nil, IsDefault: true, IsExternal: false,
            Width: nil, Height: nil, Channels: nil, BitRate: nil,
            VideoRange: nil, VideoRangeType: videoRangeType
        )
    }

    func testPlaybackBackendPolicyRouting() {
        let pgs = makeStream(index: 5, type: "Subtitle", codec: "pgssub")
        let ass = makeStream(index: 4, type: "Subtitle", codec: "ass")
        let dvVideo = makeStream(index: 0, type: "Video", codec: "hevc", videoRangeType: "DOVI")
        let eac3 = makeStream(index: 1, type: "Audio", codec: "eac3")
        let truehd = makeStream(index: 1, type: "Audio", codec: "truehd")
        let dts = makeStream(index: 1, type: "Audio", codec: "dts")

        // 音画规格优先：DoVi / TrueHD / DTS 走 AetherEngine（含同时挂 ASS 字幕的 4K 原盘）
        let dDv = PlaybackBackendPolicy.decide(preference: .auto, container: "mkv", streams: [dvVideo, truehd], selectedSubtitle: nil)
        XCTAssertEqual(dDv.backend, .aether)
        XCTAssertTrue(dDv.preferStaticDirectStream)

        let dDvWithAss = PlaybackBackendPolicy.decide(preference: .auto, container: "mkv", streams: [dvVideo, truehd, ass], selectedSubtitle: ass)
        XCTAssertEqual(dDvWithAss.backend, .aether)

        // 非 DoVi / 无损空间音频的重度 ASS（如普通 SDR+AAC 动画）走 MPVKit (libass)
        let sdrVideo = makeStream(index: 0, type: "Video", codec: "h264", videoRangeType: "SDR")
        let aac = makeStream(index: 1, type: "Audio", codec: "aac")
        let dAss = PlaybackBackendPolicy.decide(preference: .auto, container: "mkv", streams: [sdrVideo, aac, ass], selectedSubtitle: ass)
        XCTAssertEqual(dAss.backend, .mpv)

        // 位图字幕与普通 MKV 优先走 AetherEngine
        let dPgs = PlaybackBackendPolicy.decide(preference: .auto, container: "mp4", streams: [pgs], selectedSubtitle: pgs)
        XCTAssertEqual(dPgs.backend, .aether)
        XCTAssertTrue(dPgs.useEngineNativeSubtitles)

        // SMB 直链：带 DoVi 提示走 AetherEngineSMB；带 ASS 无 DoVi/无损轨走 MPVKit；Aether 不可用时回退 MPV
        let dSmbDv = PlaybackBackendPolicy.decide(
            preference: .auto, container: "mkv", streams: [], selectedSubtitle: nil,
            isDirectExternalURL: true, directURLScheme: "smb",
            hasDolbyVisionHint: true, hasSpatialOrLosslessAudioHint: true
        )
        XCTAssertEqual(dSmbDv.backend, .aether)

        let dSmbAss = PlaybackBackendPolicy.decide(
            preference: .auto, container: "mkv", streams: [], selectedSubtitle: nil,
            isDirectExternalURL: true, directURLScheme: "smb", hasAssDirectSubtitle: true
        )
        XCTAssertEqual(dSmbAss.backend, .mpv)

        let dSmbNoAether = PlaybackBackendPolicy.decide(
            preference: .auto, container: "mkv", streams: [], selectedSubtitle: nil,
            isDirectExternalURL: true, directURLScheme: "smb", aetherAvailable: false
        )
        XCTAssertEqual(dSmbNoAether.backend, .mpv)

        // 若未启用 AetherEngine，则平滑回退到 MPV / AVPlayer
        let dNoAetherMkv = PlaybackBackendPolicy.decide(
            preference: .auto, container: "mkv", streams: [dts], selectedSubtitle: nil, aetherAvailable: false
        )
        XCTAssertEqual(dNoAetherMkv.backend, .mpv)

        let dNoAetherDvMp4 = PlaybackBackendPolicy.decide(
            preference: .auto, container: "mp4", streams: [dvVideo, eac3], selectedSubtitle: nil, aetherAvailable: false
        )
        XCTAssertEqual(dNoAetherDvMp4.backend, .avplayer)

        // 双不可用时兜底 AVPlayer
        let dUnavailable = PlaybackBackendPolicy.decide(
            preference: .auto, container: "mkv", streams: [dts], selectedSubtitle: pgs,
            mpvAvailable: false, aetherAvailable: false
        )
        XCTAssertEqual(dUnavailable.backend, .avplayer)

        // 默认开关核对：默认选自动档，在 AppleTV6,2 上解析为 P8.1 直通 + 兼容音频；在现代设备上解析为曲线折叠 + 7.1.4
        XCTAssertEqual(PreferenceStorage.dolbyVisionP7Mode, .auto)
        XCTAssertEqual(PreferenceStorage.spatialAudioLayout, .auto)
        XCTAssertEqual(PreferenceStorage.dolbyVisionPanelMode, .auto)
    }

    func testWebDAVProtocolAndFilenameParser() {
        let baseURL = URL(string: "http://nas.example:5005/dav/Movies/")!
        let req = WebDAVProtocol.propfindRequest(url: baseURL, username: "alice", password: "secret")
        XCTAssertEqual(req.httpMethod, "PROPFIND")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Basic YWxpY2U6c2VjcmV0")

        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response><D:href>/dav/Movies/Sci-Fi/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>/dav/Movies/Big.Buck.Bunny.2024.2160p.UHD.DoVi.TrueHD.Atmos.mkv</D:href><D:propstat><D:prop><D:getcontentlength>4294967296</D:getcontentlength><D:resourcetype/></D:prop></D:propstat></D:response>
          <D:response><D:href>/dav/Movies/Big.Buck.Bunny.2024.2160p.UHD.DoVi.TrueHD.Atmos.zh.ass</D:href><D:propstat><D:prop><D:getcontentlength>65432</D:getcontentlength><D:resourcetype/></D:prop></D:propstat></D:response>
        </D:multistatus>
        """
        let entries = WebDAVProtocol.parseMultistatus(data: Data(xml.utf8), requestURL: baseURL)
        XCTAssertEqual(entries.count, 3)
        let video = entries.first(where: \.isVideo)!
        XCTAssertEqual(WebDAVProtocol.matchingSubtitles(for: video, in: entries).map(\.name), ["Big.Buck.Bunny.2024.2160p.UHD.DoVi.TrueHD.Atmos.zh.ass"])

        let parsed = FilenameParser.parse("Big.Buck.Bunny.S01E08.1080p.HDR.FLAC.mkv")
        XCTAssertEqual(parsed.cleanTitle, "Big Buck Bunny")
        XCTAssertEqual(parsed.season, 1)
        XCTAssertEqual(parsed.episode, 8)
        XCTAssertEqual(parsed.dynamicRange, "HDR")

        let bbParsed = FilenameParser.parse("Babylon.Berlin.S01E01.1080i.BluRay.REMUX.AVC.DTS-HD.MA.5.1.mkv")
        XCTAssertEqual(bbParsed.cleanTitle, "Babylon Berlin")
        XCTAssertEqual(bbParsed.resolution, "1080p")
        XCTAssertEqual(bbParsed.audioTag, "DTS-HD")

        let dtsxParsed = FilenameParser.parse("Tears.of.Steel.2021.2160p.DoVi.DTS-X.mkv")
        XCTAssertEqual(dtsxParsed.dynamicRange, "Dolby Vision")
        XCTAssertEqual(dtsxParsed.audioTag, "DTS:X")
    }

    func testMediaSourceStoreLocalHistoryAndEmbyFlavor() {
        let suiteName = "tvplayer.xctest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let tokens = MemoryTokenStore()

        let smb = SavedMediaSource(id: "s1", kind: .smb, name: "NAS", baseURL: "nas.example",
                                   username: "alice", shareName: "Movies", rootPath: "4K")
        XCTAssertEqual(smb.normalizedURL?.absoluteString, "smb://nas.example/Movies/4K")
        MediaSourceStore.upsert(smb, password: "pw1", defaults: defaults, tokenStore: tokens)
        XCTAssertEqual(MediaSourceStore.password(for: "s1", tokenStore: tokens), "pw1")

        let d2 = DirectPlayItem.fromRemoteFile(sourceId: "s1", sourceKind: .smb, fileName: "Show.S01E02.mkv",
                                               fileURL: URL(string: "http://127.0.0.1/Show.S01E02.mkv")!)
        let d1 = DirectPlayItem.fromRemoteFile(sourceId: "s1", sourceKind: .smb, fileName: "Show.S01E01.mkv",
                                               fileURL: URL(string: "http://127.0.0.1/Show.S01E01.mkv")!)
        XCTAssertEqual(DirectPlayItem.sortedPlaylist([d2, d1]).map(\.episode), [1, 2])

        LocalPlaybackStore.recordProgress(item: d1, position: 600, duration: 1200, defaults: defaults)
        XCTAssertEqual(Int(LocalPlaybackStore.resumeSeconds(for: d1.id, defaults: defaults)), 600)
        LocalPlaybackStore.recordProgress(item: d1, position: 1150, duration: 1200, defaults: defaults)
        XCTAssertEqual(LocalPlaybackStore.resumeSeconds(for: d1.id, defaults: defaults), 0)

        let embyEP = JellyfinEndpoints(baseURL: URL(string: "http://emby.example:8096")!,
                                       token: "emby-tok", userId: "u1", deviceId: "d1", flavor: .emby)
        XCTAssertEqual(embyEP.request("Users/u1/Views").value(forHTTPHeaderField: "X-Emby-Token"), "emby-tok")

        let smbRoot = MediaSourceStore.parseSMBDirectoryURL(URL(string: "smb://nas.example")!)
        XCTAssertEqual(smbRoot, SMBPathComponents(host: "nas.example", port: 445, share: nil, subpath: ""))

        let smbShare = MediaSourceStore.parseSMBDirectoryURL(URL(string: "smb://nas.example:4445/Media")!)
        XCTAssertEqual(smbShare, SMBPathComponents(host: "nas.example", port: 4445, share: "Media", subpath: ""))

        let smbSub = MediaSourceStore.parseSMBDirectoryURL(URL(string: "smb://nas.example/Media/TV/OpenMovies")!)
        XCTAssertEqual(smbSub, SMBPathComponents(host: "nas.example", port: 445, share: "Media", subpath: "TV/OpenMovies"))
    }

    func testLocalizationSwitching() {
        defer { L10n.override = nil }

        L10n.override = .zhHans
        XCTAssertFalse(L10n.isEnglish)
        XCTAssertEqual(L10n.t("设置", "Settings"), "设置")
        XCTAssertEqual(PlaybackSpeed.label(1.0), "正常")

        L10n.override = .en
        XCTAssertTrue(L10n.isEnglish)
        XCTAssertEqual(L10n.t("设置", "Settings"), "Settings")
        XCTAssertEqual(PlaybackSpeed.label(1.0), "Normal")
    }

    func testHardwareAutoResolutionAndLegacyStorageMigration() {
        XCTAssertTrue(DeviceHardware.isLegacyA10XAppleTV(machine: "AppleTV6,2", processorCount: 3))
        XCTAssertTrue(DeviceHardware.isLegacyA10XAppleTV(machine: "AppleTV6,2", processorCount: 6))
        XCTAssertFalse(DeviceHardware.isLegacyA10XAppleTV(machine: "AppleTV11,1", processorCount: 6))
        XCTAssertFalse(DeviceHardware.isLegacyA10XAppleTV(machine: "AppleTV14,1", processorCount: 6))
        XCTAssertFalse(DeviceHardware.isLegacyA10XAppleTV(machine: "Mac14,2", processorCount: 3))

        XCTAssertEqual(DolbyVisionP7Mode.auto.resolved(isLegacyA10X: true), .rpu81)
        XCTAssertEqual(DolbyVisionP7Mode.auto.resolved(isLegacyA10X: false), .curveFold)
        XCTAssertEqual(DolbyVisionP7Mode.curveFold.resolved(isLegacyA10X: true), .curveFold)
        XCTAssertEqual(DolbyVisionP7Mode.fromStorage("singleLayer"), .rpu81)
        XCTAssertEqual(DolbyVisionP7Mode.fromStorage(nil), .auto)

        XCTAssertEqual(SpatialAudioLayoutPreference.auto.resolved(isLegacyA10X: true), .layout714)
        XCTAssertEqual(SpatialAudioLayoutPreference.auto.resolved(isLegacyA10X: false), .layout714)
        XCTAssertEqual(SpatialAudioLayoutPreference.layout714.resolved(isLegacyA10X: true), .layout714)

        // 模拟器强制机型钩子（仅 Debug 构建生效）
        XCTAssertEqual(DeviceHardware.machineIdentifier(environment: ["FP_SIMULATE_MACHINE": "AppleTV6,2"]),
                       "AppleTV6,2")
        XCTAssertTrue(DeviceHardware.isLegacyA10XAppleTV(
            machine: DeviceHardware.machineIdentifier(environment: ["FP_SIMULATE_MACHINE": "AppleTV6,2"]),
            processorCount: 12
        ))
    }

    func testAetherBadgePrefersActualRuntimeState() {
        XCTAssertEqual(
            AetherBadgeFormatter.suffix(p7Mode: .rpu81, sourceIsDolbyVision: true,
                                       sourceDVProfile: 7, conversionToProfile81: true),
            "DV 8.1"
        )
        // 曲线折叠只有在引擎真实激活时才写“曲线折叠”。
        XCTAssertEqual(
            AetherBadgeFormatter.suffix(p7Mode: .curveFold, sourceIsDolbyVision: true,
                                       sourceDVProfile: 7, conversionToProfile81: true,
                                       foldActive: true),
            L10n.t("曲线折叠", "Curve Fold")
        )
        XCTAssertEqual(
            AetherBadgeFormatter.suffix(p7Mode: .curveFold, sourceIsDolbyVision: true,
                                       sourceDVProfile: 7, conversionToProfile81: true,
                                       foldActive: false),
            "DV 8.1"
        )
        XCTAssertEqual(
            AetherBadgeFormatter.suffix(p7Mode: .auto, sourceIsDolbyVision: true,
                                       sourceDVProfile: 7, conversionToProfile81: true),
            "DV 8.1"
        )
        // MEL 自动回退 8.1 时，不能误报双层合成。
        XCTAssertEqual(
            AetherBadgeFormatter.suffix(p7Mode: .dualLayer, sourceIsDolbyVision: true,
                                       sourceDVProfile: 7, conversionToProfile81: true,
                                       isLoopbackRoute: true),
            "DV 8.1"
        )
        XCTAssertEqual(
            AetherBadgeFormatter.suffix(p7Mode: .dualLayer, sourceIsDolbyVision: true,
                                       sourceDVProfile: 7, conversionToProfile81: false,
                                       isSoftwareRoute: true),
            L10n.t("双层合成", "Dual-Layer")
        )
        XCTAssertTrue(AetherBadgeFormatter.isDualLayerSoftwareEDRInactive(
            p7Mode: .dualLayer, sourceIsDolbyVision: true, sourceDVProfile: 7,
            conversionToProfile81: false, isSoftwareRoute: true, isSDRVideoFormat: true))
        XCTAssertFalse(AetherBadgeFormatter.isDualLayerSoftwareEDRInactive(
            p7Mode: .dualLayer, sourceIsDolbyVision: true, sourceDVProfile: 7,
            conversionToProfile81: false, isSoftwareRoute: true, isSDRVideoFormat: false))
        XCTAssertEqual(
            AetherBadgeFormatter.suffix(p7Mode: .rpu81, sourceIsDolbyVision: false,
                                       sourceDVProfile: nil, conversionToProfile81: false),
            ""
        )
    }

    func testSessionStreamIndexMappingAndPayload() {
        // 实测某片源：Jellyfin 额外挂了 Index 0 的外挂 PGS，因此内嵌流整体后移一位。
        let audio1 = JFMediaStream(Index: 2, streamType: "Audio", Codec: "truehd", Language: "eng",
                                   DisplayTitle: "TrueHD 7.1 Atmos", IsDefault: true, IsExternal: false,
                                   Width: nil, Height: nil, Channels: 8, BitRate: nil,
                                   VideoRange: nil, VideoRangeType: nil)
        let extPGS = JFMediaStream(Index: 0, streamType: "Subtitle", Codec: "pgssub", Language: nil,
                                   DisplayTitle: "未定义 - PGSSUB - 外部", IsDefault: false, IsExternal: true,
                                   Width: nil, Height: nil, Channels: nil, BitRate: nil,
                                   VideoRange: nil, VideoRangeType: nil)
        let pgs = JFMediaStream(Index: 5, streamType: "Subtitle", Codec: "hdmv_pgs_subtitle", Language: "chi",
                                DisplayTitle: "简英双语", IsDefault: true, IsExternal: false,
                                Width: nil, Height: nil, Channels: nil, BitRate: nil,
                                VideoRange: nil, VideoRangeType: nil)
        let ass = JFMediaStream(Index: 6, streamType: "Subtitle", Codec: "ass", Language: "chi",
                                DisplayTitle: "简体中字", IsDefault: false, IsExternal: false,
                                Width: nil, Height: nil, Channels: nil, BitRate: nil,
                                VideoRange: nil, VideoRangeType: nil)
        let engineAudio = [EngineTrackItem(id: 1, title: "TrueHD 7.1 Atmos", language: "eng",
                                           codec: "truehd", channels: 8, isDefault: true,
                                           isExternal: false, isSelected: true)]
        let engineSubs = [
            EngineTrackItem(id: 4, title: "简英双语", language: "chi", codec: "pgssub",
                            channels: nil, isDefault: true, isExternal: false, isSelected: true),
            EngineTrackItem(id: 5, title: "简体中字", language: "chi", codec: "ssa",
                            channels: nil, isDefault: false, isExternal: false, isSelected: false)
        ]

        let selected = SessionStreamIndexResolver.resolve(
            backend: .aether, selectedEngineAudioId: 1, selectedEngineSubtitleId: 4,
            engineAudioTracks: engineAudio, engineSubtitleTracks: engineSubs,
            fallbackAudioIndex: 2, fallbackSubtitleIndex: 5,
            audioStreams: [audio1], subtitleStreams: [extPGS, pgs, ass])
        XCTAssertEqual(selected.audio, 2, "引擎 AVStream id=1 应映射到 Jellyfin AudioStreamIndex=2")
        XCTAssertEqual(selected.subtitle, 5, "引擎 AVStream id=4 应映射到 Jellyfin SubtitleStreamIndex=5")

        let assSelected = SessionStreamIndexResolver.resolve(
            backend: .aether, selectedEngineAudioId: 1, selectedEngineSubtitleId: 5,
            engineAudioTracks: engineAudio, engineSubtitleTracks: engineSubs,
            fallbackAudioIndex: 2, fallbackSubtitleIndex: 5,
            audioStreams: [audio1], subtitleStreams: [extPGS, pgs, ass])
        XCTAssertEqual(assSelected.subtitle, 6, "引擎切到 ASS id=5 应映射到 Jellyfin Index=6")

        let subtitleOff = SessionStreamIndexResolver.resolve(
            backend: .aether, selectedEngineAudioId: 1, selectedEngineSubtitleId: nil,
            engineAudioTracks: engineAudio, engineSubtitleTracks: engineSubs,
            fallbackAudioIndex: 2, fallbackSubtitleIndex: 5,
            audioStreams: [audio1], subtitleStreams: [extPGS, pgs, ass])
        XCTAssertEqual(subtitleOff.audio, 2)
        XCTAssertNil(subtitleOff.subtitle, "引擎已加载字幕轨且用户关闭字幕后，上报不应继续带旧索引")

        let beforeTracks = SessionStreamIndexResolver.resolve(
            backend: .mpv, selectedEngineAudioId: nil, selectedEngineSubtitleId: nil,
            engineAudioTracks: [], engineSubtitleTracks: [],
            fallbackAudioIndex: 2, fallbackSubtitleIndex: 5,
            audioStreams: [audio1], subtitleStreams: [extPGS, pgs, ass])
        XCTAssertEqual(beforeTracks.audio, 2)
        XCTAssertEqual(beforeTracks.subtitle, 5)

        let av = SessionStreamIndexResolver.resolve(
            backend: .avplayer, selectedEngineAudioId: nil, selectedEngineSubtitleId: nil,
            engineAudioTracks: engineAudio, engineSubtitleTracks: engineSubs,
            fallbackAudioIndex: 2, fallbackSubtitleIndex: 5,
            audioStreams: [audio1], subtitleStreams: [extPGS, pgs, ass])
        XCTAssertEqual(av.audio, 2)
        XCTAssertEqual(av.subtitle, 5)

        let body = JellyfinSessionPayload.body(
            event: .progress, itemId: "ITEM", positionTicks: 123, isPaused: false,
            mediaSourceId: "SRC", playSessionId: "PLAY", playMethod: "DirectPlay",
            audioStreamIndex: selected.audio, subtitleStreamIndex: selected.subtitle)
        XCTAssertEqual(body["AudioStreamIndex"] as? Int, 2)
        XCTAssertEqual(body["SubtitleStreamIndex"] as? Int, 5)
        XCTAssertEqual(body["ItemId"] as? String, "ITEM")
        XCTAssertEqual(body["PlayMethod"] as? String, "DirectPlay")
    }

    func testPlaybackSettingsSnapshotDetectsChanges() {
        let applied = AetherPlaybackSettings(p7Mode: .auto, spatialLayout: .auto, panelMode: .auto)
        XCTAssertEqual(applied, AetherPlaybackSettings(p7Mode: .auto, spatialLayout: .auto, panelMode: .auto))
        XCTAssertNotEqual(applied, AetherPlaybackSettings(p7Mode: .auto, spatialLayout: .layout714, panelMode: .auto))
        XCTAssertNotEqual(applied, AetherPlaybackSettings(p7Mode: .curveFold, spatialLayout: .auto, panelMode: .auto))
        XCTAssertNotEqual(applied, AetherPlaybackSettings(p7Mode: .auto, spatialLayout: .auto, panelMode: .forceEnabled))
    }

    func testSubtitlePlanPreferBitmapForAether() {
        let engPGS = JFMediaStream(Index: 3, streamType: "Subtitle", Codec: "hdmv_pgs_subtitle", Language: "eng",
                                   DisplayTitle: "English PGS", IsDefault: false, IsExternal: false,
                                   Width: nil, Height: nil, Channels: nil, BitRate: nil, VideoRange: nil, VideoRangeType: nil)
        let chiPGS = JFMediaStream(Index: 4, streamType: "Subtitle", Codec: "hdmv_pgs_subtitle", Language: "chi",
                                   DisplayTitle: "简英双语", IsDefault: false, IsExternal: false,
                                   Width: nil, Height: nil, Channels: nil, BitRate: nil, VideoRange: nil, VideoRangeType: nil)
        let chiASS = JFMediaStream(Index: 5, streamType: "Subtitle", Codec: "ass", Language: "chi",
                                   DisplayTitle: "简体中字", IsDefault: true, IsExternal: false,
                                   Width: nil, Height: nil, Channels: nil, BitRate: nil, VideoRange: nil, VideoRangeType: nil)

        // AVPlayer / MPV 模式默认文本优先
        XCTAssertEqual(SubtitlePlan.pickDefault(from: [engPGS, chiPGS, chiASS], preferBitmap: false)?.Index, 5)
        // Aether 模式优先选同语种精修 PGS，且中文 PGS 优先于英文 PGS
        XCTAssertEqual(SubtitlePlan.pickDefault(from: [engPGS, chiASS, chiPGS], preferBitmap: true)?.Index, 4)
        XCTAssertEqual(SubtitlePlan.pickDefault(from: [engPGS, chiASS], preferBitmap: true)?.Index, 5)
    }

    func testSubtitleOverlayLayoutAspectFitAndDeoverlap() {
        let scopeRect = SubtitleOverlayLayout.aspectFitRect(
            videoWidth: 3840, videoHeight: 1608, pixelAspectRatio: 1.0,
            containerWidth: 1920, containerHeight: 1080
        )
        XCTAssertEqual(scopeRect.x, 0, accuracy: 0.5)
        XCTAssertEqual(scopeRect.width, 1920, accuracy: 0.5)
        XCTAssertEqual(scopeRect.height, 804, accuracy: 1.0)
        XCTAssertEqual(scopeRect.y, 138, accuracy: 1.0)

        let fallbackRect = SubtitleOverlayLayout.aspectFitRect(
            videoWidth: 0, videoHeight: 0, pixelAspectRatio: 1.0,
            containerWidth: 1920, containerHeight: 1080
        )
        XCTAssertEqual(fallbackRect.height, 1080, accuracy: 0.5)

        XCTAssertEqual(SubtitleOverlayLayout.anchors(for: 1).horizontal, .leading)
        XCTAssertEqual(SubtitleOverlayLayout.anchors(for: 1).vertical, .bottom)
        XCTAssertEqual(SubtitleOverlayLayout.anchors(for: 9).horizontal, .trailing)
        XCTAssertEqual(SubtitleOverlayLayout.anchors(for: 9).vertical, .top)

        let inputs = [
            SubtitleOverlayLayout.PositionedCueInput(id: 1, normalizedX: 0.05, normalizedY: 0.70, alignment: 1, estimatedWidth: 220, estimatedHeight: 44),
            SubtitleOverlayLayout.PositionedCueInput(id: 2, normalizedX: 0.05, normalizedY: 0.70, alignment: 1, estimatedWidth: 260, estimatedHeight: 44),
            SubtitleOverlayLayout.PositionedCueInput(id: 3, normalizedX: 0.85, normalizedY: 0.70, alignment: 3, estimatedWidth: 200, estimatedHeight: 44)
        ]
        let placed = SubtitleOverlayLayout.deoverlapPositionedCues(inputs, in: (1920, 1080), spacing: 6, edgePadding: 14)
        XCTAssertEqual(placed.count, 3)
        // 左下角两位演员名 X 重叠且同 Y，第二个应被推挤到第一个下方（>= maxY + 6）
        XCTAssertGreaterThanOrEqual(placed[1].rect.minY, placed[0].rect.maxY + 5.9)
        // 左边缘对齐在 anchorX (0.05 * 1920 = 96)
        XCTAssertEqual(placed[0].rect.minX, 96, accuracy: 0.5)
        // 右侧不同 X 区间的 cue 不受左侧推挤影响，保持原 Y
        XCTAssertEqual(placed[2].rect.minY, placed[0].rect.minY, accuracy: 0.5)

        // 按 sourceTime - delay 过滤当前时刻可见的字幕 cue
        XCTAssertFalse(SubtitleOverlayLayout.isCueActive(startTime: 10.0, endTime: 12.0, at: 9.9))
        XCTAssertTrue(SubtitleOverlayLayout.isCueActive(startTime: 10.0, endTime: 12.0, at: 10.0))
        XCTAssertTrue(SubtitleOverlayLayout.isCueActive(startTime: 10.0, endTime: 12.0, at: 11.9))
        XCTAssertFalse(SubtitleOverlayLayout.isCueActive(startTime: 10.0, endTime: 12.0, at: 12.0))
        XCTAssertTrue(SubtitleOverlayLayout.isCueActive(startTime: 10.0, endTime: 12.0, at: 13.0, delaySeconds: 2.0))
    }
}


final class SubtitleLayoutRegressionTests: XCTestCase {

    private func intersects(_ a: SubtitleOverlayRect, _ b: SubtitleOverlayRect) -> Bool {
        min(a.maxX, b.maxX) - max(a.minX, b.minX) > 0.01
            && min(a.maxY, b.maxY) - max(a.minY, b.minY) > 0.01
    }

    private func assertNoOverlapAndInside(_ boxes: [SubtitleOverlayLayout.TextCueBox],
                                          width: Double, height: Double,
                                          file: StaticString = #filePath, line: UInt = #line) {
        for (i, box) in boxes.enumerated() {
            XCTAssertGreaterThanOrEqual(box.rect.minX, -0.01, "box \(box.id) 越左界", file: file, line: line)
            XCTAssertGreaterThanOrEqual(box.rect.minY, -0.01, "box \(box.id) 越上界", file: file, line: line)
            XCTAssertLessThanOrEqual(box.rect.maxX, width + 0.01, "box \(box.id) 越右界", file: file, line: line)
            XCTAssertLessThanOrEqual(box.rect.maxY, height + 0.01, "box \(box.id) 越下界", file: file, line: line)
            for other in boxes[(i + 1)...] {
                XCTAssertFalse(intersects(box.rect, other.rect),
                               "box \(box.id) 与 box \(other.id) 重叠：\(box.rect) vs \(other.rect)",
                               file: file, line: line)
            }
        }
    }

    /// 片头并发字幕：左侧两行人物名（相近 \pos）、居中徽章、底部双语字幕、顶部无坐标注释。
    func testPrologueLayoutHasZeroOverlap() {
        let videoRect = SubtitleOverlayLayout.aspectFitRect(
            videoWidth: 3840, videoHeight: 2160, pixelAspectRatio: 1.0,
            containerWidth: 1920, containerHeight: 1080
        )
        XCTAssertEqual(videoRect.width, 1920, accuracy: 1.0)
        XCTAssertEqual(videoRect.height, 1080, accuracy: 1.0)

        let unpositioned: [SubtitleOverlayLayout.UnpositionedCueInput] = [
            // 底部-center 双语字幕（两条同时显示，旧实现 ZStack 同位相叠）
            .init(id: 101, alignment: 2, estimatedWidth: 980, estimatedHeight: 68),
            .init(id: 102, alignment: 2, estimatedWidth: 860, estimatedHeight: 68),
            // 顶部居中无坐标注释
            .init(id: 103, alignment: 8, estimatedWidth: 520, estimatedHeight: 48)
        ]
        let positioned: [SubtitleOverlayLayout.PositionedCueInput] = [
            // 左侧双行演员名：同一 \pos，旧实现完全叠在同一坐标
            .init(id: 1, normalizedX: 0.055, normalizedY: 0.72, alignment: 1,
                  estimatedWidth: 300, estimatedHeight: 46),
            .init(id: 2, normalizedX: 0.055, normalizedY: 0.72, alignment: 1,
                  estimatedWidth: 330, estimatedHeight: 46),
            // 居中徽章注释
            .init(id: 3, normalizedX: 0.50, normalizedY: 0.50, alignment: 5,
                  estimatedWidth: 420, estimatedHeight: 46),
            // 右下定位字幕：与底部对话字幕水平投影重叠，必须被推挤到其上方
            .init(id: 4, normalizedX: 0.73, normalizedY: 0.88, alignment: 3,
                  estimatedWidth: 280, estimatedHeight: 46)
        ]

        let boxes = SubtitleOverlayLayout.layoutTextCues(
            unpositioned: unpositioned,
            positioned: positioned,
            in: (videoRect.width, videoRect.height),
            horizontalPadding: 48,
            verticalPadding: 36,
            spacing: 10,
            positionedSpacing: 6,
            edgePadding: 14
        )
        XCTAssertEqual(boxes.count, 7)
        assertNoOverlapAndInside(boxes, width: videoRect.width, height: videoRect.height)

        let byId = Dictionary(uniqueKeysWithValues: boxes.map { ($0.id, $0.rect) })
        // 同组无坐标字幕按输入顺序垂直排列，间距 >= 10
        XCTAssertEqual(byId[102]!.minY, byId[101]!.maxY + 10, accuracy: 0.5)
        // 两位左侧演员名不再叠字
        XCTAssertGreaterThanOrEqual(byId[2]!.minY, byId[1]!.maxY + 5.9)
        // 右下定位 cue 被避让到底部字幕组上方
        XCTAssertLessThanOrEqual(byId[4]!.maxY, byId[101]!.minY)
    }

    /// 相近 \pos 的多条定位 cue 与全屏 letterbox 情况也应保持在有效 videoRect 内。
    func testLetterboxedPositionedCuesStayInsideVideoRect() {
        let videoRect = SubtitleOverlayLayout.aspectFitRect(
            videoWidth: 3840, videoHeight: 1608, pixelAspectRatio: 1.0,
            containerWidth: 1920, containerHeight: 1080
        )
        XCTAssertEqual(videoRect.height, 804, accuracy: 1.0)
        XCTAssertEqual(videoRect.y, 138, accuracy: 1.0)

        let inputs: [SubtitleOverlayLayout.PositionedCueInput] = [
            .init(id: 11, normalizedX: 0.5, normalizedY: 0.98, alignment: 2,
                  estimatedWidth: 700, estimatedHeight: 60),
            .init(id: 12, normalizedX: 0.5, normalizedY: 0.98, alignment: 2,
                  estimatedWidth: 720, estimatedHeight: 60),
            .init(id: 13, normalizedX: 0.02, normalizedY: 0.02, alignment: 7,
                  estimatedWidth: 360, estimatedHeight: 48)
        ]
        let placed = SubtitleOverlayLayout.deoverlapPositionedCues(
            inputs,
            in: (videoRect.width, videoRect.height),
            spacing: 6,
            edgePadding: 14
        )
        XCTAssertEqual(placed.count, 3)
        for p in placed {
            XCTAssertGreaterThanOrEqual(p.rect.minX, -0.01)
            XCTAssertGreaterThanOrEqual(p.rect.minY, -0.01)
            XCTAssertLessThanOrEqual(p.rect.maxX, videoRect.width + 0.01)
            XCTAssertLessThanOrEqual(p.rect.maxY, videoRect.height + 0.01)
        }
        for i in 0..<placed.count {
            for j in (i + 1)..<placed.count {
                XCTAssertFalse(intersects(placed[i].rect, placed[j].rect))
            }
        }
    }
}
