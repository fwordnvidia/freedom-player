import AVFoundation
import SwiftUI

struct PlayerView: View {
    let client: JellyfinClient?
    let item: JFItem?
    let directPlaylist: [DirectPlayItem]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 保持 @State（非 @StateObject），避免 engine 的 0.1s/0.5s 高频状态触发整树重建。
    @State private var engine = PlaybackEngine()

    @State private var currentItem: JFItem?
    @State private var currentDirectItem: DirectPlayItem?
    @State private var queue: [EpisodeRef] = []
    @State private var queueItems: [String: JFItem] = [:]
    @State private var nextRef: EpisodeRef?
    @State private var prevRef: EpisodeRef?

    private struct PlaybackContext {
        let itemId: String
        let mediaSourceId: String
        let playSessionId: String
        var transcodingURL: String?
    }
    @State private var context: PlaybackContext?

    @State private var subtitleStreams: [JFMediaStream] = []
    @State private var audioStreams: [JFMediaStream] = []
    @State private var currentAudioIndex: Int?
    @State private var streamURL: URL?
    @State private var selectedSubtitle: Int? = nil
    @State private var subtitlePayload: SubtitleLoader.Payload?

    @State private var showControls = true
    @FocusState private var backgroundFocused: Bool

    private enum PlayerControlFocus: Hashable {
        case close, back10, play, forward10, scrub
        case prevEp, nextEp, chapters, speed, subtitles, audio
    }
    @FocusState private var controlFocus: PlayerControlFocus?

    @State private var openMenu: PlayerMenuKind?
    @State private var lastOpenedMenuKind: PlayerMenuKind?
    @State private var hideTask: Task<Void, Never>?
    @State private var statusToast: String?
    @State private var toastTask: Task<Void, Never>?
    @State private var loadFailure: PlaybackFailure?

    @AppStorage("subScale") private var subScale: Double = 1.0
    @AppStorage("subBgV2") private var subBg: Double = 0.0
    @AppStorage("autoSkipIntro") private var autoSkipIntro = true

    @State private var segments: [JFMediaSegment] = []
    @State private var skipSuggestion: SkipSuggestion?
    @State private var didAutoSkipIntro = false

    @State private var nextCountdown: Int?
    @State private var nextCancelled = false
    @State private var didAdvance = false
    @State private var didFinalize = false
    @State private var didRestoreAudio = false
    @State private var didRestoreMPVSubtitle = false
    @State private var pendingInitialJellyfinSubtitle: JFMediaStream?
    @State private var autoNextOn = PreferenceStorage.autoNextEpisode

    // 低频镜像状态（禁止在 body/controls 中直接读取 engine 的高频 @Published）
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    @State private var mirrorBackend: ActivePlaybackBackend = .avplayer
    @State private var mirrorIsPlaying = false
    @State private var mirrorBuffering = false
    @State private var mirrorRate: Float = 1.0
    @State private var mirrorVideoRange = ""
    @State private var mirrorAetherBadge = "Aether"
    @State private var mirrorDuration: Double = 0
    @State private var mirrorAudio: [AVMediaSelectionOption] = []
    @State private var mirrorMPVAudio: [EngineTrackItem] = []
    @State private var mirrorMPVSubtitles: [EngineTrackItem] = []
    @State private var mirrorSelectedMPVAudioId: Int?
    @State private var mirrorSelectedMPVSubId: Int?
    @State private var activeMPVCodepage: String = "utf-8"

    private struct ActiveLoadSnapshot {
        let url: URL
        let headers: [String: String]
        let startAt: Double
        let runtime: Double
        let extSubs: [DirectSubtitleFile]
        let subtitlesWanted: Bool
        let preferredExternalSubURL: URL?
    }
    @State private var didFallbackEngine = false
    @State private var activeLoadSnapshot: ActiveLoadSnapshot?

    init(client: JellyfinClient, item: JFItem) {
        self.client = client
        self.item = item
        self.directPlaylist = []
        _currentItem = State(initialValue: item)
        _currentDirectItem = State(initialValue: nil)
    }

    init(directItem: DirectPlayItem, playlist: [DirectPlayItem] = []) {
        self.client = nil
        self.item = nil
        self.directPlaylist = playlist.isEmpty ? [directItem] : playlist
        _currentItem = State(initialValue: nil)
        _currentDirectItem = State(initialValue: directItem)
    }

    private var subtitleStyle: SubtitleStyle {
        var s = SubtitleStyle.default
        s.fontScale = subScale
        s.backgroundOpacity = subBg
        return s
    }

    private var activeId: String {
        currentDirectItem?.id ?? currentItem?.Id ?? ""
    }

    private var scopeId: String {
        if let d = currentDirectItem {
            return TrackPreferenceKey.scope(seriesId: d.seriesTitle, itemId: d.id)
        }
        return TrackPreferenceKey.scope(seriesId: currentItem?.SeriesId, itemId: currentItem?.Id ?? "")
    }

