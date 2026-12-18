import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import TVPlayerCore

/// 连播队列 / 音轨字幕偏好 / 搜索。对应 `Tests/nextepisode_harness.swift` 的
/// 那 137 条断言，这里给 CI 一个标准入口。
final class NextEpisodeTests: XCTestCase {

    private func refs(_ range: [Int], season: Int) -> [EpisodeRef] {
        range.map { EpisodeRef(id: "S\(season)E\($0)", season: season, index: $0, name: "E\($0)") }
    }

    private var series: [EpisodeRef] { refs(Array(1...10), season: 1) + refs(Array(1...10), season: 2) }

    func testOrderingSortsBySeasonThenEpisode() {
        XCTAssertEqual(NextEpisode.ordered(series).first?.id, "S1E1")
        XCTAssertEqual(NextEpisode.ordered(series).last?.id, "S2E10")
        XCTAssertEqual(NextEpisode.ordered(series.reversed()).first?.id, "S1E1",
                       "倒序输入也要正过来")
    }

    func testOrderingIsStableForDuplicates() {
        let dup = [EpisodeRef(id: "x", season: 1, index: 1, name: "A"),
                   EpisodeRef(id: "y", season: 1, index: 1, name: "B")]
        XCTAssertEqual(NextEpisode.ordered(dup).map(\.id), ["x", "y"])
    }

    func testNextCrossesSeasons() {
        XCTAssertEqual(NextEpisode.next(after: "S1E10", in: series)?.id, "S2E1",
                       "S1E10 之后必须是 S2E1，不能在第一季末停住")
        XCTAssertEqual(NextEpisode.next(after: "S1E1", in: series)?.id, "S1E2")
        XCTAssertNil(NextEpisode.next(after: "S2E10", in: series))
        XCTAssertNil(NextEpisode.next(after: "missing", in: series))
        XCTAssertNil(NextEpisode.next(after: "S1E1", in: []))
    }

    func testPreviousCrossesSeasons() {
        XCTAssertEqual(NextEpisode.previous(before: "S2E1", in: series)?.id, "S1E10")
        XCTAssertNil(NextEpisode.previous(before: "S1E1", in: series))
    }

    func testPosition() {
        let p = NextEpisode.position(of: "S2E3", in: series)
        XCTAssertEqual(p?.index, 13)
        XCTAssertEqual(p?.total, 20)
        XCTAssertNil(NextEpisode.position(of: "missing", in: series))
    }

    func testEpisodeRefLabelFallsBackToName() {
        let noNumbers = EpisodeRef(id: "a", season: nil, index: nil, name: "特别篇")
        XCTAssertEqual(noNumbers.label, "特别篇")
        XCTAssertEqual(EpisodeRef(id: "b", season: 2, index: 3, name: "x").label, "S02E03")
    }
}

final class UpNextPolicyTests: XCTestCase {

    func testCountdown() {
        XCTAssertEqual(UpNextPolicy.countdown(at: 1490, duration: 1500), 10)
        XCTAssertEqual(UpNextPolicy.countdown(at: 1490.2, duration: 1500), 10)
        XCTAssertEqual(UpNextPolicy.countdown(at: 1499.5, duration: 1500), 1)
        XCTAssertNil(UpNextPolicy.countdown(at: 1480, duration: 1500))
        XCTAssertNil(UpNextPolicy.countdown(at: 1500, duration: 1500))
        XCTAssertNil(UpNextPolicy.countdown(at: 0, duration: 0))
        XCTAssertNil(UpNextPolicy.countdown(at: .nan, duration: 1500))
    }

    func testShouldAdvance() {
        XCTAssertTrue(UpNextPolicy.shouldAdvance(autoPlay: true, hasNext: true,
                                                 userCancelled: false, nearEnd: true))
        XCTAssertFalse(UpNextPolicy.shouldAdvance(autoPlay: false, hasNext: true,
                                                  userCancelled: false, nearEnd: true))
        XCTAssertFalse(UpNextPolicy.shouldAdvance(autoPlay: true, hasNext: false,
                                                  userCancelled: false, nearEnd: true))
        XCTAssertFalse(UpNextPolicy.shouldAdvance(autoPlay: true, hasNext: true,
                                                  userCancelled: true, nearEnd: true))
        XCTAssertFalse(UpNextPolicy.shouldAdvance(autoPlay: true, hasNext: true,
                                                  userCancelled: false, nearEnd: false))
    }

