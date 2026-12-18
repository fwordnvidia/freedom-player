import Foundation

// MARK: - 假数据
//
// 只服务 `AppEnvironment.mockMode`：CI 里没有 Jellyfin，但截图必须是有内容的界面。
//
// 刻意做成「有长标题、有进度、有未看角标、有已看」—— 这些正是最容易出布局问题的地方
// （卡片顶边参差、角标飞出、标题两行裁切），截图能一眼看出来。

enum MockContent {

    static func userData(progress: Double? = nil,
                         played: Bool = false,
                         unplayed: Int? = nil) -> JFUserData {
        JFUserData(PlaybackPositionTicks: nil,
                   PlayedPercentage: progress.map { $0 * 100 },
                   Played: played,
                   UnplayedItemCount: unplayed,
                   LastPlayedDate: nil,
                   IsFavorite: false)
    }

    static func series(_ id: String, _ name: String,
                       year: Int? = 2022,
                       rating: String? = "TV-MA",
                       overview: String? = nil,
                       progress: Double? = nil,
                       unplayed: Int? = nil) -> JFItem {
        JFItem(
            Id: id, Name: name, itemType: "Series", Overview: overview,
            ProductionYear: year, OfficialRating: rating, CommunityRating: 8.6,
            RunTimeTicks: 2_700_000_000, IndexNumber: nil, ParentIndexNumber: nil,
            SeriesName: nil, SeasonName: nil,
            ImageTags: nil, BackdropImageTags: nil, ImageBlurHashes: nil,
            UserData: userData(progress: progress, unplayed: unplayed),
            MediaSources: nil, MediaStreams: nil,
            SeriesId: nil, SeasonId: nil, ParentId: nil, Chapters: nil
        )
    }

    static func episode(_ id: String, _ seriesName: String, season: Int, number: Int,
                        name: String, progress: Double? = nil) -> JFItem {
        JFItem(
            Id: id, Name: name, itemType: "Episode",
            Overview: "这一集的简介会占两行，用来检查剧集行里文字被裁切的情况。",
            ProductionYear: 2022, OfficialRating: "TV-MA", CommunityRating: 8.2,
            RunTimeTicks: 1_500_000_000, IndexNumber: number, ParentIndexNumber: season,
            SeriesName: seriesName, SeasonName: "第 \(season) 季",
            ImageTags: nil, BackdropImageTags: nil, ImageBlurHashes: nil,
            UserData: userData(progress: progress),
            MediaSources: nil, MediaStreams: nil,
            SeriesId: "series-\(seriesName)", SeasonId: "season-\(season)",
            ParentId: nil, Chapters: nil
        )
    }

    /// 首页「继续观看」
    static var resume: [JFItem] {
        [
            series("r1", "Big Buck Bunny", year: 2008,
                   overview: "一部开放授权的动画短片，用于测试长简介、进度条与继续观看布局。",
                   progress: 0.42),
            series("r2", "Sintel", year: 2010,
                   overview: "一部开放授权的奇幻短片，用来测试剧集卡片与多行标题。",
                   progress: 0.68, unplayed: 8),
            series("r3", "Tears of Steel", year: 2012, progress: 0.15),
            series("r4", "Elephants Dream", year: 2006, progress: 0.77, unplayed: 30),
            series("r5", "Cosmos Laundromat", year: 2015, progress: 0.05),
            series("r6", "Spring", year: 2019, progress: 0.93),
            series("r7", "Caminandes", year: 2013, progress: 0.31, unplayed: 9),
            series("r8", "Charge", year: 2022, progress: 0.58),
        ]
    }

    /// 首页「最近添加」
    static var latest: [JFItem] {
        [
            series("l1", "一部名字特别长以至于一定会换行两行的剧集标题", year: 2023),
            series("l2", "Big Buck Bunny", year: 2008, unplayed: 30),
            series("l3", "Sintel", year: 2010),
            series("l4", "Tears of Steel", year: 2012),
            series("l5", "Elephants Dream", year: 2006, unplayed: 9),
            series("l6", "Cosmos Laundromat", year: 2015),
            series("l7", "Spring", year: 2019, unplayed: 4),
            series("l8", "Caminandes", year: 2013),
            series("l9", "Agent 327", year: 2017),
            series("l10", "Coffee Run", year: 2020),
        ]
    }

    /// 「全部媒体库」页
    static var libraries: [JFItem] {
        [
            library("lib-tv", "电视剧"),
            library("lib-movie", "电影"),
        ]
    }

    private static func library(_ id: String, _ name: String) -> JFItem {
        JFItem(
            Id: id, Name: name, itemType: "CollectionFolder", Overview: nil,
            ProductionYear: nil, OfficialRating: nil, CommunityRating: nil,
            RunTimeTicks: nil, IndexNumber: nil, ParentIndexNumber: nil,
            SeriesName: nil, SeasonName: nil,
            ImageTags: nil, BackdropImageTags: nil, ImageBlurHashes: nil,
            UserData: userData(), MediaSources: nil, MediaStreams: nil,
            SeriesId: nil, SeasonId: nil, ParentId: nil, Chapters: nil
        )
    }

