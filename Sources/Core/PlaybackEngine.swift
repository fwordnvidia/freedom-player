import AVFoundation
import Combine
import SwiftUI

/// 三引擎播放核心：按片源/字幕/音轨策略在 AetherEngine、MPVKit 与系统 AVPlayer 之间无缝调度。
/// - `aether`：原生杜比视界直出、Profile 7（曲线折叠 / 双层 12-bit 合成）与 TrueHD / DTS:X 天空声道渲染。
/// - `mpv`：libmpv + FFmpeg + libass 本地硬解渲染（完整 ASS 特效、SMB 直连）。
/// - `avplayer`：保留原生 MP4/MOV 或纯系统兜底管线。
@MainActor
final class PlaybackEngine: ObservableObject {

    let player = AVPlayer()
    let mpvController = MPVPlaybackController()
    let aetherController = AetherPlaybackController()

    @Published var activeBackend: ActivePlaybackBackend = .avplayer
    @Published var currentTime: Double = 0
    /// 给控制层用的时间（0.5 秒一跳）。
    ///
    /// 进度条没必要 0.1 秒重绘一次：高频刷新会让 tvOS 反复重算焦点布局，
    /// 表现就是控件"一直在闪"。字幕仍用 `currentTime`（0.1 秒），不受影响。
    @Published var uiTime: Double = 0
    @Published var bufferedTime: Double = 0
    @Published var duration: Double = 0
    @Published var isPlaying = false
    @Published var isBuffering = false
    @Published var currentCue: String?
    /// 当前这一帧要画的东西：文字 + 位置 + 透明度。
    /// `currentCue` 只为兼容旧调用留着（切集上报、字幕开关都用不到位置）。
    @Published var currentCuePayload: CuePayload?
    @Published var audioTracks: [AVMediaSelectionOption] = []
    @Published var embeddedSubtitleTracks: [AVMediaSelectionOption] = []
    @Published var mpvAudioTracks: [EngineTrackItem] = []
    @Published var mpvSubtitleTracks: [EngineTrackItem] = []
    @Published var selectedMPVAudioId: Int?
    @Published var selectedMPVSubtitleId: Int?
    @Published var videoRangeText: String = ""
    @Published var aetherBadgeText: String = "Aether"
    /// 播放速度（0.5×~2×）。AVPlayer 的 rate 在暂停时是 0，
    /// 想"记住用户选的速度"，必须单独存 —— 否则暂停再播就回到 1×。
    @Published var playbackRate: Float = 1.0
    /// 起播/播放中出错时给 UI 层用（旧版只把错误吞在控制台里）
    @Published var errorText: String?

    /// 播放进度回调（宿主持久化 / 上报 Jellyfin）
    var onProgress: ((Double, Bool) -> Void)?
    /// 会话结束回调（退出播放页 / 播放到底），宿主据此发 Stopped
    var onFinished: ((Double) -> Void)?

    let subtitleTrack = SubtitleTrack()
    var subtitleStyle: SubtitleStyle = .default {
        didSet {
            if activeBackend == .mpv {
                mpvController.applySubtitleStyle(scale: subtitleStyle.fontScale,
                                                 backgroundOpacity: subtitleStyle.backgroundOpacity)
            }
        }
    }

    private var timeObserver: Any?
    private var itemEndObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var cancellables = Set<AnyCancellable>()
    private var item: AVPlayerItem?

    /// 进度上报节流：0.1 秒一次的时间回调不能直接打到服务器
    private var throttle = PlaybackThrottle()

    init() {
        player.actionAtItemEnd = .pause
        addTimeObserver()
        observeRate()
        bindMPVController()
        bindAetherController()
    }

