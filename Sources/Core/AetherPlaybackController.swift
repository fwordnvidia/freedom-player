import Combine
import Foundation
import SwiftUI

#if canImport(AetherBridge) && canImport(UIKit)
import AetherBridge
import AVFoundation
import AVKit
import OSLog
import UIKit

/// 基于 AetherEngine 的播放器控制器：
/// - 杜比视界 Profile 7 解锁：支持路径 2「曲线折叠 (`DolbyVisionFelCurves`)」与路径 1「真双层 12-bit 合成 (`DualLayerDolbyVision`)」
/// - 无损空间音频：支持 TrueHD Atmos (`TrueHDObjectAudio`) / DTS:X (`DTSXObjectAudio`) 渲染为 24-bit PCM / Dolby MAT
/// - 图文全能字幕：直接输出 `subtitleCues`（Text / RichText / PGS & DVB & DVD 位图）由 `AetherSubtitleOverlayView` 叠层绘制
@MainActor
final class AetherPlaybackController: ObservableObject {

    static var isAvailable: Bool { true }

    static var builtInCapabilitiesSummary: String {
        var tags: [String] = []
        if AetherEngine.OptionalComponent.dolbyVisionFelCurves.isBuiltIn { tags.append(L10n.t("P7 曲线折叠", "P7 FEL Curve Fold")) }
        if AetherEngine.OptionalComponent.dualLayerDolbyVision.isBuiltIn { tags.append(L10n.t("P7 双层12-bit", "P7 Dual-Layer 12-bit")) }
        if AetherEngine.OptionalComponent.trueHDObjectAudio.isBuiltIn { tags.append("TrueHD Atmos") }
        if AetherEngine.OptionalComponent.dtsxObjectAudio.isBuiltIn { tags.append(L10n.t("DTS:X 天空声道", "DTS:X Spatial")) }
        return tags.isEmpty ? L10n.t("基础内核", "Base Engine") : L10n.t("内置能力：", "Built-in: ") + tags.joined(separator: " · ")
    }

    private nonisolated static let diagLog = Logger(subsystem: "com.freedomplayer.diag", category: "Aether")

    let engine: AetherEngine?

    @Published var subtitleCues: [AESubtitleCue] = []
    @Published var currentVideoFormat: VideoFormat = .sdr
    @Published var currentSourceVideoFormat: VideoFormat = .sdr
    @Published var currentSourceDVProfile: Int?
    @Published var currentDolbyVisionConversion: DolbyVisionConversion?
    @Published var currentDolbyVisionFoldState: DolbyVisionFoldState?
    @Published var currentVideoRoute: VideoRoute = .none
    @Published var currentAudioDelivery: AudioDelivery = .none
    @Published var isAwaitingDisplaySwitch: Bool = false
    @Published var rawVideoWidth: Double = 0
    @Published var rawVideoHeight: Double = 0
    @Published var rawVideoPixelAspectRatio: Double = 1.0
    @Published var activeDolbyVisionP7Mode: DolbyVisionP7Mode = .auto

    var onTimeUpdate: ((Double) -> Void)?
    var onBufferedUpdate: ((Double) -> Void)?
    var onDurationUpdate: ((Double) -> Void)?
    var onPlayingChanged: ((Bool) -> Void)?
    var onBufferingChanged: ((Bool) -> Void)?
    var onRateChanged: ((Float) -> Void)?
    var onTracksChanged: (([EngineTrackItem], [EngineTrackItem], Int?, Int?) -> Void)?
    var onVideoRangeChanged: ((String) -> Void)?
    var onAetherBadgeChanged: ((String) -> Void)?
    var onError: ((String) -> Void)?
    var onEOF: (() -> Void)?

    private var cancellables = Set<AnyCancellable>()
    private var loadTask: Task<Void, Never>?
    private var desiredRate: Float = 1.0
    private var sessionActive = false
    private var knownAudioTracks: [TrackInfo] = []
    private var knownSubtitleTracks: [TrackInfo] = []
    private var selectedAudioId: Int?
    private var selectedSubtitleId: Int?
    private var pendingSubtitleDelay: Double = 0
    private var tempSubtitleFiles: [URL] = []
    private var allSubtitleCues: [AESubtitleCue] = []
    private var currentSourceTime: Double = 0
    private var lastLoggedSubSummary: String = ""
    private var lastPlaybackTime: Double = 0

    private struct LoadRequest {
        let url: URL
        let headers: [String: String]
        let externalSubtitles: [DirectSubtitleFile]
    }

    private struct PendingTrackRestore {
        let audioId: Int?
        let subtitleId: Int?
        var audioDone = false
        var subtitleDone = false
    }

    private var lastLoadRequest: LoadRequest?
    private var appliedSettings: AetherPlaybackSettings?
    private var pendingTrackRestore: PendingTrackRestore?
    private var settingsReloadTask: Task<Void, Never>?

    init() {
        EngineLog.handler = { line in
            if line.contains("[VTProbe]")
                || line.contains("[SourceOpen]")
                || line.contains("[AetherEngine]")
                || line.contains("[DisplayCriteria]")
                || line.contains("dispatch:")
                || line.contains("forward-only")
                || line.contains("software")
                || line.contains("Dolby")
                || line.contains("DV")
                || line.contains("reload")
                || line.contains("route") {
                AetherPlaybackController.emitDiagSync("AE \(line)")
            }
        }
        do {
            let instance = try AetherEngine()
            instance.nativeAudioSessionActivationEnabled = true
            instance.ownsVideoNowPlayingSession = false
            instance.maximumSubtitleAdvanceSeconds = 0
            self.engine = instance
            bindPublishers(instance)
        } catch {
            self.engine = nil
            EngineLogError("AetherEngine init failed: \(error.localizedDescription)")
        }
    }