    var body: some View {
        ZStack {
            if AppEnvironment.mockMode {
                LinearGradient(
                    colors: [
                        Color(red: 0.08, green: 0.11, blue: 0.17),
                        Color(red: 0.12, green: 0.13, blue: 0.16),
                        Color(red: 0.04, green: 0.04, blue: 0.06)
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                .overlay(
                    RadialGradient(
                        colors: [Theme.opticalBlue.opacity(0.18), .clear],
                        center: .center, startRadius: 40, endRadius: 720
                    )
                )
                .ignoresSafeArea()
            } else {
                Color.black.ignoresSafeArea()
                if mirrorBackend == .aether && AetherPlaybackController.isAvailable {
                    AetherVideoSurfaceView(controller: engine.aetherController)
                        .ignoresSafeArea()
                    AetherSubtitleOverlayView(controller: engine.aetherController, style: subtitleStyle)
                        .ignoresSafeArea()
                } else if mirrorBackend == .mpv && MPVPlaybackController.isAvailable {
                    MPVVideoSurfaceView(controller: engine.mpvController)
                        .ignoresSafeArea()
                } else {
                    PlayerLayerView(player: engine.player)
                        .ignoresSafeArea()
                }
            }

            if AppEnvironment.mockMode || mirrorBackend == .avplayer {
                SubtitleLayer(engine: engine, style: subtitleStyle)
            }

            // 控件隐藏时的常驻全屏焦点锚点，保证 Play/Pause 与方向键始终有接收者
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .focusable(!showControls && openMenu == nil && loadFailure == nil)
                .focused($backgroundFocused)
                .onPlayPauseCommand {
                    engine.togglePlay()
                    revealControls()
                }

            controls
                .opacity(showControls ? 1 : 0)
                .disabled(!showControls || openMenu != nil || loadFailure != nil)
                .allowsHitTesting(showControls && openMenu == nil && loadFailure == nil)
                .animation(.easeInOut(duration: 0.2), value: showControls)
                .focusSection()

            if let kind = openMenu {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)

                PlayerPopup(title: menuTitle(kind), rows: menuRows(kind)) { closeMenu() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 56)
                    .padding(.bottom, 150)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.92, anchor: .bottomTrailing).combined(with: .opacity))
            }

            if let skipSuggestion {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        SkipButton(suggestion: skipSuggestion) { skipNow() }
                    }
                }
                .padding(.trailing, 64)
                .padding(.bottom, 128)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.94, anchor: .bottomTrailing).combined(with: .opacity))
            }

            if let nextRef, let c = nextCountdown, !nextCancelled {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        UpNextCard(ref: nextRef,
                                   countdown: c,
                                   onPlay: { advance(to: nextRef) },
                                   onCancel: {
                                       nextCancelled = true
                                       nextCountdown = nil
                                   })
                            .padding(.trailing, 64)
                            .padding(.bottom, 128)
                    }
                }
                .transition(reduceMotion ? .opacity : .scale(scale: 0.94, anchor: .bottomTrailing).combined(with: .opacity))
            }

            if mirrorBuffering && !AppEnvironment.mockMode && loadFailure == nil {
                HStack(spacing: 12) {
                    ProgressView()
                        .tint(.white)
                    Text(L10n.t("缓冲中…", "Buffering…"))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .tvGlassCapsule()
                .allowsHitTesting(false)
            }

            if let statusToast {
                VStack {
                    Text(statusToast)
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22).padding(.vertical, 10)
                        .tvGlassCapsule()
                        .padding(.top, 46)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            if let failure = loadFailure {
                ZStack {
                    Color.black.opacity(0.65).ignoresSafeArea()
                    VStack(spacing: 22) {
                        Image(systemName: failure.canRetry ? "wifi.exclamationmark" : "exclamationmark.triangle")
                            .font(.system(size: 48))
                            .foregroundStyle(Theme.danger)

                        VStack(spacing: 10) {
                            Text(failure.message)
                                .font(.system(size: 28, weight: .bold))
                            if let hint = failure.hint {
                                Text(hint)
                                    .font(.system(size: 19))
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        }
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 580)

                        TVGlassContainer(spacing: 20) {
                            HStack(spacing: 20) {
                                if failure.canRetry {
                                    Button(L10n.t("重试", "Retry")) {
                                        Task { await start() }
                                    }
                                    .tvGlassButton(prominent: true)
                                }
                                Button(L10n.t("返回", "Back")) { close() }
                                    .tvGlassButton()
                            }
                        }
                    }
                    .padding(44)
                    .tvGlassSurface(corner: 28)
                }
            }
        }
        .onAppear {
            engine.playbackRate = PreferenceStorage.playbackRate
            engine.refreshAetherPlaybackSettingsIfNeeded()
            backgroundFocused = !showControls
            if showControls && controlFocus == nil {
                controlFocus = .play
            }
            scheduleHide()
        }
        .onChange(of: showControls) { visible in
            backgroundFocused = !visible && openMenu == nil && loadFailure == nil
            if !visible {
                controlFocus = nil
                hideTask?.cancel()
            } else {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    if showControls && openMenu == nil && controlFocus == nil {
                        controlFocus = .play
                    }
                }
                scheduleHide()
            }
        }
        .onChange(of: controlFocus) { _ in
            if showControls { scheduleHide() }
        }
        .onChange(of: mirrorIsPlaying) { playing in
            if playing {
                scheduleHide()
            } else {
                hideTask?.cancel()
                hideTask = nil
            }
        }
        .task(id: activeId) { await start() }
        .onDisappear {
            finalizePlayback()
            engine.mpvController.shutdown()
        }
        .onReceive(engine.$currentTime) { seconds in
            refreshSkip(at: seconds)
            refreshNextCountdown(at: seconds)
        }
        .onReceive(engine.$audioTracks) { options in
            mirrorAudio = options
            guard mirrorBackend == .avplayer, !options.isEmpty, !didRestoreAudio else { return }
            didRestoreAudio = true
            restoreAudioPreference(options)
        }
        .onReceive(engine.$mpvAudioTracks) { tracks in
            mirrorMPVAudio = tracks
            guard (mirrorBackend == .mpv || mirrorBackend == .aether), !tracks.isEmpty, !didRestoreAudio else { return }
            didRestoreAudio = true
            restoreMPVAudioPreference(tracks)
        }
        .onReceive(engine.$mpvSubtitleTracks) { tracks in
            mirrorMPVSubtitles = tracks
            if (mirrorBackend == .mpv || mirrorBackend == .aether), !tracks.isEmpty, !didRestoreMPVSubtitle {
                didRestoreMPVSubtitle = true
                restoreMPVSubtitlePreference(tracks)
            }
        }
        .onReceive(engine.$selectedMPVAudioId) { mirrorSelectedMPVAudioId = $0 }
        .onReceive(engine.$selectedMPVSubtitleId) { mirrorSelectedMPVSubId = $0 }
        .onReceive(engine.$activeBackend) { mirrorBackend = $0 }
        .onReceive(engine.$isPlaying) { mirrorIsPlaying = $0 }
        .onReceive(engine.$isBuffering) { mirrorBuffering = $0 }
        .onReceive(engine.$playbackRate) { mirrorRate = $0 }
        .onReceive(engine.$videoRangeText) { mirrorVideoRange = $0 }
        .onReceive(engine.$aetherBadgeText) { mirrorAetherBadge = $0 }
        .onReceive(engine.$duration) { mirrorDuration = $0 }
        .onReceive(engine.$errorText) { err in
            guard let err, !err.isEmpty, loadFailure == nil else { return }
            if attemptAutoBackendFallback(errorMessage: err) {
                return
            }
            loadFailure = .unknown(err)
        }
        .onMoveCommand { _ in
            guard !showControls else {
                scheduleHide()
                return
            }
            revealControls()
        }
        .onExitCommand {
            if openMenu != nil {
                closeMenu()
                return
            }
            if showControls {
                hideControlsNow()
                return
            }
            close()
        }
    }

    /// 字幕层独立观察 engine
    private struct SubtitleLayer: View {
        @ObservedObject var engine: PlaybackEngine
        let style: SubtitleStyle

        var body: some View {
            SubtitleOverlay(payload: engine.currentCuePayload, style: style)
        }
    }

    /// 进度条 + 时间码 + 当前章节独立观察 engine
    private struct TimelineRow: View {
        @ObservedObject var engine: PlaybackEngine
        let marks: [ChapterMark]
        let format: (Double) -> String
        let focusBinding: FocusState<PlayerControlFocus?>.Binding
        let onSeek: (Double) -> Void

        private var activeTime: Double {
            engine.pendingSeek ?? engine.uiTime
        }

        private var chapterTitle: String? {
            ChapterTimeline.currentTitle(at: activeTime, in: marks)
        }

        private var remainingTimeText: String {
            let rem = max(engine.duration - activeTime, 0)
            return "−" + format(rem)
        }

        var body: some View {
            VStack(spacing: 10) {
                ScrubBar(
                    current: activeTime,
                    buffered: engine.bufferedTime,
                    duration: max(engine.duration, 1),
                    marks: ChapterTimeline.ticks(marks),
                    format: format,
                    onScrub: { ratio in
                        onSeek(ratio * engine.duration)
                    }
                )
                .focused(focusBinding, equals: .scrub)

                HStack(spacing: 14) {
                    Text(format(activeTime))
                        .font(.system(size: 19, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.86))

                    if let chapterTitle {
                        Text("·")
                            .foregroundStyle(.white.opacity(0.40))
                        Text(chapterTitle)
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }

                    Spacer()

                    Text(remainingTimeText)
                        .font(.system(size: 19, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.72))
                }
            }
        }
    }

    // MARK: - 控制层

    private var titleText: String {
        if let d = currentDirectItem {
            if let sub = d.displaySubtitle, !sub.isEmpty {
                return "\(d.title) · \(sub)"
            }
            return d.title
        }
        if let series = currentItem?.SeriesName {
            return "\(series) · \(currentItem?.episodeLabel ?? currentItem?.Name ?? "")"
        }
        return currentItem?.Name ?? ""
    }

    private var chapterMarks: [ChapterMark] {
        ChapterTimeline.marks(from: currentItem?.Chapters ?? [], duration: mirrorDuration)
    }

    private var controls: some View {
        VStack {
            // 顶部：圆形玻璃关闭按钮 + 标题胶囊 + 引擎与动态范围标签
            HStack(spacing: 14) {
                Button {
                    close()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 56, height: 56)
                }
                .tvGlassButton()
                .buttonBorderShape(.circle)
                .accessibilityLabel(L10n.t("关闭", "Close"))
                .focused($controlFocus, equals: .close)

                HStack(spacing: 12) {
                    Text(titleText)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if let pos = NextEpisode.position(of: activeId, in: queue) {
                        Text("\(pos.index)/\(pos.total)")
                            .font(.system(size: 17, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 12)
                .tvGlassCapsule()

                Spacer()

                HStack(spacing: 10) {
                    Text(backendBadgeText)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(mirrorBackend == .avplayer ? Theme.textSecondary : Theme.positive)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .tvGlassCapsule()

                    if !mirrorVideoRange.isEmpty {
                        Text(mirrorVideoRange)
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .foregroundStyle(Theme.opticalBlue)
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .tvGlassCapsule()
                    }
                }
            }
            .padding(.horizontal, 56)
            .padding(.top, 44)
            .focusSection()

            Spacer()

            // 中部：快退 10s / 播放暂停 120pt / 快进 10s
            TVGlassContainer(spacing: 48) {
                HStack(spacing: 48) {
                    Button {
                        engine.skip(-10)
                        showToast(L10n.t("已快退 10 秒", "Rewound 10s"))
                        revealControls()
                    } label: {
                        Image(systemName: "gobackward.10")
                            .font(.system(size: 32, weight: .semibold))
                            .frame(width: 84, height: 84)
                    }
                    .tvGlassButton()
                    .buttonBorderShape(.circle)
                    .focused($controlFocus, equals: .back10)

                    Button {
                        engine.togglePlay()
                        revealControls()
                    } label: {
                        Image(systemName: mirrorIsPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 46, weight: .semibold))
                            .frame(width: 120, height: 120)
                    }
                    .tvGlassButton(prominent: true)
                    .buttonBorderShape(.circle)
                    .focused($controlFocus, equals: .play)
                    .defaultFocus($controlFocus, .play)

                    Button {
                        engine.skip(10)
                        showToast(L10n.t("已快进 10 秒", "Forwarded 10s"))
                        revealControls()
                    } label: {
                        Image(systemName: "goforward.10")
                            .font(.system(size: 32, weight: .semibold))
                            .frame(width: 84, height: 84)
                    }
                    .tvGlassButton()
                    .buttonBorderShape(.circle)
                    .focused($controlFocus, equals: .forward10)
                }
            }
            .frame(maxWidth: .infinity)
            .focusSection()

            Spacer()

            // 底部：时间轴 + 操作胶囊
            VStack(spacing: 16) {
                TimelineRow(
                    engine: engine,
                    marks: chapterMarks,
                    format: { timecode($0) },
                    focusBinding: $controlFocus
                ) { target in
                    engine.requestSeek(target)
                    revealControls()
                }
                .frame(maxWidth: .infinity)
                .focusSection()

                HStack {
                    Spacer(minLength: 0)

                    TVGlassContainer(spacing: 12) {
                        HStack(spacing: 12) {
                            if prevRef != nil {
                                Button { goPrevious() } label: {
                                    Label(L10n.t("上一集", "Previous"), systemImage: "backward.end.fill")
                                        .font(.system(size: 18, weight: .semibold))
                                }
                                .tvGlassButton()
                                .buttonBorderShape(.capsule)
                                .focused($controlFocus, equals: .prevEp)
                            }

                            if let nextRef {
                                Button { advance(to: nextRef) } label: {
                                    Label(L10n.t("下一集", "Next"), systemImage: "forward.end.fill")
                                        .font(.system(size: 18, weight: .semibold))
                                }
                                .tvGlassButton()
                                .buttonBorderShape(.capsule)
                                .focused($controlFocus, equals: .nextEp)
                            }

                            if chapterMarks.count > 1 {
                                Button { toggleMenu(.chapters) } label: {
                                    Label(L10n.t("章节", "Chapters"), systemImage: "list.bullet.rectangle")
                                        .font(.system(size: 18, weight: .semibold))
                                }
                                .tvGlassButton()
                                .buttonBorderShape(.capsule)
                                .focused($controlFocus, equals: .chapters)
                            }

                            Button { toggleMenu(.speed) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "speedometer")
                                        .foregroundStyle(abs(mirrorRate - 1.0) > 0.01 ? Theme.opticalBlue : Theme.textPrimary)
                                    Text(PlaybackSpeed.label(mirrorRate))
                                }
                                .font(.system(size: 18, weight: .semibold))
                            }
                            .tvGlassButton()
                            .buttonBorderShape(.capsule)
                            .focused($controlFocus, equals: .speed)

                            Button { toggleMenu(.subtitles) } label: {
                                HStack(spacing: 8) {
                                    let unified = (mirrorBackend == .mpv || mirrorBackend == .aether)
                                    let subOn = unified ? (mirrorSelectedMPVSubId != nil) : (selectedSubtitle != nil)
                                    Image(systemName: "captions.bubble")
                                        .foregroundStyle(subOn ? Theme.opticalBlue : Theme.textPrimary)
                                    Text(subOn ? L10n.t("字幕 开", "Subtitles On") : L10n.t("字幕", "Subtitles"))
                                }
                                .font(.system(size: 18, weight: .semibold))
                            }
                            .tvGlassButton()
                            .buttonBorderShape(.capsule)
                            .focused($controlFocus, equals: .subtitles)

                            let unifiedAudio = (mirrorBackend == .mpv || mirrorBackend == .aether)
                            let audioCount = unifiedAudio ? mirrorMPVAudio.count : (!audioStreams.isEmpty ? audioStreams.count : mirrorAudio.count)
                            if audioCount > 0 {
                                Button { toggleMenu(.audio) } label: {
                                    Label(L10n.t("音轨 \(audioCount)", "Audio \(audioCount)"),
                                          systemImage: "speaker.wave.2")
                                        .font(.system(size: 18, weight: .semibold))
                                }
                                .tvGlassButton()
                                .buttonBorderShape(.capsule)
                                .focused($controlFocus, equals: .audio)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .focusSection()
            }
            .padding(.horizontal, 56)
            .padding(.bottom, 40)
        }
        .background(
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.68), location: 0.0),
                    .init(color: .clear, location: 0.24),
                    .init(color: .clear, location: 0.62),
                    .init(color: .black.opacity(0.82), location: 1.0)
                ],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
        )
        .onPlayPauseCommand {
            engine.togglePlay()
            revealControls()
        }
    }

    // MARK: - 播放与会话生命周期

    private func start() async {
        loadFailure = nil
        didAdvance = false
        didFinalize = false
        nextCancelled = false
        nextCountdown = nil
        didRestoreAudio = false
        didRestoreMPVSubtitle = false
        didFallbackEngine = false
        activeLoadSnapshot = nil
        pendingInitialJellyfinSubtitle = nil
        didAutoSkipIntro = false
        segments = []
        skipSuggestion = nil
        currentAudioIndex = nil
        selectedSubtitle = nil
        activeMPVCodepage = "utf-8"
        engine.playbackRate = PreferenceStorage.playbackRate
        autoNextOn = PreferenceStorage.autoNextEpisode

        if AppEnvironment.mockMode {
            mirrorBackend = .mpv
            mirrorDuration = 2820
            engine.duration = 2820
            engine.uiTime = 1361
            engine.currentTime = 1361
            engine.bufferedTime = 1780
            mirrorIsPlaying = true
            mirrorVideoRange = "Dolby Vision"
            queue = [
                EpisodeRef(id: "e-1-7", season: 1, index: 7, name: "第七集", runtimeSeconds: 2820),
                EpisodeRef(id: "e-1-8", season: 1, index: 8, name: "第八集 · 林间回响", runtimeSeconds: 2820),
                EpisodeRef(id: "e-1-9", season: 1, index: 9, name: "第九集", runtimeSeconds: 2820)
            ]
            nextRef = queue.last
            prevRef = queue.first
            audioStreams = [
                JFMediaStream(Index: 1, streamType: "Audio", Codec: "eac3", Language: "jpn",
                              DisplayTitle: "日语 5.1", IsDefault: true, IsExternal: false,
                              Width: nil, Height: nil, Channels: 6, BitRate: nil,
                              VideoRange: nil, VideoRangeType: nil),
                JFMediaStream(Index: 2, streamType: "Audio", Codec: "aac", Language: "eng",
                              DisplayTitle: "英语 立体声", IsDefault: false, IsExternal: false,
                              Width: nil, Height: nil, Channels: 2, BitRate: nil,
                              VideoRange: nil, VideoRangeType: nil)
            ]
            currentAudioIndex = 1
            subtitleStreams = [
                JFMediaStream(Index: 3, streamType: "Subtitle", Codec: "ass", Language: "zho",
                              DisplayTitle: "简日双语", IsDefault: true, IsExternal: true,
                              Width: nil, Height: nil, Channels: nil, BitRate: nil,
                              VideoRange: nil, VideoRangeType: nil)
            ]
            selectedSubtitle = 3
            showControls = true
            return
        }

        if let direct = currentDirectItem {
            await startDirect(direct)
            return
        }

        guard let client, let playing = currentItem else {
            loadFailure = .badResponse
            return
        }

        do {
            let info = try await client.playbackInfo(itemId: playing.Id)
            let subtitlesWanted = !PreferenceStorage.subtitlesDisabled(scope: scopeId)
            let pref = AppEnvironment.testBackendOverride ?? PreferenceStorage.playerBackendPreference
            let hasDirectEngine = AetherPlaybackController.isAvailable || MPVPlaybackController.isAvailable
            let picked: JFMediaSource?
            if pref == .avplayer || !hasDirectEngine {
                picked = JellyfinEndpoints.pickSource(info.MediaSources, preferSubtitles: subtitlesWanted)
            } else {
                picked = SourcePicker.pickForMPV(info.MediaSources)
            }
            guard let source = picked else {
                loadFailure = .badResponse
                return
            }

            let candidates = SubtitlePlan.candidates(source: source, item: playing)
            subtitleStreams = candidates

            audioStreams = (source.MediaStreams ?? []).filter { $0.streamType == "Audio" }
            if currentAudioIndex == nil {
                currentAudioIndex = audioStreams.first(where: { $0.IsDefault == true })?.Index
                    ?? audioStreams.first?.Index
            }

            let runtime = JFTicks.toSeconds(playing.RunTimeTicks)
            let serverStored = JFTicks.toSeconds(playing.UserData?.PlaybackPositionTicks)
            let stored = max(serverStored, PreferenceStorage.resumeSeconds(playing.Id))
            var startSeconds = ResumePolicy.startSeconds(stored: stored,
                                                         duration: runtime,
                                                         played: playing.UserData?.Played ?? false)
            #if DEBUG
            if let forcedStart = AppEnvironment.debugStartSeconds {
                startSeconds = forcedStart
            }
            #endif

            let preSubtitle = subtitlesWanted ? resolveInitialSubtitle(from: candidates, preferBitmap: false) : nil
            let decision = PlaybackBackendPolicy.decide(
                preference: pref,
                container: source.Container,
                streams: source.MediaStreams ?? [],
                selectedSubtitle: preSubtitle,
                isDirectExternalURL: false,
                mpvAvailable: MPVPlaybackController.isAvailable,
                aetherAvailable: AetherPlaybackController.isAvailable
            )
            let initialSubtitle = subtitlesWanted
                ? resolveInitialSubtitle(from: candidates, preferBitmap: decision.backend == .aether)
                : nil

            engine.subtitleStyle = subtitleStyle
            mirrorBackend = decision.backend
            let playSessionId = UUID().uuidString
            context = PlaybackContext(itemId: playing.Id,
                                      mediaSourceId: source.Id,
                                      playSessionId: playSessionId,
                                      transcodingURL: source.TranscodingUrl)

            let authHeaders = ["Authorization": client.endpoints.authorization()]

            if decision.backend == .mpv || decision.backend == .aether {
                let url = client.directStreamURL(itemId: playing.Id, mediaSourceId: source.Id)
                streamURL = url
                pendingInitialJellyfinSubtitle = initialSubtitle
                selectedSubtitle = initialSubtitle?.Index

                var initialExternalSubURL: URL?
                let extSubs: [DirectSubtitleFile] = subtitlesWanted ? candidates.compactMap { sub in
                    guard sub.IsExternal == true else { return nil }
                    guard !SubtitlePlan.isRedundantExternal(sub, among: candidates,
                                                           includeBitmap: decision.backend == .aether) else {
                        return nil
                    }
                    let kind = SubtitlePlan.kind(of: sub)
                    let fmt: String
                    if kind == .bitmap {
                        guard decision.backend == .aether else { return nil }
                        let c = (sub.Codec ?? "").lowercased()
                        fmt = (c == "pgssub" || c == "hdmv_pgs_subtitle" || c == "pgs" || c.isEmpty) ? "sup" : c
                    } else if let textFmt = SubtitlePlan.downloadFormats(for: sub.Codec).first {
                        fmt = textFmt
                    } else {
                        return nil
                    }
                    let subURL = client.subtitleURL(itemId: playing.Id,
                                                    streamIndex: sub.Index,
                                                    format: fmt,
                                                    mediaSourceId: source.Id)
                    if sub.Index == initialSubtitle?.Index {
                        initialExternalSubURL = subURL
                    }
                    return DirectSubtitleFile(
                        id: subURL.absoluteString,
                        title: sub.DisplayTitle ?? sub.Language ?? L10n.t("外挂字幕", "External Subtitle"),
                        url: subURL,
                        format: fmt
                    )
                } : []

                activeLoadSnapshot = ActiveLoadSnapshot(
                    url: url,
                    headers: authHeaders,
                    startAt: startSeconds,
                    runtime: runtime,
                    extSubs: extSubs,
                    subtitlesWanted: subtitlesWanted,
                    preferredExternalSubURL: initialExternalSubURL
                )

                engine.prepare(url: url,
                               headers: authHeaders,
                               startAt: startSeconds,
                               expectedDuration: runtime,
                               backend: decision.backend,
                               externalSubtitles: decision.backend == .aether ? extSubs : [])
                if decision.backend == .mpv {
                    attachMPVExternalSubtitles(extSubs,
                                               subtitlesWanted: subtitlesWanted,
                                               preferredURL: initialExternalSubURL)
                }
            } else {
                let subIndex = initialSubtitle?.Index ?? -1
                let subMethod = SubtitlePlan.needsBurnIn(initialSubtitle) ? "Encode" : "External"
                if let raw = source.TranscodingUrl,
                   let url = JellyfinEndpoints.transcodingURL(raw,
                                                              relativeTo: client.endpoints.baseURL,
                                                              subtitleStreamIndex: subIndex,
                                                              subtitleMethod: subMethod) {
                    streamURL = url
                    engine.prepare(url: url, headers: authHeaders,
                                   startAt: startSeconds, expectedDuration: runtime, backend: .avplayer)
                } else if JellyfinEndpoints.needsRemux(container: source.Container) {
                    let url = client.endpoints.hlsMasterURL(
                        itemId: playing.Id, mediaSourceId: source.Id,
                        playSessionId: playSessionId,
                        subtitleStreamIndex: subIndex, subtitleMethod: subMethod)
                    streamURL = url
                    engine.prepare(url: url,
                                   headers: authHeaders,
                                   startAt: startSeconds, expectedDuration: runtime, backend: .avplayer)
                } else {
                    let url = client.directStreamURL(itemId: playing.Id, mediaSourceId: source.Id)
                    streamURL = url
                    engine.prepare(url: url, headers: authHeaders,
                                   startAt: startSeconds, expectedDuration: runtime, backend: .avplayer)
                }
            }

            engine.onProgress = { seconds, paused in
                let streamIndices = sessionStreamIndices()
                Task { [weak client] in
                    let isDirect = (engine.activeBackend == .mpv || engine.activeBackend == .aether)
                    await client?.sessionReport(event: .progress, itemId: playing.Id,
                                                positionTicks: JFTicks.from(seconds: seconds),
                                                isPaused: paused,
                                                mediaSourceId: source.Id,
                                                playSessionId: playSessionId,
                                                playMethod: isDirect ? "DirectPlay" : "DirectStream",
                                                audioStreamIndex: streamIndices.audio,
                                                subtitleStreamIndex: streamIndices.subtitle)
                }
            }
            engine.onFinished = { seconds in
                let streamIndices = sessionStreamIndices()
                Task { [weak client] in
                    let isDirect = (engine.activeBackend == .mpv || engine.activeBackend == .aether)
                    await client?.sessionReport(event: .stopped, itemId: playing.Id,
                                                positionTicks: JFTicks.from(seconds: seconds),
                                                isPaused: true,
                                                mediaSourceId: source.Id,
                                                playSessionId: playSessionId,
                                                playMethod: isDirect ? "DirectPlay" : "DirectStream",
                                                audioStreamIndex: streamIndices.audio,
                                                subtitleStreamIndex: streamIndices.subtitle)
                }
                advanceIfPossible()
            }
            let initialStreamIndices = sessionStreamIndices()
            await client.sessionReport(event: .start, itemId: playing.Id,
                                       positionTicks: JFTicks.from(seconds: startSeconds),
                                       isPaused: true,
                                       mediaSourceId: source.Id,
                                       playSessionId: playSessionId,
                                       playMethod: (decision.backend == .mpv || decision.backend == .aether) ? "DirectPlay" : "DirectStream",
                                       audioStreamIndex: initialStreamIndices.audio,
                                       subtitleStreamIndex: initialStreamIndices.subtitle)

            let remote = await client.mediaSegments(itemId: playing.Id)
            segments = remote.isEmpty
                ? IntroSkip.segmentsFromChapters(playing.Chapters ?? [])
                : remote

            if decision.backend == .avplayer, let initialSubtitle {
                applySubtitle(initialSubtitle, remember: false)
            }
        } catch {
            guard !Task.isCancelled else { return }
            loadFailure = PlaybackErrorClassifier.classify(error)
        }

        await loadQueue(for: playing)
    }

    private func startDirect(_ direct: DirectPlayItem) async {
        let pref = AppEnvironment.testBackendOverride ?? PreferenceStorage.playerBackendPreference
        let hasAss = direct.externalSubtitles.contains { ["ass", "ssa"].contains(($0.format ?? "").lowercased()) }
        let hasDVHint = direct.dynamicRangeTag == "Dolby Vision"
        let audioLower = (direct.audioTag ?? "").lowercased()
        let hasLosslessAudioHint = audioLower.contains("truehd") || audioLower.contains("atmos") || audioLower.contains("dts")
        let decision = PlaybackBackendPolicy.decide(
            preference: pref,
            container: direct.containerExtension,
            streams: [],
            selectedSubtitle: nil,
            isDirectExternalURL: true,
            directURLScheme: direct.url.scheme,
            hasAssDirectSubtitle: hasAss,
            hasDolbyVisionHint: hasDVHint,
            hasSpatialOrLosslessAudioHint: hasLosslessAudioHint,
            mpvAvailable: MPVPlaybackController.isAvailable,
            aetherAvailable: AetherPlaybackController.isAvailable
        )
        let startSeconds = LocalPlaybackStore.resumeSeconds(for: direct.id)
        engine.subtitleStyle = subtitleStyle
        mirrorBackend = decision.backend
        streamURL = direct.url
        audioStreams = []
        subtitleStreams = []

        let subtitlesWanted = !PreferenceStorage.subtitlesDisabled(scope: scopeId)
        activeLoadSnapshot = ActiveLoadSnapshot(
            url: direct.url,
            headers: direct.headers,
            startAt: startSeconds,
            runtime: -1,
            extSubs: direct.externalSubtitles,
            subtitlesWanted: subtitlesWanted,
            preferredExternalSubURL: direct.externalSubtitles.first?.url
        )

        engine.prepare(url: direct.url,
                       headers: direct.headers,
                       startAt: startSeconds,
                       expectedDuration: -1,
                       backend: decision.backend,
                       externalSubtitles: (decision.backend == .aether && subtitlesWanted) ? direct.externalSubtitles : [])

        if decision.backend == .mpv {
            attachMPVExternalSubtitles(direct.externalSubtitles,
                                       subtitlesWanted: subtitlesWanted,
                                       preferredURL: direct.externalSubtitles.first?.url)
        }

        engine.onProgress = { seconds, _ in
            LocalPlaybackStore.recordProgress(item: direct, position: seconds, duration: engine.duration)
        }
        engine.onFinished = { seconds in
            LocalPlaybackStore.recordProgress(item: direct, position: seconds, duration: max(engine.duration, seconds))
            advanceIfPossible()
        }

        // 同目录自动上下集队列
        if directPlaylist.count > 1 {
            queue = directPlaylist.enumerated().map { idx, d in
                EpisodeRef(id: d.id,
                           season: d.season ?? 1,
                           index: d.episode ?? (idx + 1),
                           name: d.title,
                           runtimeSeconds: 0)
            }
            refreshNeighbors(currentId: direct.id)
        } else {
            queue = []
            nextRef = nil
            prevRef = nil
        }
    }

    private func attachMPVExternalSubtitles(_ extSubs: [DirectSubtitleFile],
                                            subtitlesWanted: Bool,
                                            preferredURL: URL?) {
        if !subtitlesWanted {
            engine.selectMPVSubtitle(id: nil)
            return
        }
        for sub in extSubs {
            let isInit = (preferredURL != nil && sub.url == preferredURL)
            engine.addMPVExternalSubtitle(url: sub.url, select: isInit)
        }
    }

    private func attemptAutoBackendFallback(errorMessage _: String) -> Bool {
        let pref = AppEnvironment.testBackendOverride ?? PreferenceStorage.playerBackendPreference
        guard pref == .auto,
              !didFallbackEngine,
              engine.currentTime < 2.0,
              let snap = activeLoadSnapshot else {
            return false
        }

        if mirrorBackend == .aether && MPVPlaybackController.isAvailable {
            didFallbackEngine = true
            mirrorBackend = .mpv
            didRestoreAudio = false
            didRestoreMPVSubtitle = false
            engine.prepare(url: snap.url,
                           headers: snap.headers,
                           startAt: snap.startAt,
                           expectedDuration: snap.runtime,
                           backend: .mpv,
                           externalSubtitles: [])
            attachMPVExternalSubtitles(snap.extSubs,
                                       subtitlesWanted: snap.subtitlesWanted,
                                       preferredURL: snap.preferredExternalSubURL)
            showToast(L10n.t("AetherEngine 起播失败，已自动切换 MPVKit", "AetherEngine failed to start, switched to MPVKit"))
            return true
        }

        if mirrorBackend == .mpv && AetherPlaybackController.isAvailable {
            didFallbackEngine = true
            mirrorBackend = .aether
            didRestoreAudio = false
            didRestoreMPVSubtitle = false
            engine.prepare(url: snap.url,
                           headers: snap.headers,
                           startAt: snap.startAt,
                           expectedDuration: snap.runtime,
                           backend: .aether,
                           externalSubtitles: snap.subtitlesWanted ? snap.extSubs : [])
            showToast(L10n.t("MPVKit 起播失败，已自动切换 AetherEngine", "MPVKit failed to start, switched to AetherEngine"))
            return true
        }

        return false
    }

    private func loadQueue(for playing: JFItem) async {
        guard let client, playing.itemType == "Episode", let seriesId = playing.SeriesId else {
            queue = []
            queueItems = [:]
            nextRef = nil
            prevRef = nil
            return
        }
        let eps = (try? await client.allEpisodes(seriesId: seriesId)) ?? []
        guard !eps.isEmpty else { return }
        queueItems = Dictionary(eps.map { ($0.Id, $0) }, uniquingKeysWith: { a, _ in a })
        queue = NextEpisode.ordered(eps.compactMap(EpisodeRef.init))
        refreshNeighbors(currentId: playing.Id)
    }

    private func refreshNeighbors(currentId: String) {
        nextRef = NextEpisode.next(after: currentId, in: queue)
        prevRef = NextEpisode.previous(before: currentId, in: queue)
    }

    private func advance(to target: EpisodeRef) {
        if currentDirectItem != nil {
            if let directTarget = directPlaylist.first(where: { $0.id == target.id }) {
                switchToDirect(directTarget)
            }
            return
        }
        guard let item = queueItems[target.id] else { return }
        switchTo(item)
    }

    private func goPrevious() {
        guard let prev = prevRef else { return }
        if currentDirectItem != nil {
            if let directTarget = directPlaylist.first(where: { $0.id == prev.id }) {
                switchToDirect(directTarget)
            }
            return
        }
        guard let item = queueItems[prev.id] else { return }
        switchTo(item)
    }

    private func switchToDirect(_ target: DirectPlayItem) {
        guard target.id != currentDirectItem?.id else { return }
        didAdvance = true
        nextCountdown = nil

        let pos = SessionStopPosition.position(currentTime: engine.currentTime, duration: engine.duration)
        if let cur = currentDirectItem {
            LocalPlaybackStore.recordProgress(item: cur, position: pos, duration: engine.duration)
        }
        engine.onFinished = nil
        engine.onProgress = nil
        engine.stop()

        currentDirectItem = target
        showControls = true
        scheduleHide()
    }

    private func switchTo(_ target: JFItem) {
        guard target.Id != currentItem?.Id else { return }
        didAdvance = true
        nextCountdown = nil

        let pos = SessionStopPosition.position(currentTime: engine.currentTime, duration: engine.duration)
        if let ctxLocal = context {
            PreferenceStorage.rememberResume(ctxLocal.itemId, seconds: pos)
        }
        let ctx = context
        let streamIndices = sessionStreamIndices()
        engine.onFinished = nil
        engine.onProgress = nil
        engine.stop()
        if let ctx, let client, !AppEnvironment.mockMode {
            Task {
                await client.sessionReport(event: .stopped, itemId: ctx.itemId,
                                           positionTicks: JFTicks.from(seconds: pos),
                                           isPaused: true,
                                           mediaSourceId: ctx.mediaSourceId,
                                           playSessionId: ctx.playSessionId,
                                           audioStreamIndex: streamIndices.audio,
                                           subtitleStreamIndex: streamIndices.subtitle)
            }
        }

        currentItem = target
        showControls = true
        scheduleHide()
    }

    private func advanceIfPossible() {
        guard !didAdvance,
              autoNextOn,
              !nextCancelled,
              let next = nextRef else { return }
        if currentDirectItem != nil {
            if let directTarget = directPlaylist.first(where: { $0.id == next.id }) {
                switchToDirect(directTarget)
            }
            return
        }
        guard let target = queueItems[next.id] else { return }
        switchTo(target)
    }

    // MARK: - 片头 / 片尾

    private func refreshSkip(at seconds: Double) {
        let next = IntroSkip.suggestion(at: seconds, segments: segments)
        if next != skipSuggestion { skipSuggestion = next }

        guard let next, next.kind == .intro, autoSkipIntro, !didAutoSkipIntro else { return }
        didAutoSkipIntro = true
        skipSuggestion = nil
        engine.seek(to: next.target, precise: true)
    }

    private func refreshNextCountdown(at seconds: Double) {
        guard nextRef != nil, !nextCancelled, autoNextOn else {
            if nextCountdown != nil { nextCountdown = nil }
            return
        }
        if let c = UpNextPolicy.countdown(at: seconds, duration: engine.duration) {
            if nextCountdown != c { nextCountdown = c }
        } else {
            if nextCountdown != nil { nextCountdown = nil }
            if UpNextPolicy.shouldAdvance(autoPlay: autoNextOn,
                                          hasNext: true,
                                          userCancelled: nextCancelled,
                                          nearEnd: UpNextPolicy.isNearEnd(seconds: seconds,
                                                                          duration: engine.duration)) {
                advanceIfPossible()
            }
        }
    }

    private func skipNow() {
        guard let s = skipSuggestion else { return }
        engine.seek(to: s.target, precise: true)
        skipSuggestion = nil
        showToast(s.kind == .intro ? L10n.t("已跳过片头", "Skipped Intro") : L10n.t("已跳过片尾", "Skipped Outro"))
        revealControls()
    }

    // MARK: - 字幕 / 音轨

    private func applySubtitle(_ stream: JFMediaStream?, remember: Bool = true) {
        selectedSubtitle = stream?.Index
        if remember {
            if let stream {
                PreferenceStorage.rememberSubtitle(
                    TrackMatcher.describe(TrackDescriptor(stream: stream)), scope: scopeId)
            } else {
                PreferenceStorage.rememberSubtitleOff(scope: scopeId)
            }
        }
        guard let stream else {
            engine.subtitleTrack.load("")
            engine.currentCue = nil
            engine.currentCuePayload = nil
            engine.useEmbeddedSubtitle(nil)
            subtitlePayload = nil
            return
        }
        if AppEnvironment.mockMode { return }
        guard let client, let playing = currentItem else { return }
        if SubtitlePlan.needsBurnIn(stream) {
            restartBurning(stream)
            return
        }
        let mediaSourceId = context?.mediaSourceId
        Task {
            for fmt in SubtitlePlan.downloadFormats(for: stream.Codec) {
                let url = client.subtitleURL(itemId: playing.Id,
                                             streamIndex: stream.Index,
                                             format: fmt,
                                             mediaSourceId: mediaSourceId)
                let headers = ["Authorization": client.endpoints.authorization()]
                if let payload = try? await SubtitleLoader.fetchPayload(url, headers: headers),
                   !payload.text.isEmpty,
                   !SubtitleParser.parse(payload.text).isEmpty {
                    subtitlePayload = payload
                    engine.subtitleTrack.load(text: payload.text, encoding: payload.encoding)
                    engine.useEmbeddedSubtitle(nil)
                    return
                }
            }
            if let opt = embeddedMatch(for: stream) {
                engine.useEmbeddedSubtitle(opt)
            }
        }
    }

    private func restartBurning(_ stream: JFMediaStream) {
        guard let client,
              let ctx = context, let raw = ctx.transcodingURL,
              let url = JellyfinEndpoints.transcodingURL(raw,
                                                         relativeTo: client.endpoints.baseURL,
                                                         subtitleStreamIndex: stream.Index,
                                                         subtitleMethod: "Encode") else {
            if let opt = embeddedMatch(for: stream) { engine.useEmbeddedSubtitle(opt) }
            return
        }
        let at = engine.currentTime
        subtitlePayload = nil
        engine.subtitleTrack.load("")
        engine.currentCuePayload = nil
        engine.prepare(url: url, startAt: at)
        revealControls()
    }

    private func embeddedMatch(for stream: JFMediaStream) -> AVMediaSelectionOption? {
        let tracks = engine.embeddedSubtitleTracks
        guard !tracks.isEmpty else { return nil }
        let lang = (stream.Language ?? "").lowercased()
        let title = (stream.DisplayTitle ?? "").lowercased()
        for opt in tracks {
            let name = opt.displayName.lowercased()
            if !title.isEmpty, name.contains(title) { return opt }
            if !lang.isEmpty, let id = opt.locale?.identifier.lowercased(), id.contains(lang) { return opt }
        }
        return nil
    }

    private func applySubtitleOffset(_ step: TimeInterval) {
        engine.subtitleTrack.offset = step
        engine.currentCuePayload = engine.subtitleTrack.payload(at: engine.currentTime)
        engine.currentCue = engine.currentCuePayload?.text
        revealControls()
    }

    private func offsetLabel(_ s: TimeInterval) -> String {
        if abs(s) < 0.001 { return L10n.t("无", "None") }
        let sign = s > 0 ? "+" : "−"
        let a = abs(s)
        return a == a.rounded() ? "\(sign)\(Int(a))s" : "\(sign)\(a)s"
    }

    private func reDecodeSubtitle(as encoding: SubtitleTextEncoding) {
        guard let raw = subtitlePayload?.raw else { return }
        let payload = SubtitleLoader.decode(raw, as: encoding)
        subtitlePayload = payload
        engine.subtitleTrack.load(text: payload.text, encoding: payload.encoding)
        engine.currentCuePayload = engine.subtitleTrack.payload(at: engine.currentTime)
        engine.currentCue = engine.currentCuePayload?.text
        revealControls()
    }

    private func resolveInitialSubtitle(from streams: [JFMediaStream], preferBitmap: Bool = false) -> JFMediaStream? {
        guard !streams.isEmpty else { return nil }
        let descs = streams.map { TrackDescriptor(stream: $0) }
        if let pick = PreferenceStorage.resolveSubtitle(scope: scopeId, candidates: descs),
           let stream = streams.first(where: { $0.Index == pick.index }) {
            return stream
        }
        return SubtitlePlan.pickDefault(from: streams, preferBitmap: preferBitmap)
    }

    private func audioLabel(_ st: JFMediaStream) -> String {
        var parts: [String] = []
        if let code = st.Language, !code.isEmpty {
            let name = Locale.current.localizedString(forIdentifier: code)
                ?? Locale.current.localizedString(forLanguageCode: code)
            parts.append(name ?? code)
        }
        if let title = st.DisplayTitle, !title.isEmpty, parts.isEmpty {
            parts.append(title)
        }
        if let ch = st.Channels, ch > 0 {
            parts.append(ch == 1 ? L10n.t("单声道", "Mono") : (ch == 2 ? L10n.t("立体声", "Stereo") : L10n.t("\(ch) 声道", "\(ch)ch")))
        }
        if parts.isEmpty { parts.append(L10n.t("音轨 \(st.Index)", "Track \(st.Index)")) }
        return parts.joined(separator: " · ")
    }

    private func pickAudio(_ st: JFMediaStream) {
        currentAudioIndex = st.Index
        if AppEnvironment.mockMode { return }
        if let pos = audioStreams.firstIndex(where: { $0.Index == st.Index }),
           engine.audioTracks.count == audioStreams.count,
           pos < engine.audioTracks.count {
            engine.selectAudio(engine.audioTracks[pos])
            revealControls()
            return
        }
        rebuildStream(audioIndex: st.Index)
    }

    private func rebuildStream(audioIndex: Int) {
        guard let base = streamURL,
              var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return }
        var q = comps.queryItems ?? []
        q.removeAll { $0.name.lowercased() == "audiostreamindex" }
        q.append(URLQueryItem(name: "AudioStreamIndex", value: String(audioIndex)))
        comps.queryItems = q
        guard let url = comps.url else { return }
        streamURL = url
        let at = engine.currentTime
        let headers = activeLoadSnapshot?.headers
            ?? (client.map { ["Authorization": $0.endpoints.authorization()] } ?? [:])
        engine.prepare(url: url, headers: headers, startAt: at)
        revealControls()
    }

    private func selectAudio(_ option: AVMediaSelectionOption) {
        engine.selectAudio(option)
        guard let i = engine.audioTracks.firstIndex(of: option) else { return }
        let desc = TrackDescriptor(index: i,
                                   localeIdentifier: option.locale?.identifier,
                                   displayName: option.displayName)
        PreferenceStorage.rememberAudio(TrackMatcher.describe(desc), scope: scopeId)
    }

    private func restoreAudioPreference(_ options: [AVMediaSelectionOption]) {
        let descs = options.enumerated().map { i, opt in
            TrackDescriptor(index: i,
                            localeIdentifier: opt.locale?.identifier,
                            displayName: opt.displayName)
        }
        guard let pick = PreferenceStorage.resolveAudio(scope: scopeId, candidates: descs),
              pick.index >= 0, pick.index < options.count else { return }
        engine.selectAudio(options[pick.index])
    }

    private func restoreMPVAudioPreference(_ tracks: [EngineTrackItem]) {
        let descs = tracks.map { TrackDescriptor(index: $0.id, language: $0.language, title: $0.title) }
        if let pick = PreferenceStorage.resolveAudio(scope: scopeId, candidates: descs) {
            engine.selectMPVAudio(id: pick.index)
        }
    }

    private func restoreMPVSubtitlePreference(_ tracks: [EngineTrackItem]) {
        #if DEBUG
        if let forced = AppEnvironment.debugForceSubtitleCodec,
           let forcedTrack = tracks.first(where: { track in
               let codec = (track.codec ?? "").lowercased()
               if forced == "sup" || forced == "pgs" {
                   return codec.contains("pgs") || codec.contains("sup")
               }
               if forced == "ass" || forced == "ssa" {
                   return codec.contains("ass") || codec.contains("ssa")
               }
               return codec.contains(forced)
           }) {
            engine.selectMPVSubtitle(id: forcedTrack.id)
            return
        }
        #endif
        if PreferenceStorage.subtitlesDisabled(scope: scopeId) {
            engine.selectMPVSubtitle(id: nil)
            return
        }
        let descs = tracks.map { TrackDescriptor(index: $0.id, language: $0.language, title: $0.title) }
        if let pick = PreferenceStorage.resolveSubtitle(scope: scopeId, candidates: descs) {
            engine.selectMPVSubtitle(id: pick.index)
            return
        }
        if let target = pendingInitialJellyfinSubtitle {
            let targetDesc = TrackDescriptor(stream: target)
            if let matched = TrackMatcher.match(TrackMatcher.describe(targetDesc), in: descs) {
                engine.selectMPVSubtitle(id: matched.index)
                return
            }
        }
        if mirrorBackend == .aether,
           let zhPGS = tracks.first(where: {
               (LanguageCode.normalize($0.language) == "zh" || $0.title.contains("中") || $0.title.contains("简"))
                   && SubtitlePlan.kind(of: $0.codec) == .bitmap
           }) {
            engine.selectMPVSubtitle(id: zhPGS.id)
            return
        }
        if let zh = tracks.first(where: { LanguageCode.normalize($0.language) == "zh" || $0.title.contains("中") || $0.title.contains("简") }) {
            engine.selectMPVSubtitle(id: zh.id)
        }
    }

    private func selectMPVAudio(_ track: EngineTrackItem) {
        engine.selectMPVAudio(id: track.id)
        let desc = TrackDescriptor(index: track.id, language: track.language, title: track.title)
        PreferenceStorage.rememberAudio(TrackMatcher.describe(desc), scope: scopeId)
        revealControls()
    }

    private func selectMPVSubtitle(_ track: EngineTrackItem?) {
        engine.selectMPVSubtitle(id: track?.id)
        if let track {
            let desc = TrackDescriptor(index: track.id, language: track.language, title: track.title)
            PreferenceStorage.rememberSubtitle(TrackMatcher.describe(desc), scope: scopeId)
        } else {
            PreferenceStorage.rememberSubtitleOff(scope: scopeId)
        }
        revealControls()
    }

    private func mpvCodepage(for enc: SubtitleTextEncoding) -> String {
        switch enc {
        case .utf8:        return "utf-8"
        case .utf16LE:     return "utf-16le"
        case .utf16BE:     return "utf-16be"
        case .gb18030:     return "gb18030"
        case .big5:        return "big5"
        case .windows1252: return "cp1252"
        }
    }

    private func applyRate(_ rate: Float) {
        engine.setRate(rate)
        PreferenceStorage.playbackRate = rate
        showToast(L10n.t("播放速度 \(PlaybackSpeed.label(rate))", "Speed \(PlaybackSpeed.label(rate))"))
        revealControls()
    }

    // MARK: - 焦点与显隐管理

    private func showToast(_ text: String) {
        toastTask?.cancel()
        withAnimation(reduceMotion ? Theme.Motion.reducedFade : Theme.Motion.panel) {
            statusToast = text
        }
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(Theme.Motion.reducedFade) {
                statusToast = nil
            }
        }
    }

    /// 幂等退出清理：先读进度并摘回调再 stop，绝不会写 0 也不重复上报
    private func finalizePlayback() {
        guard !didFinalize else { return }
        didFinalize = true
        didAdvance = true
        hideTask?.cancel()
        hideTask = nil
        toastTask?.cancel()
        toastTask = nil

        let pos = SessionStopPosition.position(currentTime: engine.currentTime, duration: engine.duration)
        let streamIndices = sessionStreamIndices()
        engine.onProgress = nil
        engine.onFinished = nil

        if let direct = currentDirectItem, !AppEnvironment.mockMode {
            LocalPlaybackStore.recordProgress(item: direct, position: pos, duration: engine.duration)
        } else if let ctx = context, let client, !AppEnvironment.mockMode {
            PreferenceStorage.rememberResume(ctx.itemId, seconds: pos)
            Task {
                await client.sessionReport(event: .stopped, itemId: ctx.itemId,
                                           positionTicks: JFTicks.from(seconds: pos),
                                           isPaused: true,
                                           mediaSourceId: ctx.mediaSourceId,
                                           playSessionId: ctx.playSessionId,
                                           audioStreamIndex: streamIndices.audio,
                                           subtitleStreamIndex: streamIndices.subtitle)
            }
        }
        engine.stop()
    }

    private func close() {
        finalizePlayback()
        dismiss()
    }

    private func hideControlsNow() {
        hideTask?.cancel()
        hideTask = nil
        withAnimation(.easeOut(duration: 0.14)) { showControls = false }
        backgroundFocused = true
    }

    private func revealControls() {
        let wasHidden = !showControls
        withAnimation(.easeOut(duration: 0.15)) { showControls = true }
        if wasHidden {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 70_000_000)
                if showControls && openMenu == nil { controlFocus = .play }
                try? await Task.sleep(nanoseconds: 180_000_000)
                if showControls && openMenu == nil && controlFocus == nil { controlFocus = .play }
            }
        }
        scheduleHide()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = nil
        #if DEBUG
        if AppEnvironment.debugKeepControls { return }
        #endif
        guard showControls,
              openMenu == nil,
              mirrorIsPlaying,
              loadFailure == nil,
              !AppEnvironment.mockMode else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled,
                  showControls,
                  openMenu == nil,
                  mirrorIsPlaying,
                  loadFailure == nil else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                showControls = false
            }
        }
    }

    // MARK: - 弹窗菜单

    private func menuTitle(_ kind: PlayerMenuKind) -> String {
        switch kind {
        case .chapters:  return L10n.t("章节", "Chapters")
        case .speed:     return L10n.t("播放速度", "Playback Speed")
        case .subtitles: return L10n.t("字幕", "Subtitles")
        case .audio:     return L10n.t("音轨", "Audio")
        }
    }

    private func focusForMenu(_ kind: PlayerMenuKind) -> PlayerControlFocus {
        switch kind {
        case .chapters:  return .chapters
        case .speed:     return .speed
        case .subtitles: return .subtitles
        case .audio:     return .audio
        }
    }

    private func closeMenu() {
        let restoreKind = lastOpenedMenuKind ?? openMenu
        withAnimation(reduceMotion ? Theme.Motion.reducedFade : Theme.Motion.panel) { openMenu = nil }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 80_000_000)
            if showControls, let restoreKind {
                controlFocus = focusForMenu(restoreKind)
            }
        }
        scheduleHide()
    }

    private func toggleMenu(_ kind: PlayerMenuKind) {
        revealControls()
        hideTask?.cancel()
        hideTask = nil
        withAnimation(reduceMotion ? Theme.Motion.reducedFade : Theme.Motion.panel) {
            if openMenu == kind {
                openMenu = nil
            } else {
                lastOpenedMenuKind = kind
                openMenu = kind
            }
        }
    }

    private func menuRows(_ kind: PlayerMenuKind) -> [PlayerPopupRow] {
        var out: [PlayerPopupRow] = []
        var seq = 0
        func add(_ title: String,
                 detail: String? = nil,
                 selected: Bool = false,
                 keepOpen: Bool = false,
                 _ action: @escaping () -> Void) {
            out.append(PlayerPopupRow(id: seq, title: title, detail: detail,
                                      selected: selected) {
                action()
                if !keepOpen { closeMenu() }
            })
            seq += 1
        }

        func header(_ title: String) {
            out.append(PlayerPopupRow(id: seq, title: title, isHeader: true))
            seq += 1
        }

        switch kind {
        case .chapters:
            for ch in chapterMarks {
                add(ch.title, detail: timecode(ch.start)) {
                    engine.seek(to: ch.start, precise: true)
                }
            }

        case .speed:
            for rate in PlaybackSpeed.options {
                add(PlaybackSpeed.label(rate), selected: abs(rate - mirrorRate) < 0.001) {
                    applyRate(rate)
                }
            }

        case .subtitles:
            header(L10n.t("选择字幕", "Select Subtitle"))
            if (mirrorBackend == .mpv || mirrorBackend == .aether) && !AppEnvironment.mockMode {
                add(L10n.t("关闭字幕", "Off"), selected: mirrorSelectedMPVSubId == nil) { selectMPVSubtitle(nil) }
                for t in mirrorMPVSubtitles {
                    let detail = t.isExternal ? L10n.t("外挂", "External") : nil
                    add(t.readableTitle, detail: detail, selected: mirrorSelectedMPVSubId == t.id) {
                        selectMPVSubtitle(t)
                    }
                }
                header(L10n.t("调整字幕", "Subtitle Appearance"))
                add(L10n.t("字号 +", "Size +"), detail: String(format: "%.1f×", subScale), keepOpen: true) {
                    subScale = min((subScale + 0.1).roundedToTenth, 2.0)
                    engine.syncMPVSubtitleStyle(subtitleStyle)
                }
                add(L10n.t("字号 −", "Size −"), detail: String(format: "%.1f×", subScale), keepOpen: true) {
                    subScale = max((subScale - 0.1).roundedToTenth, 0.6)
                    engine.syncMPVSubtitleStyle(subtitleStyle)
                }
                add(L10n.t("背景更深", "Darker Bg"), detail: "\(Int((subBg * 100).rounded()))%", keepOpen: true) {
                    subBg = min((subBg + 0.1).roundedToTenth, 0.9)
                    engine.syncMPVSubtitleStyle(subtitleStyle)
                }
                add(L10n.t("背景更浅", "Lighter Bg"), detail: "\(Int((subBg * 100).rounded()))%", keepOpen: true) {
                    subBg = max((subBg - 0.1).roundedToTenth, 0.0)
                    engine.syncMPVSubtitleStyle(subtitleStyle)
                }
                for step in SubtitleTrack.offsetSteps {
                    add(L10n.t("延迟 ", "Delay ") + offsetLabel(step),
                        selected: abs(engine.subtitleTrack.offset - step) < 0.001,
                        keepOpen: true) {
                        engine.setMPVSubtitleDelay(step)
                        revealControls()
                    }
                }
                if mirrorBackend == .mpv {
                    for enc in SubtitleTextEncoding.manualOptions {
                        let cp = mpvCodepage(for: enc)
                        add(L10n.t("编码 ", "Encoding ") + enc.displayName,
                            selected: activeMPVCodepage == cp,
                            keepOpen: true) {
                            activeMPVCodepage = cp
                            engine.setMPVSubtitleCodepage(cp)
                            showToast(L10n.t("字幕编码已切换为 \(enc.displayName)", "Subtitle encoding: \(enc.displayName)"))
                        }
                    }
                }
            } else {
                add(L10n.t("关闭字幕", "Off"), selected: selectedSubtitle == nil) { applySubtitle(nil) }
                for s in subtitleStreams {
                    add(SubtitlePlan.label(s, supportsBitmapDirect: mirrorBackend == .mpv || mirrorBackend == .aether),
                        selected: selectedSubtitle == s.Index) {
                        applySubtitle(s)
                    }
                }
                header(L10n.t("调整字幕", "Subtitle Appearance"))
                add(L10n.t("字号 +", "Size +"), detail: String(format: "%.1f×", subScale), keepOpen: true) {
                    subScale = min((subScale + 0.1).roundedToTenth, 2.0)
                }
                add(L10n.t("字号 −", "Size −"), detail: String(format: "%.1f×", subScale), keepOpen: true) {
                    subScale = max((subScale - 0.1).roundedToTenth, 0.6)
                }
                add(L10n.t("背景更深", "Darker Bg"), detail: "\(Int((subBg * 100).rounded()))%", keepOpen: true) {
                    subBg = min((subBg + 0.1).roundedToTenth, 0.9)
                }
                add(L10n.t("背景更浅", "Lighter Bg"), detail: "\(Int((subBg * 100).rounded()))%", keepOpen: true) {
                    subBg = max((subBg - 0.1).roundedToTenth, 0.0)
                }
                for step in SubtitleTrack.offsetSteps {
                    add(L10n.t("延迟 ", "Delay ") + offsetLabel(step),
                        selected: abs(engine.subtitleTrack.offset - step) < 0.001,
                        keepOpen: true) { applySubtitleOffset(step) }
                }
                if subtitlePayload != nil {
                    for enc in SubtitleTextEncoding.manualOptions {
                        add(L10n.t("编码 ", "Encoding ") + enc.displayName,
                            selected: subtitlePayload?.encoding == enc,
                            keepOpen: true) { reDecodeSubtitle(as: enc) }
                    }
                }
            }

        case .audio:
            header(L10n.t("选择音轨", "Select Audio"))
            if (mirrorBackend == .mpv || mirrorBackend == .aether) && !AppEnvironment.mockMode {
                for t in mirrorMPVAudio {
                    add(t.readableTitle, selected: mirrorSelectedMPVAudioId == t.id) {
                        selectMPVAudio(t)
                    }
                }
            } else if audioStreams.count > 1 {
                for st in audioStreams {
                    add(audioLabel(st), selected: st.Index == currentAudioIndex) {
                        pickAudio(st)
                    }
                }
            } else {
                for (n, opt) in mirrorAudio.enumerated() {
                    add(opt.readableName(n), selected: n == 0) { selectAudio(opt) }
                }
            }
            if mirrorBackend == .aether, !AppEnvironment.mockMode {
                header(L10n.t("杜比视界输出选项", "Dolby Vision Panel"))
                let forceOn = PreferenceStorage.dolbyVisionPanelMode == .forceEnabled
                add(L10n.t("强制声明杜比视界显示面板", "Force DV Panel Declaration"),
                    detail: L10n.t("修复回音壁握手滞后", "Fix soundbar handshake lag"),
                    selected: forceOn) {
                    let next: DolbyVisionPanelMode = forceOn ? .auto : .forceEnabled
                    PreferenceStorage.dolbyVisionPanelMode = next
                    engine.refreshAetherPlaybackSettingsIfNeeded()
                    showToast(next == .forceEnabled
                              ? L10n.t("已强制声明杜比视界面板，正在重载", "Force DV panel enabled, reloading")
                              : L10n.t("已恢复自动检测杜比视界面板，正在重载", "Auto DV panel detection restored, reloading"))
                }
            }
        }
        return out
    }

    /// 把当前引擎选中的音轨/字幕轨映射为 Jellyfin MediaStream.Index，写入会话上报。
    private func sessionStreamIndices() -> SessionStreamIndices {
        SessionStreamIndexResolver.resolve(
            backend: mirrorBackend,
            selectedEngineAudioId: mirrorSelectedMPVAudioId,
            selectedEngineSubtitleId: mirrorSelectedMPVSubId,
            engineAudioTracks: mirrorMPVAudio,
            engineSubtitleTracks: mirrorMPVSubtitles,
            fallbackAudioIndex: currentAudioIndex,
            fallbackSubtitleIndex: selectedSubtitle,
            audioStreams: audioStreams,
            subtitleStreams: subtitleStreams
        )
    }

    private var backendBadgeText: String {
        switch mirrorBackend {
        case .aether: return mirrorAetherBadge
        case .mpv: return L10n.t("MPV · 原画", "MPV · Direct")
        case .avplayer: return L10n.t("原生解码", "Native")
        }
    }

    private func timecode(_ s: Double) -> String {
        TimeFormat.timecode(s)
    }
}

