import Foundation

/// 外挂字幕文件描述（用于 WebDAV / SMB / 直链）
struct DirectSubtitleFile: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var title: String
    var url: URL
    var headers: [String: String]
    var format: String?

    init(id: String = UUID().uuidString,
         title: String,
         url: URL,
         headers: [String: String] = [:],
         format: String? = nil) {
        self.id = id
        self.title = title
        self.url = url
        self.headers = headers
        self.format = format
    }
}

/// 脱离 Jellyfin 的通用直连播放条目（WebDAV / SMB / 任意流媒体直链）
struct DirectPlayItem: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var sourceId: String
    var sourceKind: MediaSourceKind
    var title: String
    var displaySubtitle: String?
    var url: URL
    var headers: [String: String]
    var externalSubtitles: [DirectSubtitleFile]
    var posterURL: URL?
    var backdropURL: URL?
    var overview: String?
    var year: Int?
    var resolutionTag: String?
    var dynamicRangeTag: String?
    var audioTag: String?
    var fileSize: Int64?
    var season: Int?
    var episode: Int?
    var seriesTitle: String?

    var containerExtension: String {
        url.pathExtension.lowercased()
    }

    var badgeSummary: [String] {
        var tags: [String] = []
        if let resolutionTag, !resolutionTag.isEmpty { tags.append(resolutionTag) }
        if let dynamicRangeTag, !dynamicRangeTag.isEmpty { tags.append(dynamicRangeTag) }
        if let audioTag, !audioTag.isEmpty { tags.append(audioTag) }
        return tags
    }

    var formattedFileSize: String? {
        guard let fileSize, fileSize > 0 else { return nil }
        let gb = Double(fileSize) / 1_073_741_824.0
        if gb >= 1.0 { return String(format: "%.2f GB", gb) }
        let mb = Double(fileSize) / 1_048_576.0
        return String(format: "%.0f MB", max(1, mb))
    }

    /// 从 WebDAV / SMB 裸文件项构建，自动挂载清洗后的片名、季/集号与外挂字幕
    static func fromRemoteFile(sourceId: String,
                               sourceKind: MediaSourceKind,
                               fileName: String,
                               fileURL: URL,
                               headers: [String: String] = [:],
                               fileSize: Int64? = nil,
                               subtitles: [DirectSubtitleFile] = [],
                               folderPosterURL: URL? = nil,
                               folderTitle: String? = nil) -> DirectPlayItem {
        let parsed = FilenameParser.parse(fileName)
        var subParts: [String] = []
        if let code = parsed.episodeCode { subParts.append(code) }
        if let year = parsed.year { subParts.append("\(year)") }
        if let folderTitle, !folderTitle.isEmpty, parsed.isEpisode {
            subParts.insert(folderTitle, at: 0)
        }

        return DirectPlayItem(
            id: "\(sourceId)::\(fileURL.absoluteString)",
            sourceId: sourceId,
            sourceKind: sourceKind,
            title: parsed.cleanTitle,
            displaySubtitle: subParts.isEmpty ? nil : subParts.joined(separator: " · "),
            url: fileURL,
            headers: headers,
            externalSubtitles: subtitles,
            posterURL: folderPosterURL,
            backdropURL: nil,
            overview: nil,
            year: parsed.year,
            resolutionTag: parsed.resolution,
            dynamicRangeTag: parsed.dynamicRange,
            audioTag: parsed.audioTag,
            fileSize: fileSize,
            season: parsed.season,
            episode: parsed.episode,
            seriesTitle: parsed.isEpisode ? (folderTitle ?? parsed.cleanTitle) : nil
        )
    }

    /// 将同目录视频按季/集/文件名自然排序，方便连续播放下一集
    static func sortedPlaylist(_ items: [DirectPlayItem]) -> [DirectPlayItem] {
        items.sorted { lhs, rhs in
            let ls = lhs.season ?? 0
            let rs = rhs.season ?? 0
            if ls != rs { return ls < rs }
            if let le = lhs.episode, let re = rhs.episode, le != re {
                return le < re
            }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }
}