    private func bindPublishers(_ ae: AetherEngine) {
        ae.clock.$currentTime
            .receive(on: RunLoop.main)
            .sink { [weak self] secs in
                guard let self, self.sessionActive, secs.isFinite else { return }
                self.lastPlaybackTime = secs
                self.onTimeUpdate?(secs)
            }
            .store(in: &cancellables)

        ae.clock.$sourceTime
            .receive(on: RunLoop.main)
            .sink { [weak self] srcTime in
                guard let self, self.sessionActive, srcTime.isFinite else { return }
                self.currentSourceTime = srcTime
                self.refreshActiveSubtitles(force: false)
            }
            .store(in: &cancellables)

        ae.clock.$bufferedPosition
            .receive(on: RunLoop.main)
            .sink { [weak self] buf in
                guard let self, self.sessionActive, buf.isFinite else { return }
                self.onBufferedUpdate?(buf)
            }
            .store(in: &cancellables)

        ae.$duration
            .receive(on: RunLoop.main)
            .sink { [weak self] dur in
                guard let self, self.sessionActive, dur.isFinite, dur > 0 else { return }
                self.onDurationUpdate?(dur)
            }
            .store(in: &cancellables)

        ae.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] st in
                guard let self, self.sessionActive else { return }
                switch st {
                case .playing:
                    self.onPlayingChanged?(true)
                case .paused, .idle, .loading:
                    self.onPlayingChanged?(false)
                case .seeking:
                    break
                case .ended:
                    self.onPlayingChanged?(false)
                    self.onEOF?()
                case .error(let msg):
                    self.onPlayingChanged?(false)
                    if !msg.isEmpty {
                        self.onError?(msg)
                    }
                }
            }
            .store(in: &cancellables)

        ae.$playbackPhase
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in
                guard let self, self.sessionActive else { return }
                switch phase {
                case .loading, .rebuffering, .stalled:
                    self.onBufferingChanged?(true)
                default:
                    self.onBufferingChanged?(false)
                }
            }
            .store(in: &cancellables)

        ae.$videoFormat
            .receive(on: RunLoop.main)
            .sink { [weak self] fmt in
                guard let self, self.sessionActive else { return }
                self.currentVideoFormat = fmt
                self.emitVideoRangeBadge()
                self.diagLogState("videoFormat=\(fmt)")
            }
            .store(in: &cancellables)

        ae.$sourceVideoFormat
            .receive(on: RunLoop.main)
            .sink { [weak self] fmt in
                guard let self, self.sessionActive else { return }
                self.currentSourceVideoFormat = fmt
                self.emitVideoRangeBadge()
                self.diagLogState("sourceVideoFormat=\(fmt)")
            }
            .store(in: &cancellables)

        ae.$sourceDVProfile
            .receive(on: RunLoop.main)
            .sink { [weak self] profile in
                guard let self, self.sessionActive else { return }
                self.currentSourceDVProfile = profile
                self.emitAetherBadge()
                self.emitVideoRangeBadge()
            }
            .store(in: &cancellables)

        ae.$dolbyVisionConversion
            .receive(on: RunLoop.main)
            .sink { [weak self] conv in
                guard let self, self.sessionActive else { return }
                self.currentDolbyVisionConversion = conv
                self.emitAetherBadge()
                self.diagLogState("dvConversion=\(String(describing: conv))")
            }
            .store(in: &cancellables)

        ae.$dolbyVisionFoldState
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                guard let self, self.sessionActive else { return }
                self.currentDolbyVisionFoldState = state
                self.emitAetherBadge()
                self.diagLogState("foldState=\(String(describing: state))")
            }
            .store(in: &cancellables)

        ae.$videoRoute
            .receive(on: RunLoop.main)
            .sink { [weak self] route in
                guard let self, self.sessionActive else { return }
                self.currentVideoRoute = route
                self.emitAetherBadge()
                self.diagLogState("videoRoute=\(route.rawValue)")
            }
            .store(in: &cancellables)

        ae.$audioDelivery
            .receive(on: RunLoop.main)
            .sink { [weak self] delivery in
                guard let self, self.sessionActive else { return }
                self.currentAudioDelivery = delivery
                self.diagLogState("audioDelivery=\(delivery.rawValue)")
            }
            .store(in: &cancellables)

        ae.$isAwaitingDisplaySwitch
            .receive(on: RunLoop.main)
            .sink { [weak self] awaiting in
                guard let self, self.sessionActive else { return }
                self.isAwaitingDisplaySwitch = awaiting
                self.emitVideoRangeBadge()
                if awaiting {
                    self.diagLogState("awaitingDisplaySwitch=true")
                }
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(ae.$sourceVideoWidth, ae.$sourceVideoHeight)
            .receive(on: RunLoop.main)
            .sink { [weak self] w, h in
                guard let self, self.sessionActive else { return }
                self.rawVideoWidth = Double(w)
                self.rawVideoHeight = Double(h)
                self.rawVideoPixelAspectRatio = self.engine?.sourceVideoPixelAspectRatio ?? 1.0
            }
            .store(in: &cancellables)

        ae.$audioTracks
            .receive(on: RunLoop.main)
            .sink { [weak self] tracks in
                guard let self, self.sessionActive else { return }
                self.knownAudioTracks = tracks
                if var pending = self.pendingTrackRestore, !pending.audioDone, !tracks.isEmpty {
                    pending.audioDone = true
                    if let id = pending.audioId, tracks.contains(where: { $0.id == id }) {
                        ae.selectAudioTrack(index: id)
                    }
                    self.pendingTrackRestore = pending
                }
                self.emitTracks()
            }
            .store(in: &cancellables)

        ae.$activeAudioTrackIndex
            .receive(on: RunLoop.main)
            .sink { [weak self] idx in
                guard let self, self.sessionActive else { return }
                self.selectedAudioId = idx
                self.emitTracks()
            }
            .store(in: &cancellables)

        ae.$subtitleTracks
            .receive(on: RunLoop.main)
            .sink { [weak self] tracks in
                guard let self, self.sessionActive else { return }
                self.knownSubtitleTracks = tracks
                if var pending = self.pendingTrackRestore, !pending.subtitleDone, !tracks.isEmpty {
                    pending.subtitleDone = true
                    if let id = pending.subtitleId, tracks.contains(where: { $0.id == id }) {
                        ae.selectSubtitleTrack(index: id)
                    } else {
                        ae.clearSubtitle()
                    }
                    self.pendingTrackRestore = pending
                }
                self.emitTracks()
            }
            .store(in: &cancellables)

        ae.$activeSubtitleTrackIndex
            .receive(on: RunLoop.main)
            .sink { [weak self] idx in
                guard let self, self.sessionActive else { return }
                self.selectedSubtitleId = idx
                self.emitTracks()
            }
            .store(in: &cancellables)

        ae.$subtitleCues
            .receive(on: RunLoop.main)
            .sink { [weak self] cues in
                guard let self, self.sessionActive else {
                    self?.allSubtitleCues = []
                    self?.subtitleCues = []
                    return
                }
                self.allSubtitleCues = cues
                self.refreshActiveSubtitles(force: true)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleSettingsReloadIfNeeded()
                }
            }
            .store(in: &cancellables)
    }

    func prepare(url: URL,
                 headers: [String: String] = [:],
                 startAt: Double = 0,
                 autoplay: Bool = true,
                 rate: Float = 1.0,
                 dvP7Mode: DolbyVisionP7Mode,
                 spatialLayout: SpatialAudioLayoutPreference,
                 externalSubtitles: [DirectSubtitleFile] = []) {
        settingsReloadTask?.cancel()
        settingsReloadTask = nil
        prepareInternal(url: url, headers: headers, startAt: startAt, autoplay: autoplay,
                        rate: rate, dvP7Mode: dvP7Mode, spatialLayout: spatialLayout,
                        externalSubtitles: externalSubtitles, restore: nil)
    }

    private func prepareInternal(url: URL,
                                 headers: [String: String],
                                 startAt: Double,
                                 autoplay: Bool,
                                 rate: Float,
                                 dvP7Mode: DolbyVisionP7Mode,
                                 spatialLayout: SpatialAudioLayoutPreference,
                                 externalSubtitles: [DirectSubtitleFile],
                                 restore: PendingTrackRestore?) {
        loadTask?.cancel()
        loadTask = nil

        guard let ae = engine else {
            onError?(L10n.t("AetherEngine 初始化失败", "Failed to initialize AetherEngine"))
            return
        }

        let machineId = DeviceHardware.machineIdentifier
        let isLegacyA10X = DeviceHardware.isLegacyA10XAppleTV(machine: machineId)
        let resolvedP7 = dvP7Mode.resolved(isLegacyA10X: isLegacyA10X)
        let resolvedSpatial = spatialLayout.resolved(isLegacyA10X: isLegacyA10X)
        let dvPanelMode = PreferenceStorage.dolbyVisionPanelMode

        cleanupTempSubtitles()
        desiredRate = rate
        pendingTrackRestore = restore
        lastLoadRequest = LoadRequest(url: url, headers: headers, externalSubtitles: externalSubtitles)
        appliedSettings = AetherPlaybackSettings(p7Mode: dvP7Mode, spatialLayout: spatialLayout, panelMode: dvPanelMode)
        lastPlaybackTime = startAt
        activeDolbyVisionP7Mode = resolvedP7
        currentVideoFormat = .sdr
        currentSourceVideoFormat = .sdr
        currentSourceDVProfile = nil
        currentDolbyVisionConversion = nil
        currentDolbyVisionFoldState = nil
        currentVideoRoute = .none
        currentAudioDelivery = .none
        isAwaitingDisplaySwitch = false
        rawVideoWidth = 0
        rawVideoHeight = 0
        rawVideoPixelAspectRatio = 1.0
        sessionActive = true
        knownAudioTracks = []
        knownSubtitleTracks = []
        selectedAudioId = nil
        selectedSubtitleId = nil
        allSubtitleCues = []
        currentSourceTime = startAt
        lastLoggedSubSummary = ""
        subtitleCues = []
        emitAetherBadge()

        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let avHasDV: Bool
                let sysMatchContent: Bool
                #if os(tvOS)
                avHasDV = AVPlayer.availableHDRModes.contains(.dolbyVision)
                let keyWin = Self.foregroundKeyWindow()
                sysMatchContent = keyWin?.avDisplayManager.isDisplayCriteriaMatchingEnabled ?? true
                #else
                avHasDV = false
                sysMatchContent = true
                #endif

                let panelHasDV: Bool
                switch dvPanelMode {
                case .auto: panelHasDV = avHasDV
                case .forceEnabled: panelHasDV = true
                case .disabled: panelHasDV = false
                }

                Self.emitDiag(
                    "prepare machineId=\(machineId) a10x=\(isLegacyA10X) dvP7=\(dvP7Mode.rawValue)->\(resolvedP7.rawValue) spatial=\(spatialLayout.rawValue)->\(resolvedSpatial.rawValue) dvPanelMode=\(dvPanelMode.rawValue) avHasDV=\(avHasDV) panelHasDV=\(panelHasDV) sysMatchContent=\(sysMatchContent) extSubs=\(externalSubtitles.count)"
                )

                var resolvedExtTracks: [ExternalSubtitleTrack] = []
                for sub in externalSubtitles {
                    let fmtHint = (sub.format?.isEmpty == false) ? sub.format : nil
                    let scheme = sub.url.scheme?.lowercased()
                    if scheme == "smb" {
                        if let localURL = try? await SMBDirectoryClient.downloadToTemporaryFile(smbURL: sub.url) {
                            self.tempSubtitleFiles.append(localURL)
                            resolvedExtTracks.append(
                                ExternalSubtitleTrack(
                                    url: localURL,
                                    name: sub.title,
                                    language: nil,
                                    formatHint: fmtHint
                                )
                            )
                        }
                    } else if (scheme == "http" || scheme == "https"), !headers.isEmpty {
                        if let localURL = await Self.downloadAuthorizedSubtitle(url: sub.url, headers: headers, formatHint: fmtHint) {
                            self.tempSubtitleFiles.append(localURL)
                            resolvedExtTracks.append(
                                ExternalSubtitleTrack(
                                    url: localURL,
                                    name: sub.title,
                                    language: nil,
                                    formatHint: fmtHint
                                )
                            )
                        } else {
                            resolvedExtTracks.append(
                                ExternalSubtitleTrack(
                                    url: sub.url,
                                    name: sub.title,
                                    language: nil,
                                    httpHeaders: headers,
                                    formatHint: fmtHint
                                )
                            )
                        }
                    } else {
                        resolvedExtTracks.append(
                            ExternalSubtitleTrack(
                                url: sub.url,
                                name: sub.title,
                                language: nil,
                                formatHint: fmtHint
                            )
                        )
                    }
                }

                let finalOptions = LoadOptions(
                    httpHeaders: headers,
                    preferDualLayerDolbyVision: resolvedP7 == .dualLayer,
                    dualLayerRoute: .softwareHost,
                    foldsDolbyVisionFEL: resolvedP7 == .curveFold,
                    matchContentEnabled: sysMatchContent,
                    panelIsInHDRMode: dvPanelMode == .forceEnabled,
                    panelPresentsDolbyVision: panelHasDV,
                    audioBridgeMode: .surroundCompat,
                    objectAudioRendering: resolvedSpatial.objectAudioRendering,
                    rendersDTSXObjectAudio: resolvedSpatial != .off,
                    externalSubtitles: resolvedExtTracks,
                    autoplay: autoplay
                )

                Self.emitDiag(
                    "loadOptions preferDualLayer=\(finalOptions.preferDualLayerDolbyVision) foldsFEL=\(finalOptions.foldsDolbyVisionFEL) matchContent=\(finalOptions.matchContentEnabled) panelInHDR=\(finalOptions.panelIsInHDRMode) panelPresentsDV=\(finalOptions.panelPresentsDolbyVision) audioBridge=\(finalOptions.audioBridgeMode) objectAudio=\(String(describing: finalOptions.objectAudioRendering)) rendersDTSX=\(finalOptions.rendersDTSXObjectAudio) extSubs=\(finalOptions.externalSubtitles.count)"
                )

                let startPos: Double? = startAt > 1 ? startAt : nil
                if url.scheme?.lowercased() == "smb" {
                    let parsed = try SMBURL.parse(url.absoluteString)
                    let conn = try await SMBConnection.connect(
                        server: parsed.server,
                        share: parsed.share,
                        path: parsed.path,
                        user: parsed.user,
                        password: parsed.password
                    )
                    let ext = url.pathExtension.lowercased()
                    let isDisc = ["iso", "img", "udf"].contains(ext)
                    let reader = SMBIOReader(source: conn, ownsSource: true, discImageProbeEnabled: isDisc)
                    _ = try await ae.load(
                        source: .custom(reader, formatHint: nil),
                        startPosition: startPos,
                        options: finalOptions
                    )
                } else {
                    _ = try await ae.load(url: url, startPosition: startPos, options: finalOptions)
                }
                guard !Task.isCancelled, self.sessionActive else { return }
                if abs(self.desiredRate - 1.0) > 0.001 {
                    ae.setRate(self.desiredRate)
                    self.onRateChanged?(self.desiredRate)
                }
                if abs(self.pendingSubtitleDelay) > 0.001 {
                    ae.setSoftwareSubtitleDelay(self.pendingSubtitleDelay)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.sessionActive else { return }
                self.onError?(error.localizedDescription)
            }
        }
    }

    func play() {
        engine?.play()
    }

    func pause() {
        engine?.pause()
    }

    func togglePlay() {
        engine?.togglePlayPause()
    }

    func seek(to seconds: Double, precise: Bool = false) {
        guard let ae = engine, sessionActive else { return }
        Task { @MainActor in
            await ae.seek(to: max(0, seconds), exact: precise)
        }
    }

    func setRate(_ rate: Float) {
        let clamped = min(max(rate, 0.5), 2.0)
        desiredRate = clamped
        guard let ae = engine, sessionActive else { return }
        ae.setRate(clamped)
        onRateChanged?(clamped)
    }

    func selectAudioTrack(id: Int) {
        selectedAudioId = id
        engine?.selectAudioTrack(index: id)
        emitTracks()
    }

    func selectSubtitleTrack(id: Int?) {
        selectedSubtitleId = id
        if let id {
            engine?.selectSubtitleTrack(index: id)
        } else {
            engine?.clearSubtitle()
        }
        emitTracks()
    }

    func addExternalSubtitle(url: URL, title: String? = nil, formatHint: String? = nil, select: Bool = false) {
        guard let ae = engine, sessionActive else { return }
        let ext = ExternalSubtitleTrack(url: url, name: title, formatHint: formatHint)
        let info = ae.addExternalSubtitleTrack(ext)
        if select {
            selectSubtitleTrack(id: info.id)
        }
    }

    func setSubtitleDelay(_ delaySeconds: Double) {
        pendingSubtitleDelay = delaySeconds
        guard let ae = engine, sessionActive else { return }
        ae.maximumSubtitleAdvanceSeconds = delaySeconds < 0 ? max(5, -delaySeconds + 5) : 0
        ae.setSoftwareSubtitleDelay(delaySeconds)
        refreshActiveSubtitles(force: true)
    }

    /// 设置页/播放器内改变 P7、空间音频或面板声明策略后，自动以当前时间与选轨无缝重载。
    func refreshPlaybackSettingsIfNeeded() {
        settingsReloadTask?.cancel()
        settingsReloadTask = nil
        reloadPlaybackIfSettingsChanged()
    }

    private var currentPreferenceSettings: AetherPlaybackSettings {
        AetherPlaybackSettings(
            p7Mode: PreferenceStorage.dolbyVisionP7Mode,
            spatialLayout: PreferenceStorage.spatialAudioLayout,
            panelMode: PreferenceStorage.dolbyVisionPanelMode
        )
    }

    private func scheduleSettingsReloadIfNeeded() {
        guard sessionActive, let appliedSettings, currentPreferenceSettings != appliedSettings else { return }
        settingsReloadTask?.cancel()
        settingsReloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            self?.reloadPlaybackIfSettingsChanged()
        }
    }

    private func reloadPlaybackIfSettingsChanged() {
        guard sessionActive, let request = lastLoadRequest, let appliedSettings else { return }
        let next = currentPreferenceSettings
        guard next != appliedSettings else { return }

        let autoplay: Bool
        switch engine?.state {
        case .playing, .loading, .seeking: autoplay = true
        default: autoplay = false
        }
        let restore = PendingTrackRestore(audioId: selectedAudioId, subtitleId: selectedSubtitleId)
        let resumeAt = max(0, lastPlaybackTime)
        Self.emitDiag(
            "settingsReload p7=\(next.p7Mode.rawValue)->\(next.p7Mode.resolved(isLegacyA10X: DeviceHardware.isLegacyA10XAppleTV).rawValue) spatial=\(next.spatialLayout.rawValue)->\(next.spatialLayout.resolved(isLegacyA10X: DeviceHardware.isLegacyA10XAppleTV).rawValue) panel=\(next.panelMode.rawValue) startAt=\(String(format: "%.2f", resumeAt)) audio=\(restore.audioId.map(String.init) ?? "nil") sub=\(restore.subtitleId.map(String.init) ?? "nil") autoplay=\(autoplay)"
        )
        prepareInternal(url: request.url, headers: request.headers, startAt: resumeAt,
                        autoplay: autoplay, rate: desiredRate, dvP7Mode: next.p7Mode,
                        spatialLayout: next.spatialLayout, externalSubtitles: request.externalSubtitles,
                        restore: restore)
    }

    func stop() {
        settingsReloadTask?.cancel()
        settingsReloadTask = nil
        loadTask?.cancel()
        loadTask = nil
        sessionActive = false
        allSubtitleCues = []
        currentSourceTime = 0
        lastLoggedSubSummary = ""
        subtitleCues = []
        knownAudioTracks = []
        knownSubtitleTracks = []
        selectedAudioId = nil
        selectedSubtitleId = nil
        currentVideoFormat = .sdr
        currentSourceVideoFormat = .sdr
        currentSourceDVProfile = nil
        currentDolbyVisionConversion = nil
        currentDolbyVisionFoldState = nil
        currentVideoRoute = .none
        currentAudioDelivery = .none
        isAwaitingDisplaySwitch = false
        lastLoadRequest = nil
        appliedSettings = nil
        pendingTrackRestore = nil
        cleanupTempSubtitles()
        engine?.stop()
    }

    private func refreshActiveSubtitles(force: Bool) {
        let active = allSubtitleCues.filter {
            SubtitleOverlayLayout.isCueActive(
                startTime: $0.startTime,
                endTime: $0.endTime,
                at: currentSourceTime,
                delaySeconds: pendingSubtitleDelay
            )
        }
        if force || active.map(\.id) != subtitleCues.map(\.id) {
            subtitleCues = active
        }
    }

    private func emitTracks() {
        let audioItems: [EngineTrackItem] = knownAudioTracks.map { t in
            let titleParts = [t.name, t.isAtmos ? "Atmos" : nil, t.isDTSX ? "DTS:X" : nil].compactMap { $0 }
            let joined = titleParts.joined(separator: " · ")
            return EngineTrackItem(
                id: t.id,
                title: joined.isEmpty ? t.name : joined,
                language: t.language,
                codec: t.codec,
                channels: t.channels > 0 ? t.channels : nil,
                isDefault: t.isDefault,
                isExternal: t.isExternal,
                isSelected: t.id == selectedAudioId
            )
        }
        let subItems: [EngineTrackItem] = knownSubtitleTracks.map { t in
            EngineTrackItem(
                id: t.id,
                title: t.name,
                language: t.language,
                codec: t.codec,
                channels: nil,
                isDefault: t.isDefault,
                isExternal: t.isExternal,
                isSelected: t.id == selectedSubtitleId
            )
        }
        let subSummary = "sel=\(selectedSubtitleId.map(String.init) ?? "nil") list=[\(subItems.map { "\($0.id):\($0.codec ?? "-"):\($0.isExternal):\($0.title)" }.joined(separator: ","))]"
        if subSummary != lastLoggedSubSummary {
            lastLoggedSubSummary = subSummary
            Self.emitDiag("subTracks \(subSummary)")
        }
        onTracksChanged?(audioItems, subItems, selectedAudioId, selectedSubtitleId)
    }

    private func emitVideoRangeBadge() {
        guard sessionActive else { return }
        if AetherBadgeFormatter.isDualLayerSoftwareEDRInactive(
            p7Mode: activeDolbyVisionP7Mode,
            sourceIsDolbyVision: currentSourceVideoFormat == .dolbyVision,
            sourceDVProfile: currentSourceDVProfile,
            conversionToProfile81: currentDolbyVisionConversion == .profile7ToProfile81,
            isSoftwareRoute: currentVideoRoute == .software,
            isSDRVideoFormat: currentVideoFormat == .sdr
        ) {
            onVideoRangeChanged?(L10n.t("DV 容器 (EDR 未激活)", "DV Container (EDR Inactive)"))
            return
        }
        if currentVideoFormat != .sdr {
            onVideoRangeChanged?(Self.formatLabel(currentVideoFormat))
            return
        }
        if currentSourceVideoFormat != .sdr {
            let srcLabel = Self.shortSourceFormatLabel(currentSourceVideoFormat)
            if isAwaitingDisplaySwitch {
                onVideoRangeChanged?(L10n.t("\(srcLabel) 握手中…", "\(srcLabel) Switching…"))
            } else {
                onVideoRangeChanged?(L10n.t("片源 \(srcLabel) · 输出 SDR", "Source \(srcLabel) · SDR Out"))
            }
            return
        }
        onVideoRangeChanged?("SDR")
    }

    private func emitAetherBadge() {
        guard sessionActive else { return }
        let suffix = AetherBadgeFormatter.suffix(
            p7Mode: activeDolbyVisionP7Mode,
            sourceIsDolbyVision: currentSourceVideoFormat == .dolbyVision,
            sourceDVProfile: currentSourceDVProfile,
            conversionToProfile81: currentDolbyVisionConversion == .profile7ToProfile81,
            foldActive: currentDolbyVisionFoldState == .active,
            isSoftwareRoute: currentVideoRoute == .software,
            isLoopbackRoute: currentVideoRoute == .loopback
        )
        onAetherBadgeChanged?(suffix.isEmpty ? "Aether" : "Aether · \(suffix)")
    }

    private func diagLogState(_ trigger: String) {
        Self.emitDiag(
            "\(trigger) videoFormat=\(currentVideoFormat) sourceVideoFormat=\(currentSourceVideoFormat) srcDVProfile=\(currentSourceDVProfile.map(String.init) ?? "nil") srcCodec=\(engine?.sourceVideoCodecName ?? "nil") dvConv=\(String(describing: currentDolbyVisionConversion)) route=\(currentVideoRoute.rawValue) audio=\(currentAudioDelivery.rawValue) p7=\(activeDolbyVisionP7Mode.rawValue) fold=\(String(describing: currentDolbyVisionFoldState)) awaiting=\(isAwaitingDisplaySwitch)"
        )
    }

    private static func emitDiag(_ message: String) {
        emitDiagSync(message)
    }

    nonisolated static func emitDiagSync(_ message: String) {
        diagLog.notice("[FP-Diag] \(message, privacy: .public)")
        let line = "[FP-Diag] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if ProcessInfo.processInfo.environment["FP_DIAG_STDOUT"] == "1" {
            try? FileHandle.standardOutput.write(contentsOf: data)
        } else {
            try? FileHandle.standardError.write(contentsOf: data)
        }
    }

    private func cleanupTempSubtitles() {
        for url in tempSubtitleFiles {
            try? FileManager.default.removeItem(at: url)
        }
        tempSubtitleFiles.removeAll()
    }

    private static func downloadAuthorizedSubtitle(url: URL, headers: [String: String], formatHint: String?) async -> URL? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse {
                emitDiag("extSub HTTP \(http.statusCode) for \(url.lastPathComponent) bytes=\(data.count)")
                if !(200...299).contains(http.statusCode) { return nil }
            }
            guard !data.isEmpty else { return nil }
            let ext = (formatHint?.isEmpty == false ? formatHint! : url.pathExtension).lowercased()
            let cleanExt = ext.isEmpty ? "srt" : ext
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("freedom-player-subs", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let localURL = dir.appendingPathComponent("\(UUID().uuidString).\(cleanExt)")
            try data.write(to: localURL)
            emitDiag("extSub cached \(localURL.lastPathComponent) bytes=\(data.count)")
            return localURL
        } catch {
            emitDiag("extSub download failed: \(error.localizedDescription)")
            return nil
        }
    }

    #if os(tvOS)
    private static func foregroundKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        return activeScene?.windows.first(where: { $0.isKeyWindow }) ?? activeScene?.windows.first
    }
    #endif

    private static func formatLabel(_ format: VideoFormat) -> String {
        switch format {
        case .dolbyVision: return "Dolby Vision"
        case .hdr10Plus: return "HDR10+"
        case .hdr10: return "HDR10"
        case .hlg: return "HLG"
        case .sdr: return "SDR"
        }
    }

    private static func shortSourceFormatLabel(_ format: VideoFormat) -> String {
        switch format {
        case .dolbyVision: return "DV"
        case .hdr10Plus: return "HDR10+"
        case .hdr10: return "HDR10"
        case .hlg: return "HLG"
        case .sdr: return "SDR"
        }
    }

    private func EngineLogError(_ message: String) {
        Self.emitDiag("ERROR \(message)")
    }
}