    func testNearEnd() {
        XCTAssertTrue(UpNextPolicy.isNearEnd(seconds: 1499, duration: 1500))
        XCTAssertTrue(UpNextPolicy.isNearEnd(seconds: 1500, duration: 1500))
        XCTAssertFalse(UpNextPolicy.isNearEnd(seconds: 1490, duration: 1500))
        XCTAssertFalse(UpNextPolicy.isNearEnd(seconds: 10, duration: 0))
    }
}

final class TrackPreferenceTests: XCTestCase {

    private func stream(_ idx: Int, _ lang: String?, _ title: String) -> TrackDescriptor {
        TrackDescriptor(stream: JFMediaStream(Index: idx, streamType: "Audio",
                                              Language: lang, DisplayTitle: title))
    }

    func testLanguageNormalization() {
        XCTAssertEqual(LanguageCode.normalize("jpn"), "ja")
        XCTAssertEqual(LanguageCode.normalize("ja-JP"), "ja")
        XCTAssertEqual(LanguageCode.normalize("ENG"), "en")
        XCTAssertEqual(LanguageCode.normalize("chi"), "zh")
        XCTAssertEqual(LanguageCode.normalize("zh-Hant"), "zh")
        XCTAssertEqual(LanguageCode.normalize("chs"), "zh")
        XCTAssertNil(LanguageCode.normalize("und"))
        XCTAssertNil(LanguageCode.normalize(""))
        XCTAssertNil(LanguageCode.normalize(nil))
        XCTAssertEqual(LanguageCode.normalize("xx"), "xx")
        XCTAssertNil(LanguageCode.normalize("fil"), "未知三字母码不瞎猜")
    }

    func testKeywordStripsFormatHints() {
        XCTAssertEqual(TrackMatcher.keyword("简体中文 (ASS)"), "简体中文")
        XCTAssertEqual(TrackMatcher.keyword("[SRT] English"), "English")
        XCTAssertNil(TrackMatcher.keyword("   "))
        XCTAssertNil(TrackMatcher.keyword(String(repeating: "长", count: 30)))
    }

    func testLanguageFirstThenTitleThenIndex() {
        let ja = stream(1, "jpn", "Japanese 5.1 (DTS-HD MA)")
        let en = stream(2, "eng", "English 5.1")
        let comment = stream(3, "jpn", "Japanese Commentary")

        XCTAssertEqual(TrackMatcher.match(TrackPreference(language: "ja"),
                                          in: [ja, en, comment])?.index, 1)
        XCTAssertEqual(TrackMatcher.match(TrackPreference(language: "ja", title: "Commentary"),
                                          in: [ja, en, comment])?.index, 3)
        XCTAssertEqual(TrackMatcher.match(TrackPreference(index: 2), in: [ja, en])?.index, 2)
    }

    func testTrackOrderChangeStillMatches() {
        let ja = stream(1, "jpn", "Japanese 5.1")
        let en = stream(2, "eng", "English 5.1")
        let comment = stream(3, "jpn", "Japanese Commentary")
        let reordered = [comment, en, ja]
        XCTAssertEqual(TrackMatcher.match(TrackPreference(language: "ja", title: "Japanese 5.1"),
                                          in: reordered)?.index, 1,
                       "轨道顺序变了，带标题的偏好仍然命中主音轨")
    }

    func testChineseSimplifiedDisambiguation() {
        let tracks = [stream(3, "chi", "繁体中文"), stream(4, "chi", "简体中文")]
        XCTAssertEqual(TrackMatcher.match(TrackPreference(language: "zh", title: "简体"),
                                          in: tracks)?.index, 4)
    }

    func testDisabledNeverMatches() {
        XCTAssertNil(TrackMatcher.match(.disabledPreference, in: [stream(1, "jpn", "J")]))
        XCTAssertNil(TrackMatcher.match(nil, in: [stream(1, "jpn", "J")]))
        XCTAssertNil(TrackMatcher.match(TrackPreference(language: "ko"),
                                        in: [stream(1, "jpn", "J")]))
    }

