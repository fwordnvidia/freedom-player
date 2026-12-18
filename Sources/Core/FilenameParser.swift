import Foundation

/// 从裸文件名中提取出的媒体元信息（用于 WebDAV / SMB 文件夹展示、连播排序、TMDB 查询）
struct ParsedMediaFilename: Equatable {
    let cleanTitle: String
    let year: Int?
    let season: Int?
    let episode: Int?
    let resolution: String?
    let dynamicRange: String?
    let audioTag: String?

    var isEpisode: Bool { episode != nil }

    var episodeCode: String? {
        guard let ep = episode else { return nil }
        if let s = season {
            return String(format: "S%02dE%02d", s, ep)
        }
        return String(format: "E%02d", ep)
    }
}

enum FilenameParser {

    static func parse(_ filename: String) -> ParsedMediaFilename {
        let stem = (filename as NSString).deletingPathExtension
        let normalized = stem
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: ".", with: " ")

        let resolution = detectResolution(in: normalized)
        let dynamicRange = detectDynamicRange(in: normalized)
        let audioTag = detectAudioTag(in: normalized)
        let (season, episode, episodeRange) = detectSeasonEpisode(in: normalized)
        let year = detectYear(in: normalized)

        var titleSource = stem
        if let r = episodeRange {
            // 尽量只保留季/集标记之前的片名主体
            let offset = normalized.distance(from: normalized.startIndex, to: r.lowerBound)
            if offset > 1 {
                let endIdx = titleSource.index(titleSource.startIndex, offsetBy: min(offset, titleSource.count))
                titleSource = String(titleSource[..<endIdx])
            }
        }
        let cleanTitle = cleanTitleText(titleSource, removingYear: year)

        return ParsedMediaFilename(
            cleanTitle: cleanTitle.isEmpty ? stem : cleanTitle,
            year: year,
            season: season,
            episode: episode,
            resolution: resolution,
            dynamicRange: dynamicRange,
            audioTag: audioTag
        )
    }

    private static func detectResolution(in text: String) -> String? {
        let lower = text.lowercased()
        if lower.contains("2160p") || lower.contains("4k") || lower.contains("uhd") { return "4K" }
        if lower.contains("1080p") || lower.contains("1080i") { return "1080p" }
        if lower.contains("720p") { return "720p" }
        return nil
    }

    private static func detectDynamicRange(in text: String) -> String? {
        let lower = text.lowercased()
        if lower.contains("dovi") || lower.contains("dolby vision") || matchRegex(lower, pattern: #"\bdv\b"#) != nil {
            return "Dolby Vision"
        }
        if lower.contains("hdr10+") { return "HDR10+" }
        if lower.contains("hdr10") || matchRegex(lower, pattern: #"\bhdr\b"#) != nil { return "HDR" }
        return nil
    }

    private static func detectAudioTag(in text: String) -> String? {
        let lower = text.lowercased()
        if lower.contains("truehd") && lower.contains("atmos") { return "TrueHD Atmos" }
        if lower.contains("truehd") { return "TrueHD" }
        if lower.contains("dts:x") || lower.contains("dts-x") || lower.contains("dtsx") { return "DTS:X" }
        if lower.contains("dts-hd") || lower.contains("dts hd") || lower.contains("dtshd") { return "DTS-HD" }
        if lower.contains("atmos") { return "Atmos" }
        if matchRegex(lower, pattern: #"\bdts\b"#) != nil { return "DTS" }
        if lower.contains("eac3") || lower.contains("ddp") || lower.contains("dd+") { return "DD+" }
        if lower.contains("flac") { return "FLAC" }
        return nil
    }

    private static func detectSeasonEpisode(in text: String) -> (Int?, Int?, Range<String.Index>?) {
        // 1) S01E08 / S1E8
        if let m = matchGroups(text, pattern: #"(?i)\bS(\d{1,2})\s*E(\d{1,3})\b"#),
           let s = Int(m.groups[1]), let e = Int(m.groups[2]) {
            return (s, e, m.range)
        }
        // 2) 1x08
        if let m = matchGroups(text, pattern: #"(?i)\b(\d{1,2})x(\d{1,3})\b"#),
           let s = Int(m.groups[1]), let e = Int(m.groups[2]) {
            return (s, e, m.range)
        }
        // 3) 第08集 / 第8话
        if let m = matchGroups(text, pattern: #"第\s*(\d{1,3})\s*[集话話]"#),
           let e = Int(m.groups[1]) {
            return (nil, e, m.range)
        }
        // 4) EP08 / E08
        if let m = matchGroups(text, pattern: #"(?i)\bEP?\s*(\d{1,3})\b"#),
           let e = Int(m.groups[1]) {
            return (nil, e, m.range)
        }
        // 5) 动画常见 [08]（排除 4 位年份和 720/1080/2160）
        if let m = matchGroups(text, pattern: #"\[(\d{2,3})\]"#),
           let e = Int(m.groups[1]), e > 0, e < 500, e != 264, e != 265, e != 480, e != 720 {
            return (nil, e, m.range)
        }
        return (nil, nil, nil)
    }

    private static func detectYear(in text: String) -> Int? {
        guard let m = matchGroups(text, pattern: #"\b(19\d{2}|20[0-3]\d)\b"#),
              let y = Int(m.groups[1]) else { return nil }
        return y
    }

    private static func cleanTitleText(_ raw: String, removingYear year: Int?) -> String {
        var s = raw
        // 剥离前导/尾部的字幕组方括号，例如 [Example-Studio] / 【示例字幕组】
        let bracketPatterns = [#"^(\s*[\[\【][^\]\】]{1,40}[\]\】]\s*)+"#,
                               #"(\s*[\[\【][^\]\】]{1,40}[\]\】]\s*)+$"#]
        for pat in bracketPatterns {
            if let regex = try? NSRegularExpression(pattern: pat) {
                s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ")
            }
        }
        s = s.replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "_", with: " ")

        // 截断常见技术标签之后的内容
        let techPattern = #"(?i)\b(2160p|1080p|1080i|720p|4k|uhd|bluray|bdrip|web-dl|webdl|webrip|remux|x264|x265|h264|h265|hevc|av1|dovi|hdr10\+?|hdr|truehd|dts-hd|dts|eac3|ddp|aac|flac|10bit|8bit)\b.*$"#
        if let regex = try? NSRegularExpression(pattern: techPattern) {
            s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }

        if let year {
            s = s.replacingOccurrences(of: "(\(year))", with: "")
                .replacingOccurrences(of: "\(year)", with: "")
        }

        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " -–—[]()【】"))
        return s
    }

    private static func matchRegex(_ text: String, pattern: String) -> Range<String.Index>? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(m.range, in: text) else { return nil }
        return range
    }

    private static func matchGroups(_ text: String, pattern: String) -> (range: Range<String.Index>, groups: [String])? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let fullRange = Range(m.range, in: text) else { return nil }
        var groups: [String] = []
        for i in 0..<m.numberOfRanges {
            if let r = Range(m.range(at: i), in: text) {
                groups.append(String(text[r]))
            } else {
                groups.append("")
            }
        }
        return (fullRange, groups)
    }
}