// MARK: - 片尾「即将播放下一集」

struct UpNextCard: View {
    let ref: EpisodeRef
    let countdown: Int
    let onPlay: () -> Void
    let onCancel: () -> Void
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("\(countdown) 秒后播放下一集", "Next episode in \(countdown)s"))
                .font(.system(size: 16, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.opticalBlue)

            Text(ref.label)
                .font(.system(size: 17, weight: .bold, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)

            Text(ref.name)
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)

            TVGlassContainer(spacing: 14) {
                HStack(spacing: 14) {
                    Button(action: onPlay) {
                        Label(L10n.t("立即播放", "Play Now"), systemImage: "play.fill")
                            .font(.system(size: 19, weight: .semibold))
                    }
                    .tvGlassButton(prominent: true)
                    .buttonBorderShape(.capsule)

                    Button(action: onCancel) {
                        Text(L10n.t("取消", "Cancel"))
                            .font(.system(size: 19, weight: .medium))
                    }
                    .tvGlassButton()
                    .buttonBorderShape(.capsule)
                }
            }
            .padding(.top, 4)
        }
        .padding(26)
        .frame(maxWidth: 460, alignment: .leading)
        .tvGlassSurface(corner: 28)
    }
}

// MARK: - 进度条（含缓冲进度条 + 浮标时间码 + 左右微调）

