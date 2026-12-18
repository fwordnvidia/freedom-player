import Foundation

// Jellyfin 的 JSON 是 PascalCase，属性直接同名，省掉大段 CodingKeys。
// 唯一例外：字段名 Type 跟 Swift 的 `.Type` 元类型表达式冲突（编译器直接报错），
// 所以这两处改名 itemType / streamType，再用 CodingKeys 映射回 "Type"。

struct JFUser: Codable, Identifiable {
    var Id: String
    var Name: String
    var id: String { Id }
}

struct JFAuthResult: Codable {
    var User: JFUser
    var AccessToken: String
    var ServerId: String
}

struct JFItems<T: Codable>: Codable {
    var Items: [T]
    var TotalRecordCount: Int?
}

struct JFUserData: Codable {
    var PlaybackPositionTicks: Int64?
    var PlayedPercentage: Double?
    var Played: Bool?
    var UnplayedItemCount: Int?
    /// ISO 8601 字符串，Jellyfin 给的是 UTC（形如 `2026-11-04T09:12:33.1234567Z`）。
    /// 首页「继续观看」靠它排序 —— 没有这个字段就只能按服务器返回顺序瞎排。
    var LastPlayedDate: String?
    /// 收藏。详情页的收藏按钮靠它初始化，切换后要回写
    var IsFavorite: Bool?

    var progress: Double? {
        if let p = PlayedPercentage, p > 0 { return min(p / 100, 1) }
        return nil
    }
}

struct JFImageTags: Codable {
    var Primary: String?
    var Backdrop: String?
    var Logo: String?
    var Thumb: String?
}

struct JFMediaStream: Codable, Identifiable {
    var Index: Int
    var streamType: String          // JSON: "Type" — Video / Audio / Subtitle / EmbeddedImage
    var Codec: String?
    var Language: String?
    var DisplayTitle: String?
    var IsDefault: Bool?
    var IsExternal: Bool?
    var Width: Int?
    var Height: Int?
    var Channels: Int?
    var BitRate: Int?
    var VideoRange: String?         // "SDR" / "HDR"
    var VideoRangeType: String?     // "DOVI" 表示 Dolby Vision

    enum CodingKeys: String, CodingKey {
        case Index, Codec, Language, DisplayTitle, IsDefault, IsExternal
        case Width, Height, Channels, BitRate, VideoRange, VideoRangeType
        case streamType = "Type"
    }

    var id: Int { Index }

    var isDolbyVision: Bool {
        (VideoRangeType?.contains("DOVI") ?? false) || (VideoRange?.uppercased() == "DOVI")
    }

    var isVideo: Bool { streamType == "Video" }
    var isAudio: Bool { streamType == "Audio" }
    var isSubtitle: Bool { streamType == "Subtitle" }
}

struct JFMediaSource: Codable, Identifiable {
    var Id: String
    var Name: String?
    var Container: String?
    var Path: String?
    var Size: Int64?
    var MediaStreams: [JFMediaStream]?
    var SupportsDirectPlay: Bool?
    var SupportsDirectStream: Bool?
    var SupportsTranscoding: Bool?
    /// 服务端协商好的完整播放地址（相对路径，带 ApiKey）。
    /// **不要自己拼 master.m3u8** —— 手工拼的 URL 少了 DeviceProfile 协商出来的
    /// MaxFramerate / SegmentContainer / SubtitleMethod 等参数，服务端会退回 mpegts + 只出音频轨，
    /// 表现就是「只有声音没画面」。实测同一个条目：
    ///   手工拼  → BANDWIDTH=640000  mpegts  .ts 分片
    ///   用这个  → BANDWIDTH=32106799 fMP4    .mp4 分片
    var TranscodingUrl: String?
    var TranscodingContainer: String?
    var TranscodingSubProtocol: String?

    var id: String { Id }
}

struct JFPlaybackInfo: Codable {
    var MediaSources: [JFMediaSource]?
    var PlaySessionId: String?
}

