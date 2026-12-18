import Foundation

/// Jellyfin 播放会话的四个真实端点。
///
/// 实测（`/api-docs/openapi.json`，Jellyfin 12.4）只有这四个：
/// ```text
/// POST /Sessions/Playing            ← 开始播放
/// POST /Sessions/Playing/Progress   ← 推进中
/// POST /Sessions/Playing/Ping       ← 长片保活（不推进也会续期会话）
/// POST /Sessions/Playing/Stopped    ← 结束/退出
/// ```
/// **没有 `/Sessions/Playing/Start`**。旧代码按 `Sessions/Playing/{event}` 拼路径，
/// 把 `"Start"` 直接塞进去，得到的是 404 —— 于是"开始观看"这条上报从来没成功过，
/// 服务器端的续播记录只靠 Progress 才勉强写进去。
enum JFSessionEvent: String, CaseIterable {
    case start
    case ping
    case progress
    case stopped

    /// 相对 baseURL 的路径（不含前导斜杠）
    var path: String {
        switch self {
        case .start:    return "Sessions/Playing"
        case .ping:     return "Sessions/Playing/Ping"
        case .progress: return "Sessions/Playing/Progress"
        case .stopped:  return "Sessions/Playing/Stopped"
        }
    }

    /// 兼容旧的字符串调用（历史代码里用的是 "Start" / "Progress" / "Stop"）
    init?(legacy: String) {
        switch legacy.lowercased() {
        case "start", "playing":    self = .start
        case "ping":                self = .ping
        case "progress":            self = .progress
        case "stopped", "stop":     self = .stopped
        default:                    return nil
        }
    }
}

/// 秒 → Jellyfin 的 PositionTicks（1 tick = 100ns）
enum JFTicks {
    static let perSecond: Int64 = 10_000_000

    static func from(seconds: Double) -> Int64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int64(seconds * Double(perSecond))
    }

    static func toSeconds(_ ticks: Int64?) -> Double {
        guard let ticks, ticks > 0 else { return 0 }
        return Double(ticks) / Double(perSecond)
    }

    /// 快看完了就别再续播了：Jellyfin 自己用 90%/95% 两个阈值，
    /// 我们上报时留一点余量，避免"最后一分钟永远在继续观看里"。
    static func isFinished(seconds: Double, duration: Double) -> Bool {
        guard duration > 0 else { return false }
        return seconds / duration >= 0.95
    }
}

/// 进度上报节流器。
///
/// 时间回调是 0.1 秒一次，直接上报等于每秒 10 次请求；
/// 旧代码用 `Int(secs) % 5 == 0` 判断，看着像"每 5 秒一次"，
/// 实际在 5.0 / 5.1 / … / 5.9 这 10 个采样点上全部命中 —— 还是每秒 10 次。
///
/// 这里改用"上一次上报的位置"作基准：位置推进满 `interval` 秒才报一次，
/// 跳转（前后位移超过 `seekThreshold`）和暂停/退出用 `force` 立即上报。
struct PlaybackThrottle {
    /// 正常推进时的最小上报间隔（秒）
    var interval: Double
    /// 位移超过这个值就当作用户跳转，立刻上报
    var seekThreshold: Double
    /// 上一次成功上报的位置；负数表示还没报过
    private(set) var lastReportedPosition: Double = -1

    init(interval: Double = 5, seekThreshold: Double = 10) {
        self.interval = interval
        self.seekThreshold = seekThreshold
    }

    mutating func reset() { lastReportedPosition = -1 }

    /// 是否该上报
    mutating func shouldReport(at position: Double, force: Bool = false) -> Bool {
        if force { return true }
        guard position.isFinite, position >= 0 else { return false }
        if lastReportedPosition < 0 { return true }
        let delta = position - lastReportedPosition
        if delta < 0 { return abs(delta) >= seekThreshold }   // 往回拖
        return delta >= interval || delta >= seekThreshold
    }

    mutating func markReported(_ position: Double) {
        guard position.isFinite, position >= 0 else { return }
        lastReportedPosition = position
    }

    /// 一次"判定 + 记账"，避免调用点忘记 markReported 导致每 0.1 秒都报
    mutating func consume(position: Double, force: Bool = false) -> Bool {
        guard shouldReport(at: position, force: force) else { return false }
        markReported(position)
        return true
    }
}

/// 一次会话上报中携带的 Jellyfin 媒体流索引（MediaStream.Index）。
struct SessionStreamIndices: Equatable {
    let audio: Int?
    let subtitle: Int?
}