struct ScrubBar: View {
    let current: Double
    let buffered: Double
    let duration: Double
    var marks: [ChapterMark] = []
    let format: (Double) -> String
    var onScrub: (Double) -> Void

    @Environment(\.isFocused) private var focused
    @State private var dragRatio: Double?

    @State private var holdDir: Int = 0
    @State private var lastMoveAt: Date = .distantPast
    @State private var holdTask: Task<Void, Never>?
    @State private var clearDragTask: Task<Void, Never>?

    private var ratio: Double {
        dragRatio ?? (duration > 0 ? min(max(current / duration, 0), 1) : 0)
    }

    private var bufferedRatio: Double {
        duration > 0 ? min(max(buffered / duration, 0), 1) : 0
    }

    private var barHeight: CGFloat { focused ? 12 : 8 }

    /// 按秒计算单步步长（10s），无论片长 20 分钟还是 3 小时都跟手
    private var stepRatio: Double {
        min(max(10.0 / max(duration, 1), 0.0015), 0.04)
    }

    private func nudge(_ dir: Int) {
        let next = min(max(ratio + Double(dir) * stepRatio, 0), 1)
        dragRatio = next
        onScrub(next)
        holdDir = dir
        lastMoveAt = Date()
        startHold()
        scheduleClearDrag()
    }