    /// 媒体库横排
    static var tvShows: [JFItem] { latest }

    /// 详情页：季列表
    static var seasons: [JFItem] {
        (1...2).map { s in
            JFItem(
                Id: "season-\(s)", Name: "第 \(s) 季", itemType: "Season", Overview: nil,
                ProductionYear: 2022, OfficialRating: nil, CommunityRating: nil,
                RunTimeTicks: nil, IndexNumber: nil, ParentIndexNumber: nil,
                SeriesName: "Big Buck Bunny", SeasonName: "第 \(s) 季",
                ImageTags: nil, BackdropImageTags: nil, ImageBlurHashes: nil,
                UserData: userData(), MediaSources: nil, MediaStreams: nil,
                SeriesId: "r1", SeasonId: nil, ParentId: nil, Chapters: nil
            )
        }
    }

    static func episodes(season: Int) -> [JFItem] {
        (1...6).map { n in
            episode("e-\(season)-\(n)", "Big Buck Bunny",
                    season: season, number: n,
                    name: n == 1 ? "第一集 一个很长的剧集名字用来测试是否被裁切" : "第 \(n) 集",
                    progress: n == 1 ? 0.35 : nil)
        }
    }

    // MARK: - 路线 2 多源 Mock 数据

    static var mediaSources: [SavedMediaSource] {
        [
            SavedMediaSource(id: "mock-webdav", kind: .webdav, name: L10n.t("家庭 NAS WebDAV", "Home NAS WebDAV"),
                             baseURL: "http://nas.example:5005/dav", username: "media"),
            SavedMediaSource(id: "mock-smb", kind: .smb, name: L10n.t("家庭 4K 原盘 SMB", "Home 4K Remux SMB"),
                             baseURL: "nas.example", username: "guest", shareName: "Movies"),
            SavedMediaSource(id: "mock-emby", kind: .emby, name: L10n.t("客厅 Emby 服务器", "Living Room Emby"),
                             baseURL: "http://emby.example:8096", username: "admin"),
            SavedMediaSource(id: "mock-direct", kind: .directURL, name: L10n.t("4K HDR 测试直链", "4K HDR Test URL"),
                             baseURL: "http://media.example/demo.mkv")
        ]
    }

    static var directVideos: [DirectPlayItem] {
        [
            DirectPlayItem(
                id: "mock-direct-1",
                sourceId: "mock-webdav",
                sourceKind: .webdav,
                title: "Big Buck Bunny",
                displaySubtitle: "2008",
                url: URL(string: "http://nas.example:5005/dav/Big.Buck.Bunny.2008.2160p.REMUX.DV.TrueHD.mkv")!,
                headers: [:],
                externalSubtitles: [
                    DirectSubtitleFile(id: "sub1", title: "Bilingual.ass",
                                       url: URL(string: "http://nas.example:5005/dav/Big.Buck.Bunny.zh.ass")!)
                ],
                posterURL: AppEnvironment.mockImageURL("direct-bunny", width: 500, height: 750),
                backdropURL: nil,
                overview: "一部开放授权的 Blender 动画短片，用于测试 4K HDR 与 TrueHD 信息展示。",
                year: 2008,
                resolutionTag: "4K",
                dynamicRangeTag: "Dolby Vision",
                audioTag: "TrueHD Atmos",
                fileSize: 78_400_000_000,
                season: nil,
                episode: nil,
                seriesTitle: nil
            ),
            DirectPlayItem(
                id: "mock-direct-2",
                sourceId: "mock-webdav",
                sourceKind: .webdav,
                title: "Sintel",
                displaySubtitle: "S01E01",
                url: URL(string: "http://nas.example:5005/dav/Sintel.S01E01.1080p.HDR.FLAC.mkv")!,
                headers: [:],
                externalSubtitles: [
                    DirectSubtitleFile(id: "sub2", title: "Bilingual.ass",
                                       url: URL(string: "http://nas.example:5005/dav/Sintel.S01E01.chs.ass")!)
                ],
                posterURL: AppEnvironment.mockImageURL("direct-sintel", width: 500, height: 750),
                backdropURL: nil,
                overview: "一部开放授权的动画短片，用于测试 1080p HDR 与多音轨信息展示。",
                year: 2010,
                resolutionTag: "1080p",
                dynamicRangeTag: "HDR",
                audioTag: "FLAC",
                fileSize: 2_350_000_000,
                season: 1,
                episode: 1,
                seriesTitle: "Sintel"
            )
        ]
    }

    static var localWatchRecords: [LocalWatchRecord] {
        let items = directVideos
        return [
            LocalWatchRecord(item: items[0], positionSeconds: 4120, durationSeconds: 9960,
                             updatedAt: Date(), completed: false),
            LocalWatchRecord(item: items[1], positionSeconds: 760, durationSeconds: 1620,
                             updatedAt: Date().addingTimeInterval(-3600), completed: false)
        ]
    }
}