private extension SpatialAudioLayoutPreference {
    var objectAudioRendering: ObjectAudioRendering {
        switch self {
        case .auto: return .render(.l714)
        case .off: return .off
        case .layout512: return .render(.l512)
        case .layout514: return .render(.l514)
        case .layout712: return .render(.l712)
        case .layout714: return .render(.l714)
        }
    }
}

/// SwiftUI 视频渲染视图：挂载 `AetherPlayerSurface`
struct AetherVideoSurfaceView: View {
    @ObservedObject var controller: AetherPlaybackController

    var body: some View {
        if let engine = controller.engine {
            AetherPlayerSurface(engine: engine)
        } else {
            Color.black
        }
    }
}

/// AetherEngine 字幕叠层渲染器：
/// - 基于实际视频宽高计算 Aspect-Fit `videoRect` 坐标映射
/// - 无坐标文本按 ASS 9 宫格对齐分组进入 `VStack` 自然堆叠，消除 `ZStack` 同位叠字
/// - 带 `placement.position` 定位字幕依据 9 宫格锚点归位、自适应缩放字号、水平重叠时自上而下垂直推挤
struct AetherSubtitleOverlayView: View {
    @ObservedObject var controller: AetherPlaybackController
    let style: SubtitleStyle

    var body: some View {
        GeometryReader { geo in
            let vr = SubtitleOverlayLayout.aspectFitRect(
                videoWidth: controller.rawVideoWidth,
                videoHeight: controller.rawVideoHeight,
                pixelAspectRatio: controller.rawVideoPixelAspectRatio,
                containerWidth: Double(geo.size.width),
                containerHeight: Double(geo.size.height)
            )
            let vrSize = CGSize(width: max(1, vr.width), height: max(1, vr.height))

            let imageCues = controller.subtitleCues.filter {
                if case .image = $0.body { return true }
                return false
            }
            let unpositionedCues = controller.subtitleCues.filter {
                if case .image = $0.body { return false }
                return $0.placement?.position == nil
            }
            let positionedCues = controller.subtitleCues.filter {
                if case .image = $0.body { return false }
                return $0.placement?.position != nil
            }

            // 用纯函数模型先算出无坐标分组字幕的占位框，作为定位特效字幕的障碍物，
            // 避免演职员表 / 特效字幕压到默认底部对话字幕上。
            let unpositionedBaseSize = max(24.0, Double(vrSize.height) * 0.048) * Double(style.fontScale)
            let unpositionedInputs: [SubtitleOverlayLayout.UnpositionedCueInput] = unpositionedCues.map { cue in
                let plain = Self.plainText(of: cue.body)
                let est = Self.estimateTextBoxSize(
                    plain: plain,
                    fontSize: unpositionedBaseSize,
                    containerWidth: Double(vrSize.width),
                    backgroundOpacity: style.backgroundOpacity,
                    maxWidthFactor: 0.86,
                    horizontalPadding: 44.0
                )
                return SubtitleOverlayLayout.UnpositionedCueInput(
                    id: cue.id,
                    alignment: cue.placement?.alignment,
                    estimatedWidth: est.width,
                    estimatedHeight: est.height
                )
            }
            let unpositionedBlocks = SubtitleOverlayLayout.layoutUnpositionedCues(
                unpositionedInputs,
                in: (Double(vrSize.width), Double(vrSize.height)),
                horizontalPadding: 48,
                verticalPadding: 36,
                spacing: 10
            ).map(\.rect)

            let positionedBaseSize = max(20.0, Double(vrSize.height) * 0.032) * Double(style.fontScale)
            let placementInputs: [SubtitleOverlayLayout.PositionedCueInput] = positionedCues.compactMap { cue in
                guard let pos = cue.placement?.position else { return nil }
                let plain = Self.plainText(of: cue.body)
                let estSize = Self.estimateTextBoxSize(plain: plain, fontSize: positionedBaseSize,
                                                       containerWidth: Double(vrSize.width),
                                                       backgroundOpacity: style.backgroundOpacity)
                return SubtitleOverlayLayout.PositionedCueInput(
                    id: cue.id,
                    normalizedX: Double(pos.x),
                    normalizedY: Double(pos.y),
                    alignment: cue.placement?.alignment,
                    estimatedWidth: estSize.width,
                    estimatedHeight: estSize.height
                )
            }
            let solved = SubtitleOverlayLayout.deoverlapPositionedCues(
                placementInputs,
                in: (Double(vrSize.width), Double(vrSize.height)),
                spacing: 6.0,
                edgePadding: 14.0,
                obstacles: unpositionedBlocks
            )
            let placedById = Dictionary(uniqueKeysWithValues: solved.map { ($0.id, $0) })

            ZStack(alignment: .topLeading) {
                // 1. PGS / DVB / DVD 位图字幕层
                ForEach(imageCues) { cue in
                    if case .image(let img) = cue.body {
                        let w = max(1, img.position.width * vrSize.width)
                        let h = max(1, img.position.height * vrSize.height)
                        let cx = (img.position.minX + img.position.width / 2) * vrSize.width
                        let cy = (img.position.minY + img.position.height / 2) * vrSize.height
                        Image(decorative: img.cgImage, scale: 1.0)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: w, height: h)
                            .position(x: cx, y: cy)
                    }
                }

                // 2. 无坐标文本字幕层：按 ASS 对齐宫格分组 VStack 堆叠
                let grouped = Dictionary(grouping: unpositionedCues) { cue -> Int in
                    let code = cue.placement?.alignment ?? 2
                    return (1...9).contains(code) ? code : 2
                }
                ForEach(grouped.keys.sorted(), id: \.self) { alignCode in
                    let cuesInGroup = grouped[alignCode] ?? []
                    let anchors = SubtitleOverlayLayout.anchors(for: alignCode)
                    VStack(alignment: horizontalAlignment(anchors.horizontal), spacing: 10) {
                        ForEach(cuesInGroup) { cue in
                            unpositionedCueView(cue, alignment: textAlignment(anchors.horizontal), videoSize: vrSize)
                        }
                    }
                    .padding(.horizontal, 48)
                    .padding(.vertical, 36)
                    .frame(width: vrSize.width, height: vrSize.height, alignment: swiftUIAlignment(for: alignCode))
                }

                // 3. 带坐标 ASS 特效/演职员表字幕层：锚点归位 + 碰撞推挤
                ForEach(positionedCues) { cue in
                    if let placed = placedById[cue.id] {
                        positionedCueView(cue, placed: placed, baseFontSize: positionedBaseSize, videoSize: vrSize)
                    }
                }
            }
            .frame(width: vrSize.width, height: vrSize.height, alignment: .topLeading)
            .offset(x: CGFloat(vr.x), y: CGFloat(vr.y))
            .onAppear {
                AetherSubtitleOverlayView.logSubtitleLayout(placed: solved, unpositioned: unpositionedBlocks,
                                                           videoRect: vr)
            }
            .onChange(of: solved) { _, newValue in
                AetherSubtitleOverlayView.logSubtitleLayout(placed: newValue, unpositioned: unpositionedBlocks,
                                                           videoRect: vr)
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func unpositionedCueView(_ cue: AESubtitleCue, alignment: TextAlignment, videoSize: CGSize) -> some View {
        let baseFontSize = max(24.0, videoSize.height * 0.048) * CGFloat(style.fontScale)
        composedText(cue.body, baseFontSize: baseFontSize, videoHeight: videoSize.height)
            .foregroundStyle(.white)
            .multilineTextAlignment(alignment)
            .shadow(color: .black.opacity(0.95), radius: 3, x: 0, y: 2)
            .shadow(color: .black.opacity(0.85), radius: 8, x: 0, y: 0)
            .padding(.horizontal, 22)
            .padding(.vertical, style.backgroundOpacity > 0.01 ? 10 : 2)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black.opacity(style.backgroundOpacity))
            )
            .frame(maxWidth: videoSize.width * 0.86, alignment: frameHorizontalAlignment(alignment))
    }