/// 把播放引擎的轨道选择映射回 Jellyfin MediaStream.Index。
///
/// AetherEngine / MPVKit 的轨道 id 是 FFmpeg 的 AVStream index；当 Jellyfin 为片源
/// 追加外挂字幕时，Jellyfin 的 `MediaStream.Index` 会重新编号，不能直接相等。
/// 内嵌音频/字幕按各自列表中的顺序一一对应（实测：引擎 1/2/3 ↔ Jellyfin 2/3/4，
/// 引擎 4/5 ↔ Jellyfin 5/6）。AVPlayer 则直接使用界面维护的 Jellyfin 索引。
enum SessionStreamIndexResolver {
    static func resolve(backend: ActivePlaybackBackend,
                        selectedEngineAudioId: Int?,
                        selectedEngineSubtitleId: Int?,
                        engineAudioTracks: [EngineTrackItem],
                        engineSubtitleTracks: [EngineTrackItem],
                        fallbackAudioIndex: Int?,
                        fallbackSubtitleIndex: Int?,
                        audioStreams: [JFMediaStream],
                        subtitleStreams: [JFMediaStream]) -> SessionStreamIndices {
        if backend == .avplayer {
            return SessionStreamIndices(audio: fallbackAudioIndex, subtitle: fallbackSubtitleIndex)
        }

        let audio: Int?
        if let id = selectedEngineAudioId {
            if let pos = engineAudioTracks.firstIndex(where: { $0.id == id }),
               pos < audioStreams.count {
                audio = audioStreams[pos].Index
            } else if let fallbackAudioIndex,
                      let match = audioStreams.first(where: { $0.Index == fallbackAudioIndex }) {
                audio = match.Index
            } else {
                audio = nil
            }
        } else if engineAudioTracks.isEmpty {
            audio = fallbackAudioIndex.flatMap { index in
                audioStreams.first(where: { $0.Index == index && $0.streamType == "Audio" })?.Index
            }
        } else {
            audio = nil
        }

        let subtitle: Int?
        if let id = selectedEngineSubtitleId {
            if let pos = engineSubtitleTracks.firstIndex(where: { $0.id == id }) {
                let track = engineSubtitleTracks[pos]
                let embedded = subtitleStreams.filter { $0.IsExternal != true }
                if !track.isExternal, pos < embedded.count {
                    subtitle = embedded[pos].Index
                } else if track.isExternal {
                    // 外挂字幕：优先按标题匹配 Jellyfin 的 external stream。
                    let external = subtitleStreams.filter { $0.IsExternal == true }
                    let title = track.title.lowercased()
                    let matched = external.first { stream in
                        let display = (stream.DisplayTitle ?? "").lowercased()
                        return !title.isEmpty && !display.isEmpty
                            && (display.contains(title) || title.contains(display))
                    }
                    subtitle = matched?.Index ?? fallbackSubtitleIndex
                } else {
                    subtitle = fallbackSubtitleIndex
                }
            } else {
                subtitle = fallbackSubtitleIndex
            }
        } else if engineSubtitleTracks.isEmpty {
            subtitle = fallbackSubtitleIndex
        } else {
            subtitle = nil
        }

        return SessionStreamIndices(audio: audio, subtitle: subtitle)
    }
}

/// `/Sessions/Playing*` 请求体的纯函数构造器，方便直接断言索引字段。
enum JellyfinSessionPayload {
    static func body(event: JFSessionEvent,
                     itemId: String,
                     positionTicks: Int64,
                     isPaused: Bool,
                     mediaSourceId: String?,
                     playSessionId: String?,
                     playMethod: String,
                     audioStreamIndex: Int?,
                     subtitleStreamIndex: Int?) -> [String: Any] {
        var body: [String: Any] = [
            "PositionTicks": positionTicks,
            "IsPaused": isPaused,
            "CanSeek": true,
            "PlayMethod": playMethod
        ]
        if let audioStreamIndex { body["AudioStreamIndex"] = audioStreamIndex }
        if let subtitleStreamIndex { body["SubtitleStreamIndex"] = subtitleStreamIndex }
        if event != .ping {
            body["ItemId"] = itemId
            if let mediaSourceId { body["MediaSourceId"] = mediaSourceId }
            if let playSessionId { body["PlaySessionId"] = playSessionId }
        }
        return body
    }
}