    private func bindAetherController() {
        aetherController.onTimeUpdate = { [weak self] secs in
            guard let self, self.activeBackend == .aether else { return }
            self.currentTime = secs
            if abs(secs - self.uiTime) >= 0.5 {
                self.uiTime = secs
            }
            if self.throttle.consume(position: secs) {
                self.onProgress?(secs, !self.isPlaying)
            }
        }
        aetherController.onBufferedUpdate = { [weak self] buf in
            guard let self, self.activeBackend == .aether else { return }
            self.bufferedTime = buf
        }
        aetherController.onDurationUpdate = { [weak self] dur in
            guard let self, self.activeBackend == .aether else { return }
            if dur.isFinite, dur > 0 {
                self.duration = dur
            }
        }
        aetherController.onPlayingChanged = { [weak self] playing in
            guard let self, self.activeBackend == .aether else { return }
            self.isPlaying = playing
        }
        aetherController.onBufferingChanged = { [weak self] buffering in
            guard let self, self.activeBackend == .aether else { return }
            self.isBuffering = buffering
        }
        aetherController.onRateChanged = { [weak self] sp in
            guard let self, self.activeBackend == .aether else { return }
            if abs(self.playbackRate - sp) > 0.001 {
                self.playbackRate = sp
            }
        }
        aetherController.onTracksChanged = { [weak self] audio, subs, selAudio, selSub in
            guard let self, self.activeBackend == .aether else { return }
            self.mpvAudioTracks = audio
            self.mpvSubtitleTracks = subs
            self.selectedMPVAudioId = selAudio
            self.selectedMPVSubtitleId = selSub
        }
        aetherController.onVideoRangeChanged = { [weak self] label in
            guard let self, self.activeBackend == .aether else { return }
            self.videoRangeText = label
        }
        aetherController.onAetherBadgeChanged = { [weak self] badge in
            guard let self, self.activeBackend == .aether else { return }
            self.aetherBadgeText = badge
        }
        aetherController.onError = { [weak self] msg in
            guard let self, self.activeBackend == .aether else { return }
            self.errorText = msg
        }
        aetherController.onEOF = { [weak self] in
            guard let self, self.activeBackend == .aether else { return }
            let endPos = max(self.duration, self.currentTime)
            self.onProgress?(endPos, true)
            self.onFinished?(endPos)
        }
    }

    private func bindMPVController() {
        mpvController.onTimeUpdate = { [weak self] secs in
            guard let self, self.activeBackend == .mpv else { return }
            self.currentTime = secs
            if abs(secs - self.uiTime) >= 0.5 {
                self.uiTime = secs
            }
            if self.throttle.consume(position: secs) {
                self.onProgress?(secs, !self.isPlaying)
            }
        }
        mpvController.onBufferedUpdate = { [weak self] buf in
            guard let self, self.activeBackend == .mpv else { return }
            self.bufferedTime = buf
        }
        mpvController.onDurationUpdate = { [weak self] dur in
            guard let self, self.activeBackend == .mpv else { return }
            if dur.isFinite, dur > 0 {
                self.duration = dur
            }
        }
        mpvController.onPlayingChanged = { [weak self] playing in
            guard let self, self.activeBackend == .mpv else { return }
            self.isPlaying = playing
        }
        mpvController.onBufferingChanged = { [weak self] buffering in
            guard let self, self.activeBackend == .mpv else { return }
            self.isBuffering = buffering
        }
        mpvController.onRateChanged = { [weak self] sp in
            guard let self, self.activeBackend == .mpv else { return }
            if abs(self.playbackRate - sp) > 0.001 {
                self.playbackRate = sp
            }
        }
        mpvController.onTracksChanged = { [weak self] audio, subs, selAudio, selSub in
            guard let self, self.activeBackend == .mpv else { return }
            self.mpvAudioTracks = audio
            self.mpvSubtitleTracks = subs
            self.selectedMPVAudioId = selAudio
            self.selectedMPVSubtitleId = selSub
        }
        mpvController.onVideoRangeChanged = { [weak self] label in
            guard let self, self.activeBackend == .mpv else { return }
            self.videoRangeText = label
        }
        mpvController.onError = { [weak self] msg in
            guard let self, self.activeBackend == .mpv else { return }
            self.errorText = msg
        }
        mpvController.onEOF = { [weak self] in
            guard let self, self.activeBackend == .mpv else { return }
            let endPos = max(self.duration, self.currentTime)
            self.onProgress?(endPos, true)
            self.onFinished?(endPos)
        }
    }

    // MARK: - 起播

    /// AVPlayer 私有但通用的请求头选项（HLS 的 master.m3u8 必须带 Authorization）
    private static let httpHeadersOption = "AVURLAssetHTTPHeaderFieldsKey"