    private func scheduleClearDrag() {
        clearDragTask?.cancel()
        clearDragTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled else { return }
            dragRatio = nil
        }
    }

    private func startHold() {
        guard holdTask == nil else { return }
        holdTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 110_000_000)
                if Task.isCancelled { break }
                if Date().timeIntervalSince(lastMoveAt) > 0.45 { break }
                let cur = dragRatio ?? ratio
                let next = min(max(cur + Double(holdDir) * stepRatio * 1.4, 0), 1)
                dragRatio = next
                onScrub(next)
                scheduleClearDrag()
            }
            holdTask = nil
        }
    }

    private func stopHold() {
        holdTask?.cancel()
        holdTask = nil
        clearDragTask?.cancel()
        clearDragTask = nil
        holdDir = 0
        dragRatio = nil
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let thumbX = w * ratio

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.20))
                    .frame(height: barHeight)

                if bufferedRatio > ratio {
                    Capsule()
                        .fill(.white.opacity(0.32))
                        .frame(width: max(w * bufferedRatio, barHeight), height: barHeight)
                }

                Capsule()
                    .fill(Color.white)
                    .frame(width: max(thumbX, barHeight), height: barHeight)

                if !marks.isEmpty {
                    ForEach(marks.indices, id: \.self) { i in
                        Rectangle()
                            .fill(.white.opacity(0.55))
                            .frame(width: 2, height: barHeight + 6)
                            .offset(x: w * marks[i].fraction - 1)
                    }
                }

                Circle()
                    .fill(.white)
                    .frame(width: focused ? 26 : 12)
                    .shadow(color: .white.opacity(focused ? 0.55 : 0), radius: 10)
                    .offset(x: min(max(thumbX - (focused ? 13 : 6), 0), w - (focused ? 26 : 12)))
                    .overlay(alignment: .top) {
                        if focused {
                            Text(format(ratio * duration))
                                .font(.system(size: 15, weight: .bold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12).padding(.vertical, 5)
                                .tvGlassCapsule(tint: .black.opacity(0.45))
                                .fixedSize()
                                .offset(y: -44)
                        }
                    }
            }
            .animation(.easeOut(duration: 0.12), value: focused)
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 46)
        .contentShape(Rectangle())
        .focusable()
        .onMoveCommand { dir in
            switch dir {
            case .left:  nudge(-1)
            case .right: nudge(+1)
            default: break
            }
        }
        .onChange(of: focused) { on in
            if !on { stopHold() }
        }
    }
}