    func testCodecRoundTrip() {
        let pref = TrackPreference(language: "ja", title: "Japanese 5.1", index: 1)
        let raw = TrackPreferenceCodec.encode(pref)
        XCTAssertNotNil(raw)
        XCTAssertEqual(TrackPreferenceCodec.decode(raw!), pref)
        XCTAssertNil(TrackPreferenceCodec.decode("not json"))
        XCTAssertNil(TrackPreferenceCodec.decode(nil))
        XCTAssertEqual(TrackPreferenceCodec.decode(#"{"disabled":true}"#)?.disabled, true)
    }

    func testScopeKey() {
        XCTAssertEqual(TrackPreferenceKey.scope(seriesId: "s1", itemId: "e9"), "s1")
        XCTAssertEqual(TrackPreferenceKey.scope(seriesId: nil, itemId: "m7"), "m7")
        XCTAssertEqual(TrackPreferenceKey.scope(seriesId: "", itemId: "m7"), "m7")
        XCTAssertNotEqual(TrackPreferenceKey.audio(scope: "x"),
                          TrackPreferenceKey.subtitle(scope: "x"))
    }
}

final class SearchTests: XCTestCase {

    private var endpoints: JellyfinEndpoints {
        JellyfinEndpoints(baseURL: URL(string: "https://jf.local")!,
                          token: "T", userId: "U", deviceId: "D")
    }

    private func query(_ req: URLRequest, _ name: String) -> String? {
        URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == name })?.value
    }

    func testSearchRequest() {
        let req = endpoints.searchRequest(term: "动画")
        XCTAssertEqual(req.url?.path, "/Users/U/Items")
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertEqual(query(req, "searchTerm"), "动画")
        XCTAssertEqual(query(req, "Recursive"), "true")
        XCTAssertEqual(query(req, "IncludeItemTypes"), "Movie,Series,Episode,BoxSet,Video")
        XCTAssertTrue(req.value(forHTTPHeaderField: "Authorization")?
            .contains("Token=\"T\"") == true)
    }

    func testSeriesEpisodesRequestHasNoSeasonId() {
        let req = endpoints.seriesEpisodesRequest(seriesId: "series-1")
        XCTAssertEqual(req.url?.path, "/Shows/series-1/Episodes")
        XCTAssertEqual(query(req, "UserId"), "U")
        XCTAssertNil(query(req, "SeasonId"), "带了 SeasonId 就只能拿到当前季，跨季连播会断")
    }

    func testNormalizeAndRank() {
        XCTAssertEqual(SearchRanking.normalize("  动画 "), "动画")
        XCTAssertNil(SearchRanking.normalize("   "))

        let items = [JFItem(Id: "e1", Name: "第 1 集", itemType: "Episode"),
                     JFItem(Id: "m1", Name: "电影", itemType: "Movie"),
                     JFItem(Id: "s1", Name: "剧集", itemType: "Series")]
        XCTAssertEqual(SearchRanking.rank(items).map(\.Id), ["s1", "m1", "e1"])
        XCTAssertTrue(SearchRanking.hasPlayable([items[1]]))
        XCTAssertFalse(SearchRanking.hasPlayable([items[2]]))
    }
}

final class PlaybackSpeedTests: XCTestCase {

    func testLabels() {
        defer { L10n.override = nil }
        L10n.override = .zhHans
        XCTAssertEqual(PlaybackSpeed.label(1.0), "正常")
        L10n.override = .en
        XCTAssertEqual(PlaybackSpeed.label(1.0), "Normal")
        XCTAssertEqual(PlaybackSpeed.label(1.5), "1.5×")
        XCTAssertEqual(PlaybackSpeed.label(2.0), "2×")
        XCTAssertEqual(PlaybackSpeed.label(0.75), "0.75×")
        XCTAssertEqual(PlaybackSpeed.label(0.5), "0.5×")
    }

    func testStepping() {
        XCTAssertEqual(PlaybackSpeed.next(after: 1.0), 1.25)
        XCTAssertEqual(PlaybackSpeed.next(after: 1.0, forward: false), 0.75)
        XCTAssertEqual(PlaybackSpeed.next(after: 2.0), 2.0)
        XCTAssertEqual(PlaybackSpeed.next(after: 0.5, forward: false), 0.5)
        XCTAssertEqual(PlaybackSpeed.next(after: 3.0), 2.0)
        XCTAssertEqual(PlaybackSpeed.options.count, 6)
    }
}