struct JFItem: Codable, Identifiable {
    var Id: String
    var Name: String
    var itemType: String?           // JSON: "Type" — Movie / Series / Season / Episode / CollectionFolder
    var Overview: String?
    var ProductionYear: Int?
    var OfficialRating: String?
    var CommunityRating: Double?
    var RunTimeTicks: Int64?
    var IndexNumber: Int?
    var ParentIndexNumber: Int?
    var SeriesName: String?
    var SeasonName: String?
    var ImageTags: JFImageTags?
    var BackdropImageTags: [String]?
    /// 服务端算好的模糊图占位（类型 → tag → blurhash），用它当占位可避免「黑块 → 突然出现」
    var ImageBlurHashes: JFImageBlurHashes?
    var UserData: JFUserData?
    var MediaSources: [JFMediaSource]?
    var MediaStreams: [JFMediaStream]?
    var SeriesId: String?
    var SeasonId: String?
    var ParentId: String?
    var Chapters: [JFChapter]?
    /// "movies" / "tvshows" / "music" —— 首页按这个类型分栏
    var CollectionType: String?

    enum CodingKeys: String, CodingKey {
        case Id, Name, Overview, ProductionYear, OfficialRating, CommunityRating
        case RunTimeTicks, IndexNumber, ParentIndexNumber, SeriesName, SeasonName
        case ImageTags, BackdropImageTags, ImageBlurHashes, UserData, MediaSources, MediaStreams
        case SeriesId, SeasonId, ParentId, Chapters, CollectionType
        case itemType = "Type"
    }

    var id: String { Id }

    var runtimeText: String? {
        guard let t = RunTimeTicks, t > 0 else { return nil }
        let minutes = Int(t / 600_000_000)
        return "\(minutes / 60)h\(minutes % 60)m"
    }

    var episodeLabel: String? {
        guard itemType == "Episode", let s = ParentIndexNumber, let e = IndexNumber else { return nil }
        return String(format: "S%02dE%02d", s, e)
    }

    var isPlayable: Bool {
        itemType == "Movie" || itemType == "Episode" || itemType == "Video"
    }

    /// 首屏大图：优先 Backdrop，没有就退回主图。
    /// 实测 Season/Episode 只有 Primary 没有 Backdrop，直接用 Backdrop 会拿到 404 空白。
    var heroImage: (type: String, tag: String)? {
        if let t = BackdropImageTags?.first { return ("Backdrop", t) }
        if let t = ImageTags?.Primary { return ("Primary", t) }
        return nil
    }

    /// 竖版海报位：优先主图（Primary 才是海报），没有才退回 Backdrop。
    /// 与 heroImage 的优先级正好相反，别搞混。
    var posterImage: (type: String, tag: String)? {
        if let t = ImageTags?.Primary { return ("Primary", t) }
        if let t = BackdropImageTags?.first { return ("Backdrop", t) }
        return nil
    }

    /// 当前客户端专注视频播放，过滤掉纯音乐/有声书/电子书/相册等非视频媒体库。
    var isSupportedVideoLibrary: Bool {
        let ct = (CollectionType ?? "").lowercased()
        if ["music", "audiobooks", "books", "photos"].contains(ct) {
            return false
        }
        if ct.isEmpty {
            let name = Name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if name == "music" || name == "音乐" { return false }
        }
        return true
    }
}

/// 章节（`/Items/{id}` 的 `Chapters` 字段）。
/// 片头跳过在拿不到 MediaSegments 时靠它兜底：第一章叫 "OP/片头" 就当片头。
struct JFChapter: Codable {
    var Name: String?
    var StartPositionTicks: Int64?
    var EndPositionTicks: Int64?
    var ImageTag: String?
}

/// Jellyfin 的 `ImageBlurHashes`：每种图片类型一份「tag → blurhash」表。
/// 客户端拿 tag 去查，就能在真正下载前先铺一层模糊底色。
struct JFImageBlurHashes: Codable, Equatable {
    var Primary: [String: String]?
    var Backdrop: [String: String]?
    var Logo: [String: String]?
    var Thumb: [String: String]?

    /// 按图片类型 + tag 查 blurred hash
    func blurHash(for type: String, tag: String?) -> String? {
        guard let tag else { return nil }
        let table: [String: String]?
        switch type.lowercased() {
        case "primary":  table = Primary
        case "backdrop": table = Backdrop
        case "logo":     table = Logo
        case "thumb":    table = Thumb
        default:         table = nil
        }
        return table?[tag] ?? table?.values.first
    }
}
