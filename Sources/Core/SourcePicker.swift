import Foundation

/// 多版本挑一个来播。
///
/// 原来的规则只有一句「容器是 mp4/mov/m4v 就用它，否则用第一个」：
/// ```swift
/// if let native = sources.first(where: { nativeContainers.contains(($0.Container ?? "").lowercased()) }) {
///     return native
/// }
/// return sources.first
/// ```
/// 两个毛病：
///   1. 同容器里不比较画质。一部片同时有 `1080p.mp4` 和 `2160p.mp4`，谁排前面就播谁
///   2. 完全不看 `SupportsDirectPlay` —— 服务器已经告诉你「这个源能直连，那个要转码」，白白浪费
///
/// 现在的排序键（依次比较）：
/// ```text
/// 1. 能直连（SupportsDirectPlay == true）    —— 直连 = 零服务端开销、零画质损失
/// 2. 容器原生（mp4 / mov / m4v）              —— AVPlayer 不用重封
/// 3. 像素数（Width × Height）大者优先
/// 4. 码率高者优先
/// 5. 原始顺序（稳定排序，保证同样输入永远同样输出）
/// ```
/// 注意第 2 条优先于第 3 条是**刻意的**：4K 的 mkv 要走服务器转码到 h264，
/// 画质损失和起播延迟都比「1080p 直连」更糟。
enum SourcePicker {

    static let nativeContainers: Set<String> = ["mp4", "mov", "m4v"]

    struct Score: Equatable {
        let directPlay: Bool
        let native: Bool
        let subtitleTracks: Int
        let pixels: Int
        let bitrate: Int
    }

    /// 这个源自带几条字幕轨
    ///
    /// 为什么要单独数：同一个条目的两个 MediaSource 可以一个字幕齐全、一个一条没有。
    /// 实测 `Big.Buck.Bunny.S01E01…mkv`（directPlay=false，3 条字幕）与
    /// 它旁边的 `ATV`（mov，directPlay=true，**0 条字幕**）就是这种情况。
    static func subtitleTrackCount(_ source: JFMediaSource) -> Int {
        (source.MediaStreams ?? []).filter { $0.isSubtitle }.count
    }

    static func isNative(_ source: JFMediaSource) -> Bool {
        nativeContainers.contains((source.Container ?? "").lowercased())
    }

    /// 视频流的宽高（多路视频流时取像素最多的那一路）
    static func pixels(_ source: JFMediaSource) -> Int {
        let videos = (source.MediaStreams ?? []).filter { $0.streamType == "Video" }
        var best = 0
        for v in videos {
            let w = v.Width ?? 0
            let h = v.Height ?? 0
            best = max(best, w * h)
        }
        return best
    }

    /// 所有视频流码率之和（音频码率不算，它跟画质无关）
    static func bitrate(_ source: JFMediaSource) -> Int {
        (source.MediaStreams ?? [])
            .filter { $0.streamType == "Video" }
            .compactMap { $0.BitRate }
            .reduce(0, +)
    }

    static func score(_ source: JFMediaSource) -> Score {
        Score(directPlay: source.SupportsDirectPlay == true,
              native: isNative(source),
              subtitleTracks: subtitleTrackCount(source),
              pixels: pixels(source),
              bitrate: bitrate(source))
    }

    /// a 是否严格优于 b
    ///
    /// `subtitlesFirst` 只在 `pick(preferSubtitles:)` 判定"候选里确实有人带字幕"时才置 true。
    static func isBetter(_ a: Score, than b: Score, subtitlesFirst: Bool = false) -> Bool {
        if subtitlesFirst, a.subtitleTracks != b.subtitleTracks { return a.subtitleTracks > b.subtitleTracks }
        if a.directPlay != b.directPlay { return a.directPlay }
        if a.native != b.native { return a.native }
        if a.pixels != b.pixels { return a.pixels > b.pixels }
        if a.bitrate != b.bitrate { return a.bitrate > b.bitrate }
        return false     // 相等 → 不算「更优」，让稳定排序保留原顺序
    }

    /// 挑一个源来播。
    ///
    /// - Parameter preferSubtitles: 字幕优先模式。候选里只要有**任何一个**源带字幕轨，
    ///   就把「字幕轨多」提到「能直连」之前。
    ///
    ///   为什么需要这个开关：直连的 mov 源往往是被 remux 出来的"瘦身版"，
    ///   它把字幕轨整条丢掉了（实测 ATV 源只有 video + 2 audio，0 条字幕）。
    ///   老规则无条件"能直连就赢"，于是永远挑到这种源 —— 字幕菜单全空、
    ///   自动开字幕也没东西可开。用户要的是能看中文字幕，那就得让字幕参与排序。
    ///   反过来，若所有源都没字幕（或用户主动关了字幕），仍按原优先级挑直连。
    static func pick(_ sources: [JFMediaSource]?, preferSubtitles: Bool = false) -> JFMediaSource? {
        guard let sources, !sources.isEmpty else { return nil }
        let subtitlesFirst = preferSubtitles && sources.contains { subtitleTrackCount($0) > 0 }
        var best = sources[0]
        var bestScore = score(best)
        for candidate in sources.dropFirst() {
            let s = score(candidate)
            if isBetter(s, than: bestScore, subtitlesFirst: subtitlesFirst) {
                best = candidate
                bestScore = s
            }
        }
        return best
    }

    /// MPVKit 模式下挑选最高规格原画源（不限容器，优先可直连 + 最高分辨率 + 最高码率 + 字幕完整）
    static func pickForMPV(_ sources: [JFMediaSource]?) -> JFMediaSource? {
        guard let sources, !sources.isEmpty else { return nil }
        var best = sources[0]
        var bestScore = score(best)
        for candidate in sources.dropFirst() {
            let s = score(candidate)
            let better: Bool
            if s.directPlay != bestScore.directPlay {
                better = s.directPlay
            } else if s.pixels != bestScore.pixels {
                better = s.pixels > bestScore.pixels
            } else if s.bitrate != bestScore.bitrate {
                better = s.bitrate > bestScore.bitrate
            } else if s.subtitleTracks != bestScore.subtitleTracks {
                better = s.subtitleTracks > bestScore.subtitleTracks
            } else {
                better = false
            }
            if better {
                best = candidate
                bestScore = s
            }
        }
        return best
    }

    /// 给人看的说明：为什么挑了这一版（设置页/排障时有用）
    static func reason(_ source: JFMediaSource) -> String {
        let s = score(source)
        var parts: [String] = []
        parts.append(s.directPlay ? L10n.t("可直连", "Direct Play") : L10n.t("需转码", "Transcode"))
        parts.append(s.native ? L10n.t("原生容器", "Native") : L10n.t("需重封", "Remux"))
        if s.pixels > 0 {
            parts.append("\(s.pixels / 1000)K px")
        }
        if s.bitrate > 0 {
            parts.append("\(s.bitrate / 1000) kbps")
        }
        return parts.joined(separator: " · ")
    }
}