    /// 服务器给的总时长（来自 item 的 `RunTimeTicks`）。
    ///
    /// 为什么需要它：Jellyfin 转码 mkv 时用的是 `-hls_playlist_type event`（实测
    /// 巴比伦柏林 S01E01 的命令行就是这个），这种 playlist 在转码结束前没有 ENDLIST，
    /// AVPlayerItem.duration 永远是 indefinite → 我们的 `duration` 停在 0。
    /// 表现就是进度条上是「00:23 / 00:00」、拖动比例为 0 又被夹回开头。
    /// 服务端在条目元数据里明明给了总时长，直接拿来用。
    var expectedDuration: Double = 0

    func prepare(url: URL,
                 headers: [String: String] = [:],
                 startAt: Double = 0,
                 autoplay: Bool = true,
                 expectedDuration: Double = -1,
                 backend: ActivePlaybackBackend = .avplayer,
                 externalSubtitles: [DirectSubtitleFile] = []) {
        activeBackend = backend
        if expectedDuration > 0 { self.expectedDuration = expectedDuration } else { self.expectedDuration = 0 }
        self.duration = self.expectedDuration > 0 ? self.expectedDuration : 0

        currentTime = startAt
        uiTime = startAt
        bufferedTime = startAt
        isBuffering = false
        errorText = nil
        videoRangeText = ""
        aetherBadgeText = "Aether"
        mpvAudioTracks = []
        mpvSubtitleTracks = []
        selectedMPVAudioId = nil
        selectedMPVSubtitleId = nil
        audioTracks = []
        embeddedSubtitleTracks = []
        throttle.reset()

        if backend == .aether && AetherPlaybackController.isAvailable {
            player.pause()
            statusObservation?.invalidate()
            statusObservation = nil
            if let old = itemEndObserver { NotificationCenter.default.removeObserver(old) }
            itemEndObserver = nil
            player.replaceCurrentItem(with: nil)
            item = nil
            mpvController.stop()

            currentCue = nil
            currentCuePayload = nil
            aetherController.prepare(url: url,
                                     headers: headers,
                                     startAt: startAt,
                                     autoplay: autoplay,
                                     rate: playbackRate,
                                     dvP7Mode: PreferenceStorage.dolbyVisionP7Mode,
                                     spatialLayout: PreferenceStorage.spatialAudioLayout,
                                     externalSubtitles: externalSubtitles)
            return
        }

        if backend == .mpv && MPVPlaybackController.isAvailable {
            player.pause()
            statusObservation?.invalidate()
            statusObservation = nil
            if let old = itemEndObserver { NotificationCenter.default.removeObserver(old) }
            itemEndObserver = nil
            player.replaceCurrentItem(with: nil)
            item = nil
            aetherController.stop()

            currentCue = nil
            currentCuePayload = nil
            mpvController.applySubtitleStyle(scale: subtitleStyle.fontScale,
                                             backgroundOpacity: subtitleStyle.backgroundOpacity)
            mpvController.prepare(url: url,
                                  headers: headers,
                                  startAt: startAt,
                                  autoplay: autoplay,
                                  rate: playbackRate,
                                  hardwareDecode: PreferenceStorage.mpvHardwareDecode,
                                  hdrPassthrough: PreferenceStorage.mpvHDRPassthrough)
            return
        }

        activeBackend = .avplayer
        mpvController.stop()
        aetherController.stop()

        var options: [String: Any] = [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        if !headers.isEmpty { options[Self.httpHeadersOption] = headers }
        let asset = AVURLAsset(url: url, options: options)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 8
        self.item = item

        // stop() 会把时间观察者摘掉，再次开播必须重新挂上，
        // 否则第二条片子的进度条、字幕、上报全部静止（旧版就是这样）。
        if timeObserver == nil { addTimeObserver() }

        player.replaceCurrentItem(with: item)
        if startAt > 0 {
            player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
            currentTime = startAt
            uiTime = startAt
        }
        // 速度要在 play() 之前写进 defaultRate —— 否则起播瞬间是 1×，
        // 用户会看到画面"先正常播了两秒再变快"。
        player.defaultRate = playbackRate
        if autoplay {
            if abs(playbackRate - 1.0) < 0.001 {
                player.play()
            } else {
                player.playImmediately(atRate: playbackRate)
            }
        }

        loadTracks(from: asset)
        observeItem(item)
    }

    /// AVAsset 的属性在 tvOS 16+ 必须异步加载。
    /// 旧版直接 `asset.tracks` / `mediaSelectionGroup(...)` 同步读，
    /// 资源还没 ready 时返回空数组 —— 结果就是音轨菜单永远空着。
    private func loadTracks(from asset: AVURLAsset) {
        Task { @MainActor [weak self] in
            let audible = (try? await asset.loadMediaSelectionGroup(for: .audible))?.options ?? []
            let legible = (try? await asset.loadMediaSelectionGroup(for: .legible))?.options ?? []
            let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []

            guard let self, self.activeBackend == .avplayer else { return }
            self.audioTracks = audible
            self.embeddedSubtitleTracks = legible

            if let track = videoTracks.first {
                let formats = (try? await track.load(.formatDescriptions)) ?? []
                self.videoRangeText = Self.videoRangeLabel(formats)
            }
        }
    }

    /// DV 判断：fourcc 比 `kCMVideoCodecType_DolbyVision` 更可靠 ——
    /// ffmpeg/MP4Box 出来的 mp4 常见 `dvh1` / `dvhe`，HLS 分片里也会变。
    static func videoRangeLabel(_ formats: [CMFormatDescription]) -> String {
        let dvFourCC: Set<String> = ["dvh1", "dvhe", "dva1", "dvav", "dav1"]
        var is10bit = false
        for fmt in formats {
            let sub = fourCC(CMFormatDescriptionGetMediaSubType(fmt))
            if dvFourCC.contains(sub) { return "Dolby Vision" }
            if let dims = CMVideoFormatDescriptionGetDimensions(fmt) as CMVideoDimensions?,
               dims.width >= 3000 { is10bit = true }
            if let ext = CMFormatDescriptionGetExtensions(fmt) as? [String: Any],
               let depth = ext["Depth"] as? Int, depth > 8 { is10bit = true }
        }
        return is10bit ? "HDR" : "SDR"
    }

    private static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF),
                     UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)]
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }

    private func observeItem(_ item: AVPlayerItem) {
        if let old = itemEndObserver { NotificationCenter.default.removeObserver(old) }
        itemEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.activeBackend == .avplayer else { return }
                self.onProgress?(self.duration, true)
                self.onFinished?(self.duration)
            }
        }

        // 失败要看得见：`AVPlayerItem.status == .failed` 时把 error 抛到 UI
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.activeBackend == .avplayer else { return }
                switch item.status {
                case .failed:
                    self.errorText = item.error?.localizedDescription ?? L10n.t("播放失败", "Playback failed")
                case .readyToPlay:
                    self.errorText = nil
                default: break
                }
            }
        }

        // 时长：item 就绪后再读；event 型 HLS 永远读不到，那就用服务器给的
        Task { @MainActor in
            for _ in 0..<20 {
                guard self.activeBackend == .avplayer else { return }
                let d = item.duration.seconds
                if d.isFinite, d > 0 { self.duration = d; return }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if self.activeBackend == .avplayer, self.expectedDuration > 0, self.duration <= 0 {
                self.duration = self.expectedDuration
            }
        }
    }

    // MARK: - 时间推进 / 字幕

    private func addTimeObserver() {
        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] t in
            guard let self else { return }
            Task { @MainActor in
                guard self.activeBackend == .avplayer else { return }
                let secs = t.seconds
                guard secs.isFinite else { return }
                self.currentTime = secs
                // 控制层用的时间降频到 0.5 秒：进度条 0.1 秒重绘一次会让 tvOS 不停重排焦点
                if abs(secs - self.uiTime) >= 0.5 {
                    self.uiTime = secs
                    if let range = self.item?.loadedTimeRanges.last?.timeRangeValue {
                        let end = CMTimeGetSeconds(CMTimeRangeGetEnd(range))
                        if end.isFinite && end >= 0 { self.bufferedTime = end }
                    }
                }
                let payload = self.subtitleTrack.payload(at: secs)
                if self.currentCuePayload != payload { self.currentCuePayload = payload }
                if self.currentCue != payload?.text { self.currentCue = payload?.text }
                // 每 5 秒回传一次进度（旧版 `Int(secs) % 5 == 0` 在 0.1 秒回调下等于每秒 10 次）
                if self.throttle.consume(position: secs) {
                    self.onProgress?(secs, self.player.rate == 0)
                }
            }
        }
    }

    private func observeRate() {
        player.publisher(for: \.rate)
            .receive(on: RunLoop.main)
            .sink { [weak self] rate in
                guard let self, self.activeBackend == .avplayer else { return }
                self.isPlaying = rate != 0
            }
            .store(in: &cancellables)
    }

    // MARK: - 控制

    func togglePlay() {
        if activeBackend == .aether {
            aetherController.togglePlay()
            let willPause = isPlaying
            throttle.markReported(currentTime)
            onProgress?(currentTime, willPause)
            return
        }
        if activeBackend == .mpv {
            mpvController.togglePlay()
            let willPause = isPlaying
            throttle.markReported(currentTime)
            onProgress?(currentTime, willPause)
            return
        }

        if player.rate == 0 {
            if abs(playbackRate - 1.0) < 0.001 {
                player.play()
            } else {
                // 暂停再播必须恢复用户选的速度，不能用 play() 默认的 1×
                player.playImmediately(atRate: playbackRate)
            }
        } else {
            player.pause()
        }
        // 暂停/恢复是用户动作，立刻上报（不等 5 秒窗口）
        throttle.markReported(currentTime)
        onProgress?(currentTime, player.rate == 0)
    }

    func seek(to seconds: Double, precise: Bool = false) {
        let clamped = SeekClamp.target(seconds, duration: duration)
        if activeBackend == .aether {
            currentTime = clamped
            uiTime = clamped
            aetherController.seek(to: clamped, precise: precise)
            throttle.markReported(clamped)
            onProgress?(clamped, !isPlaying)
            return
        }
        if activeBackend == .mpv {
            currentTime = clamped
            uiTime = clamped
            mpvController.seek(to: clamped, precise: precise)
            throttle.markReported(clamped)
            onProgress?(clamped, !isPlaying)
            return
        }

        // 夹取走 SeekClamp：duration 在起播头几百毫秒是 0，
        // 直接 `min(seconds, duration)` 会把用户拖到的位置吞成 0
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        let done: (Bool) -> Void = { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                // 关键：**用播放器实际落地的时间**取字幕，而不是请求的时间。
                //
                // 非精确 seek 只对齐到关键帧附近（tolerance 1s），实际落点和请求点
                // 能差将近 1 秒；上一版拿 `seconds`（请求值）去查 cue，
                // 于是跳到关键帧之后、字幕却按更早的时间算出来 ——
                // 用户看到的就是「快进/快退之后字幕提前蹦出来」。
                let landed = self.player.currentTime().seconds
                let at = landed.isFinite ? landed : seconds
                self.subtitleTrack.autoCalibrate(at: at, requested: seconds)
                self.currentCuePayload = self.subtitleTrack.payload(at: at)
                self.currentCue = self.currentCuePayload?.text
                self.throttle.markReported(at)
                self.onProgress?(at, self.player.rate == 0)
            }
        }
        if precise {
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: done)
        } else {
            player.seek(to: target, toleranceBefore: CMTime(seconds: 1, preferredTimescale: 600),
                        toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600),
                        completionHandler: done)
        }
    }

    /// 用户还想去的那个位置。**进度条显示它**，服务端要等手停下来才会被请求。
    @Published var pendingSeek: Double?

    private var seekDebounce: Task<Void, Never>?

    /// 唯一的 seek 入口（快进/快退/拖进度条都走这里）。
    ///
    /// 为什么要去抖：
    /// 转码流每换一次位置，服务端都要从新的关键帧重新出片段 ——
    /// 4K HDR 的片子一次要几秒、吃满 6 个核。连按三次快进就是排队三次，
    /// 于是"按了没反应，然后整块卡住"。
    /// 现在：数字立刻跟着走（本地状态），手停 0.5s 才发**一次**请求。
    func requestSeek(_ target: Double) {
        let t = SeekClamp.target(target, duration: duration)
        pendingSeek = t                       // UI 立刻响应
        seekDebounce?.cancel()
        let delayNs: UInt64 = (activeBackend == .mpv || activeBackend == .aether) ? 220_000_000 : 500_000_000
        seekDebounce = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, let t = self.pendingSeek else { return }
            self.pendingSeek = nil
            self.seek(to: t, precise: false)
        }
    }

    func skip(_ delta: Double) {
        // 基准取"还没落地的目标"：连按三次 +10s 才能累积成 +30s
        let base = pendingSeek ?? currentTime
        requestSeek(SeekClamp.relative(current: base, delta: delta, duration: duration))
    }

    /// 切速度。`defaultRate` 保证暂停后恢复播放仍是这个速度。
    func setRate(_ rate: Float) {
        let clamped = min(max(rate, 0.5), 2.0)
        playbackRate = clamped
        if activeBackend == .aether {
            aetherController.setRate(clamped)
            return
        }
        if activeBackend == .mpv {
            mpvController.setRate(clamped)
            return
        }
        player.defaultRate = clamped
        if player.rate != 0 { player.playImmediately(atRate: clamped) }
    }

    /// Aether 会话中检查 P7 / 空间音频 / 面板声明设置是否变化；变化则以当前时间与选轨重载。
    func refreshAetherPlaybackSettingsIfNeeded() {
        guard activeBackend == .aether else { return }
        aetherController.refreshPlaybackSettingsIfNeeded()
    }

    func selectAudio(_ option: AVMediaSelectionOption) {
        guard let asset = item?.asset,
              let group = asset.mediaSelectionGroup(forMediaCharacteristic: .audible) else { return }
        item?.select(option, in: group)
    }

    func useEmbeddedSubtitle(_ option: AVMediaSelectionOption?) {
        guard let asset = item?.asset,
              let group = asset.mediaSelectionGroup(forMediaCharacteristic: .legible) else { return }
        item?.select(option, in: group)
    }

    // MARK: - MPVKit / AetherEngine 轨道与字幕直控

    func selectMPVAudio(id: Int) {
        selectedMPVAudioId = id
        if activeBackend == .aether {
            aetherController.selectAudioTrack(id: id)
        } else {
            mpvController.selectAudioTrack(id: id)
        }
    }

    func selectMPVSubtitle(id: Int?) {
        selectedMPVSubtitleId = id
        if activeBackend == .aether {
            aetherController.selectSubtitleTrack(id: id)
        } else {
            mpvController.selectSubtitleTrack(id: id)
        }
    }

    func addMPVExternalSubtitle(url: URL, title: String? = nil, formatHint: String? = nil, select: Bool = false) {
        if activeBackend == .aether {
            aetherController.addExternalSubtitle(url: url, title: title, formatHint: formatHint, select: select)
        } else {
            mpvController.addExternalSubtitle(url: url, select: select)
        }
    }

    func syncMPVSubtitleStyle(_ style: SubtitleStyle) {
        subtitleStyle = style
        if activeBackend == .mpv {
            mpvController.applySubtitleStyle(scale: style.fontScale,
                                             backgroundOpacity: style.backgroundOpacity)
        }
    }

    func setMPVSubtitleDelay(_ delay: Double) {
        subtitleTrack.offset = delay
        if activeBackend == .aether {
            aetherController.setSubtitleDelay(delay)
        } else {
            mpvController.setSubtitleDelay(delay)
        }
    }

    func setMPVSubtitleCodepage(_ codepage: String) {
        if activeBackend == .mpv {
            mpvController.setSubtitleCodepage(codepage)
        }
    }

    func stop() {
        seekDebounce?.cancel()
        seekDebounce = nil
        pendingSeek = nil
        player.pause()
        onProgress?(currentTime, true)
        onFinished?(currentTime)
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let o = itemEndObserver { NotificationCenter.default.removeObserver(o) }
        itemEndObserver = nil
        statusObservation?.invalidate()
        statusObservation = nil
        player.replaceCurrentItem(with: nil)
        mpvController.stop()
        aetherController.stop()
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let o = itemEndObserver { NotificationCenter.default.removeObserver(o) }
    }
}