// MARK: - AVPlayerLayer 宿主

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> UIView {
        let view = PlayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        (uiView as? PlayerUIView)?.playerLayer.player = player
    }

    final class PlayerUIView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = true
            backgroundColor = .black
            playerLayer.videoGravity = .resizeAspect
            playerLayer.backgroundColor = UIColor.black.cgColor
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            playerLayer.frame = bounds
        }
    }
}

extension AVMediaSelectionOption {
    func readableName(_ index: Int) -> String {
        var parts: [String] = []

        let raw = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let blank = raw.isEmpty
            || raw.lowercased() == "unknown"
            || raw.lowercased() == "undefined"
            || raw.lowercased() == "audio"
        if !blank { parts.append(raw) }

        if let id = locale?.identifier, !id.isEmpty {
            let lang = Locale.current.localizedString(forIdentifier: id)
                ?? Locale.current.localizedString(forLanguageCode: id)
            parts.append(lang ?? id)
        }

        if let plist = propertyList() as? [String: Any],
           let ch = plist["Channels"] as? Int, ch > 0 {
            parts.append(ch == 1 ? L10n.t("单声道", "Mono") : (ch == 2 ? L10n.t("立体声", "Stereo") : L10n.t("\(ch) 声道", "\(ch)ch")))
        }

        if parts.isEmpty { return L10n.t("音轨 \(index + 1)", "Track \(index + 1)") }
        return parts.joined(separator: " · ")
    }