    @ViewBuilder
    private func positionedCueView(_ cue: AESubtitleCue,
                                   placed: SubtitleOverlayLayout.PositionedCuePlacement,
                                   baseFontSize: Double,
                                   videoSize: CGSize) -> some View {
        let tAlign = textAlignment(placed.horizontal)
        let fAlign = frameHorizontalAlignment(tAlign)
        let content = composedText(cue.body, baseFontSize: CGFloat(baseFontSize), videoHeight: videoSize.height)
            .foregroundStyle(.white)
            .multilineTextAlignment(tAlign)
            .shadow(color: .black.opacity(0.95), radius: 2, x: 0, y: 1.5)
            .shadow(color: .black.opacity(0.85), radius: 6, x: 0, y: 0)
            .padding(.horizontal, 10)
            .padding(.vertical, style.backgroundOpacity > 0.01 ? 4 : 1)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(style.backgroundOpacity))
            )

        let anchorX = CGFloat(placed.anchorX)
        let topY = CGFloat(placed.rect.minY)
        switch placed.horizontal {
        case .leading:
            content
                .frame(maxWidth: max(CGFloat(120), videoSize.width - anchorX - 14), alignment: fAlign)
                .offset(x: anchorX, y: topY)
        case .trailing:
            content
                .frame(width: max(CGFloat(120), anchorX - 14), alignment: fAlign)
                .offset(x: 14, y: topY)
        case .center:
            let halfSpan = max(CGFloat(80), min(anchorX, videoSize.width - anchorX) - 14)
            content
                .frame(width: halfSpan * 2, alignment: .center)
                .offset(x: anchorX - halfSpan, y: topY)
        }
    }

    private func composedText(_ body: AESubtitleCue.Body, baseFontSize: CGFloat, videoHeight: CGFloat) -> Text {
        switch body {
        case .image:
            return Text("")
        case .text(let s):
            return Text(s).font(.system(size: baseFontSize, weight: .semibold))
        case .richText(let runs):
            return runs.reduce(Text("")) { acc, run in
                let runSize = Self.scaledRunFontSize(run.fontSize, baseFontSize: baseFontSize, videoHeight: videoHeight, fontScale: CGFloat(style.fontScale))
                var t = Text(run.text).font(.system(size: runSize, weight: run.isBold ? .bold : .semibold))
                if let c = run.color {
                    t = t.foregroundColor(Color(red: Double(c.r) / 255.0,
                                                green: Double(c.g) / 255.0,
                                                blue: Double(c.b) / 255.0))
                }
                if run.isItalic { t = t.italic() }
                if run.isUnderlined { t = t.underline() }
                if run.isStruckThrough { t = t.strikethrough() }
                return acc + t
            }
        }
    }

    private static func scaledRunFontSize(_ rawSize: Int?, baseFontSize: CGFloat, videoHeight: CGFloat, fontScale: CGFloat) -> CGFloat {
        guard let rawSize, rawSize > 0 else { return baseFontSize }
        let candidate: CGFloat
        if rawSize <= 36 {
            candidate = baseFontSize * (CGFloat(rawSize) / 20.0)
        } else {
            candidate = CGFloat(rawSize) * (max(videoHeight, 540) / 1080.0) * fontScale
        }
        return min(max(candidate, baseFontSize * 0.65), baseFontSize * 1.45)
    }

    private static func plainText(of body: AESubtitleCue.Body) -> String {
        switch body {
        case .image: return ""
        case .text(let s): return s
        case .richText(let runs): return runs.map(\.text).joined()
        }
    }

    private static func estimateTextBoxSize(plain: String, fontSize: Double, containerWidth: Double,
                                            backgroundOpacity: Double,
                                            maxWidthFactor: Double = 0.72,
                                            horizontalPadding: Double = 20.0) -> (width: Double, height: Double) {
        let lines = plain.split(separator: "\n", omittingEmptySubsequences: false)
        let maxW = max(120, containerWidth * maxWidthFactor)
        var totalLines = 0
        var widest = 60.0
        for line in lines {
            // 中文字形宽度接近字号；按 0.95 取保守宽度，另加背景与内边距。
            let lineW = Double(max(1, line.count)) * fontSize * 0.95 + horizontalPadding
            let wrapped = max(1, Int(ceil(lineW / maxW)))
            totalLines += wrapped
            widest = max(widest, min(maxW, lineW))
        }
        let h = Double(max(1, totalLines)) * fontSize * 1.3 + (backgroundOpacity > 0.01 ? 10.0 : 4.0)
        return (widest, h)
    }

    /// 将当前定位字幕框写入统一诊断通道，便于联调时和截图逐框对比。
    nonisolated static func logSubtitleLayout(placed: [SubtitleOverlayLayout.PositionedCuePlacement],
                                              unpositioned: [SubtitleOverlayRect],
                                              videoRect: SubtitleOverlayRect) {
        guard ProcessInfo.processInfo.environment["FP_DIAG_STDOUT"] == "1" else { return }
        let boxes = placed.map { item -> String in
            let r = item.rect
            return "\(item.id):(\(Int(r.x)),\(Int(r.y)),\(Int(r.width)),\(Int(r.height)))"
        }.joined(separator: " ")
        let blocks = unpositioned.enumerated().map { idx, r in
            "g\(idx):(\(Int(r.x)),\(Int(r.y)),\(Int(r.width)),\(Int(r.height)))"
        }.joined(separator: " ")
        AetherPlaybackController.emitDiagSync("subtitleLayout videoRect=(\(Int(videoRect.x)),\(Int(videoRect.y)),\(Int(videoRect.width)),\(Int(videoRect.height))) groups=[\(blocks)] positioned=[\(boxes)]")
    }

    private func horizontalAlignment(_ anchor: SubtitleAnchorHorizontal) -> HorizontalAlignment {
        switch anchor {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func textAlignment(_ anchor: SubtitleAnchorHorizontal) -> TextAlignment {
        switch anchor {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func frameHorizontalAlignment(_ align: TextAlignment) -> Alignment {
        switch align {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func swiftUIAlignment(for numpad: Int?) -> Alignment {
        switch numpad {
        case 1: return .bottomLeading
        case 2: return .bottom
        case 3: return .bottomTrailing
        case 4: return .leading
        case 5: return .center
        case 6: return .trailing
        case 7: return .topLeading
        case 8: return .top
        case 9: return .topTrailing
        default: return .bottom
        }
    }
}

#else

/// Linux / macOS Package 测试占位实现（保持纯 Foundation 目标可编译）
@MainActor
final class AetherPlaybackController: ObservableObject {
    static var isAvailable: Bool { false }
    static var builtInCapabilitiesSummary: String { "" }

    @Published var currentVideoFormatLabel: String = ""
    @Published var activeDolbyVisionP7Mode: DolbyVisionP7Mode = .auto

    var onTimeUpdate: ((Double) -> Void)?
    var onBufferedUpdate: ((Double) -> Void)?
    var onDurationUpdate: ((Double) -> Void)?
    var onPlayingChanged: ((Bool) -> Void)?
    var onBufferingChanged: ((Bool) -> Void)?
    var onRateChanged: ((Float) -> Void)?
    var onTracksChanged: (([EngineTrackItem], [EngineTrackItem], Int?, Int?) -> Void)?
    var onVideoRangeChanged: ((String) -> Void)?
    var onAetherBadgeChanged: ((String) -> Void)?
    var onError: ((String) -> Void)?
    var onEOF: (() -> Void)?

    func prepare(url: URL,
                 headers: [String: String] = [:],
                 startAt: Double = 0,
                 autoplay: Bool = true,
                 rate: Float = 1.0,
                 dvP7Mode: DolbyVisionP7Mode,
                 spatialLayout: SpatialAudioLayoutPreference,
                 externalSubtitles: [DirectSubtitleFile] = []) {}
    func play() {}
    func pause() {}
    func togglePlay() {}
    func seek(to seconds: Double, precise: Bool = false) {}
    func setRate(_ rate: Float) {}
    func selectAudioTrack(id: Int) {}
    func selectSubtitleTrack(id: Int?) {}
    func addExternalSubtitle(url: URL, title: String? = nil, formatHint: String? = nil, select: Bool = false) {}
    func setSubtitleDelay(_ delaySeconds: Double) {}
    func stop() {}
}

struct AetherVideoSurfaceView: View {
    @ObservedObject var controller: AetherPlaybackController
    var body: some View { Color.black }
}

struct AetherSubtitleOverlayView: View {
    @ObservedObject var controller: AetherPlaybackController
    let style: SubtitleStyle
    var body: some View { EmptyView() }
}

#endif