    var readableName: String { readableName(0) }
}

// MARK: - 自绘菜单

enum PlayerMenuKind: Hashable {
    case chapters, speed, subtitles, audio
}

struct PlayerPopupRow: Identifiable {
    let id: Int
    let title: String
    var detail: String? = nil
    var selected: Bool = false
    var isHeader: Bool = false
    var action: () -> Void = {}
}

private struct PlayerPopup: View {
    let title: String
    let rows: [PlayerPopupRow]
    let close: () -> Void

    @FocusState private var focus: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 26)
                .padding(.top, 22)
                .padding(.bottom, 12)

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(rows) { row in
                        if row.isHeader {
                            PopupSectionHeader(title: row.title)
                        } else {
                            Button(action: row.action) {
                                PopupRowLabel(row: row)
                            }
                            .buttonStyle(PopupRowButtonStyle())
                            .focused($focus, equals: row.id)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 16)
            }
        }
        .frame(width: 640)
        .frame(maxHeight: 620)
        .tvGlassSurface(corner: 30)
        .focusSection()
        .onAppear {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 90_000_000)
                focus = rows.first(where: { !$0.isHeader && $0.selected })?.id
                    ?? rows.first(where: { !$0.isHeader })?.id
            }
        }
    }
}

private struct PopupSectionHeader: View {
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45))
            Rectangle()
                .fill(.white.opacity(0.10))
                .frame(height: 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }
}

private struct PopupRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(Theme.Motion.press, value: configuration.isPressed)
    }
}

private struct PopupRowLabel: View {
    let row: PlayerPopupRow
    @Environment(\.isFocused) private var focused

    var body: some View {
        HStack(spacing: 10) {
            Text(row.title)
                .font(.system(size: 21, weight: row.selected || focused ? .semibold : .regular))
                .foregroundStyle(focused ? Theme.glassInk : (row.selected ? .white : .white.opacity(0.88)))
            Spacer(minLength: 0)
            if let d = row.detail {
                Text(d)
                    .font(.system(size: 16, design: .monospaced))
                    .foregroundStyle(focused ? Theme.glassInk.opacity(0.72) : .white.opacity(0.55))
            }
            if row.selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(focused ? Theme.glassInk : Theme.opticalBlue)
            }
        }
        .goldenPad(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.white.opacity(focused ? 0.95 : 0.0))
                .shadow(color: .black.opacity(focused ? 0.28 : 0.0), radius: 12, y: 4)
        )
        .animation(Theme.Motion.press, value: focused)
    }
}

private extension Double {
    var roundedToTenth: Double { (self * 10).rounded() / 10 }
}
