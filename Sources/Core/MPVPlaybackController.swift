import Foundation

#if canImport(Libmpv) && canImport(UIKit)
import Libmpv
import UIKit

/// libmpv 播放控制器：封装 Metal(MoltenVK) 渲染管线、事件轮询、轨道发现与字幕控制
@MainActor
final class MPVPlaybackController {

    static let isAvailable = true

    var onTimeUpdate: ((Double) -> Void)?
    var onBufferedUpdate: ((Double) -> Void)?
    var onDurationUpdate: ((Double) -> Void)?
    var onPlayingChanged: ((Bool) -> Void)?
    var onBufferingChanged: ((Bool) -> Void)?
    var onRateChanged: ((Float) -> Void)?
    var onTracksChanged: (([EngineTrackItem], [EngineTrackItem], Int?, Int?) -> Void)?
    var onVideoRangeChanged: ((String) -> Void)?
    var onError: ((String?) -> Void)?
    var onEOF: (() -> Void)?

    private struct PendingLoad {
        let url: URL
        let headers: [String: String]
        let startAt: Double
        let autoplay: Bool
        let hardwareDecode: Bool
        let hdrPassthrough: Bool
    }

    private struct RawTrack: Decodable {
        let id: Int
        let type: String
        let title: String?
        let lang: String?
        let codec: String?
        let `default`: Bool?
        let external: Bool?
        let selected: Bool?
        let demuxChannelCount: Int?

        enum CodingKeys: String, CodingKey {
            case id, type, title, lang, codec, `default`, external, selected
            case demuxChannelCount = "demux-channel-count"
        }
    }

    private let mpvQueue = DispatchQueue(label: "com.tvplayer.mpv", qos: .userInitiated)
    private nonisolated(unsafe) var mpv: OpaquePointer?
    private weak var attachedLayer: MPVMetalLayer?
    private var layerKeepAlive: MPVMetalLayer?
    private var pendingLoad: PendingLoad?
    private nonisolated(unsafe) var pendingExternalSubtitles: [(url: URL, select: Bool)] = []
    private var isInitialized = false
    private var currentHeaders: [String: String] = [:]
    private var observersInstalled = false
    private var activeHardwareDecode = true
    private var activeHDRPassthrough = true

    private var desiredRate: Float = 1.0
    private var cachedPrimaries: String = ""
    private var cachedGamma: String = ""
    private var cachedSigPeak: Double = 0
    private var didEmitEOFForCurrentItem = false

    init() {
        installLifecycleObservers()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func installLifecycleObservers() {
        guard !observersInstalled else { return }
        observersInstalled = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
    }

    @objc private func handleDidEnterBackground() {
        pause()
        mpvQueue.async { [weak self] in
            guard let mpv = self?.mpv else { return }
            mpv_set_property_string(mpv, "vid", "no")
        }
    }

    @objc private func handleWillEnterForeground() {
        mpvQueue.async { [weak self] in
            guard let mpv = self?.mpv else { return }
            mpv_set_property_string(mpv, "vid", "auto")
        }
    }

    private func layerWidValue(_ layer: MPVMetalLayer) -> Int64 {
        Int64(bitPattern: UInt64(UInt(bitPattern: Unmanaged.passUnretained(layer).toOpaque())))
    }

    func attachLayer(_ layer: MPVMetalLayer) {
        attachedLayer = layer
        layerKeepAlive = layer
        let widValue = layerWidValue(layer)
        if !isInitialized {
            initializeMPV(with: layer)
        } else {
            mpvQueue.async { [weak self] in
                guard let mpv = self?.mpv else { return }
                var wid = widValue
                mpv_set_option(mpv, "wid", MPV_FORMAT_INT64, &wid)
            }
        }
        if let pending = pendingLoad {
            pendingLoad = nil
            executeLoad(pending)
        }
    }

    private func initializeMPV(with layer: MPVMetalLayer) {
        guard !isInitialized else { return }
        let hwdec = pendingLoad?.hardwareDecode ?? PreferenceStorage.mpvHardwareDecode
        let hdr = pendingLoad?.hdrPassthrough ?? PreferenceStorage.mpvHDRPassthrough
        activeHardwareDecode = hwdec
        activeHDRPassthrough = hdr

        guard let ctx = mpv_create() else {
            onError?(L10n.t("无法创建 MPV 播放内核上下文", "Failed to create MPV context"))
            return
        }

        #if DEBUG
        mpv_request_log_messages(ctx, "warn")
        #else
        mpv_request_log_messages(ctx, "error")
        #endif

        var widCopy = layerWidValue(layer)
        mpv_set_option(ctx, "wid", MPV_FORMAT_INT64, &widCopy)

        setOption(ctx, "vo", "gpu-next")
        setOption(ctx, "gpu-api", "vulkan")
        setOption(ctx, "gpu-context", "moltenvk")
        setOption(ctx, "hwdec", hwdec ? "videotoolbox" : "no")
        setOption(ctx, "target-colorspace-hint", hdr ? "yes" : "no")
        setOption(ctx, "video-rotate", "no")
        setOption(ctx, "audio-channels", "auto-safe")
        setOption(ctx, "keep-open", "yes")
        setOption(ctx, "cache", "yes")
        setOption(ctx, "demuxer-max-bytes", "80MiB")
        setOption(ctx, "demuxer-max-back-bytes", "25MiB")
        setOption(ctx, "subs-match-os-language", "yes")
        setOption(ctx, "subs-fallback", "yes")
        setOption(ctx, "sub-auto", "fuzzy")
        setOption(ctx, "embeddedfonts", "yes")
        setOption(ctx, "sub-ass-override", "no")
        setOption(ctx, "network-timeout", "20")
        setOption(ctx, "user-agent", "FreedomPlayer/1.0 (tvOS; mpv)")

        let status = mpv_initialize(ctx)
        if status < 0 {
            let msg = String(cString: mpv_error_string(status))
            mpv_terminate_destroy(ctx)
            onError?(L10n.t("MPV 初始化失败：\(msg)", "MPV initialization failed: \(msg)"))
            return
        }

        self.mpv = ctx
        self.isInitialized = true

        mpv_observe_property(ctx, 0, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(ctx, 0, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(ctx, 0, "demuxer-cache-time", MPV_FORMAT_DOUBLE)
        mpv_observe_property(ctx, 0, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(ctx, 0, "paused-for-cache", MPV_FORMAT_FLAG)
        mpv_observe_property(ctx, 0, "eof-reached", MPV_FORMAT_FLAG)
        mpv_observe_property(ctx, 0, "speed", MPV_FORMAT_DOUBLE)
        mpv_observe_property(ctx, 0, "track-list", MPV_FORMAT_STRING)
        mpv_observe_property(ctx, 0, "video-params/primaries", MPV_FORMAT_STRING)
        mpv_observe_property(ctx, 0, "video-params/gamma", MPV_FORMAT_STRING)
        mpv_observe_property(ctx, 0, "video-params/sig-peak", MPV_FORMAT_DOUBLE)

        let rawSelf = Unmanaged.passUnretained(self).toOpaque()
        mpv_set_wakeup_callback(ctx, { ctxPtr in
            guard let ctxPtr else { return }
            let controller = Unmanaged<MPVPlaybackController>.fromOpaque(ctxPtr).takeUnretainedValue()
            controller.scheduleEventDrain()
        }, rawSelf)
    }

    func prepare(url: URL,
                 headers: [String: String] = [:],
                 startAt: Double = 0,
                 autoplay: Bool = true,
                 rate: Float = 1.0,
                 hardwareDecode: Bool = PreferenceStorage.mpvHardwareDecode,
                 hdrPassthrough: Bool = PreferenceStorage.mpvHDRPassthrough) {
        desiredRate = min(max(rate, 0.5), 2.0)
        didEmitEOFForCurrentItem = false
        cachedPrimaries = ""
        cachedGamma = ""
        cachedSigPeak = 0
        pendingExternalSubtitles.removeAll()
        onError?(nil)

        let req = PendingLoad(
            url: url,
            headers: headers,
            startAt: startAt,
            autoplay: autoplay,
            hardwareDecode: hardwareDecode,
            hdrPassthrough: hdrPassthrough
        )

        if !isInitialized {
            pendingLoad = req
            if let layer = attachedLayer {
                initializeMPV(with: layer)
                if isInitialized {
                    pendingLoad = nil
                    executeLoad(req)
                }
            }
            return
        }
        executeLoad(req)
    }

    private func executeLoad(_ req: PendingLoad) {
        currentHeaders = req.headers
        let headerFields = req.headers.map { "\($0.key): \($0.value)" }
        let startProp = req.startAt > 1 ? String(format: "+%.3f", req.startAt) : "none"
        let hwdecChanged = (activeHardwareDecode != req.hardwareDecode)
        activeHardwareDecode = req.hardwareDecode
        let rateCopy = Double(desiredRate)

        mpvQueue.async { [weak self] in
            guard let self, let mpv = self.mpv else { return }
            if hwdecChanged {
                mpv_set_property_string(mpv, "hwdec", req.hardwareDecode ? "videotoolbox" : "no")
            }
            if !headerFields.isEmpty {
                self.setStringArrayProperty(mpv, name: "http-header-fields", values: headerFields)
            } else {
                self.setStringArrayProperty(mpv, name: "http-header-fields", values: [])
            }

            mpv_set_property_string(mpv, "start", startProp)

            var pauseFlag: Int32 = req.autoplay ? 0 : 1
            mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &pauseFlag)

            var speedVal = rateCopy
            mpv_set_property(mpv, "speed", MPV_FORMAT_DOUBLE, &speedVal)

            self.runCommand(mpv, ["loadfile", req.url.absoluteString, "replace"])
        }
    }

    func play() {
        mpvQueue.async { [weak self] in
            guard let mpv = self?.mpv else { return }
            var flag: Int32 = 0
            mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &flag)
        }
    }

    func pause() {
        mpvQueue.async { [weak self] in
            guard let mpv = self?.mpv else { return }
            var flag: Int32 = 1
            mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &flag)
        }
    }

    func togglePlay() {
        mpvQueue.async { [weak self] in
            guard let mpv = self?.mpv else { return }
            var paused: Int32 = 0
            mpv_get_property(mpv, "pause", MPV_FORMAT_FLAG, &paused)
            var next: Int32 = paused == 0 ? 1 : 0
            mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &next)
        }
    }

    func seek(to seconds: Double, precise: Bool = false) {
        let clamped = max(0, seconds)
        let mode = precise ? "absolute+exact" : "absolute+keyframes"
        mpvQueue.async { [weak self] in
            guard let self, let mpv = self.mpv else { return }
            self.runCommand(mpv, ["seek", String(format: "%.3f", clamped), mode])
        }
    }

    func setRate(_ rate: Float) {
        let clamped = min(max(rate, 0.5), 2.0)
        desiredRate = clamped
        mpvQueue.async { [weak self] in
            guard let mpv = self?.mpv else { return }
            var val = Double(clamped)
            mpv_set_property(mpv, "speed", MPV_FORMAT_DOUBLE, &val)
        }
    }

    func selectAudioTrack(id: Int) {
        mpvQueue.async { [weak self] in
            guard let mpv = self?.mpv else { return }
            var val = Int64(id)
            mpv_set_property(mpv, "aid", MPV_FORMAT_INT64, &val)
        }
    }

    func selectSubtitleTrack(id: Int?) {
        mpvQueue.async { [weak self] in
            guard let mpv = self?.mpv else { return }
            if let id {
                var val = Int64(id)
                mpv_set_property(mpv, "sid", MPV_FORMAT_INT64, &val)
            } else {
                mpv_set_property_string(mpv, "sid", "no")
            }
        }
    }

    func addExternalSubtitle(url: URL, select: Bool = false) {
        if !isInitialized {
            pendingExternalSubtitles.append((url, select))
            return
        }
        let flag = select ? "select" : "auto"
        mpvQueue.async { [weak self] in
            guard let self, let mpv = self.mpv else { return }
            self.runCommand(mpv, ["sub-add", url.absoluteString, flag])
        }
    }

    func applySubtitleStyle(scale: Double, backgroundOpacity: Double) {
        let s = min(max(scale, 0.5), 2.5)
        let bg = min(max(backgroundOpacity, 0.0), 0.95)
        mpvQueue.async { [weak self] in
            guard let mpv = self?.mpv else { return }
            var scaleVal = s
            mpv_set_property(mpv, "sub-scale", MPV_FORMAT_DOUBLE, &scaleVal)
            let bgColor = String(format: "0.0/0.0/0.0/%.2f", bg)
            mpv_set_property_string(mpv, "sub-back-color", bgColor)
        }
    }

    func setSubtitleDelay(_ delaySeconds: Double) {
        mpvQueue.async { [weak self] in
            guard let mpv = self?.mpv else { return }
            var d = delaySeconds
            mpv_set_property(mpv, "sub-delay", MPV_FORMAT_DOUBLE, &d)
        }
    }

    func setSubtitleCodepage(_ codepage: String) {
        mpvQueue.async { [weak self] in
            guard let self, let mpv = self.mpv else { return }
            mpv_set_property_string(mpv, "sub-codepage", codepage)
            self.runCommand(mpv, ["sub-reload"])
        }
    }

    func stop() {
        pendingLoad = nil
        pendingExternalSubtitles.removeAll()
        mpvQueue.async { [weak self] in
            guard let self, let mpv = self.mpv else { return }
            self.runCommand(mpv, ["stop"])
        }
    }

    func shutdown() {
        pendingLoad = nil
        pendingExternalSubtitles.removeAll()
        mpvQueue.async { [weak self] in
            guard let self, let mpv = self.mpv else { return }
            mpv_set_wakeup_callback(mpv, nil, nil)
            mpv_terminate_destroy(mpv)
            self.mpv = nil
            DispatchQueue.main.async {
                self.isInitialized = false
                self.layerKeepAlive = nil
            }
        }
    }

    // MARK: - Event Polling

    nonisolated private func scheduleEventDrain() {
        mpvQueue.async { [weak self] in
            self?.drainEventsOnQueue()
        }
    }

    nonisolated private func drainEventsOnQueue() {
        while let mpv = self.mpv {
            guard let event = mpv_wait_event(mpv, 0) else { break }
            let eid = event.pointee.event_id
            if eid == MPV_EVENT_NONE { break }

            switch eid {
            case MPV_EVENT_FILE_LOADED:
                let queuedSubs = self.pendingExternalSubtitles
                self.pendingExternalSubtitles.removeAll()
                for sub in queuedSubs {
                    runCommand(mpv, ["sub-add", sub.url.absoluteString, sub.select ? "select" : "auto"])
                }
                DispatchQueue.main.async { [weak self] in
                    self?.didEmitEOFForCurrentItem = false
                }
                refreshTracksOnQueue(mpv)

            case MPV_EVENT_END_FILE:
                if let endPtr = event.pointee.data {
                    let endInfo = endPtr.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                    if endInfo.reason == MPV_END_FILE_REASON_ERROR {
                        let msg = String(cString: mpv_error_string(endInfo.error))
                        DispatchQueue.main.async { [weak self] in
                            self?.onError?(L10n.t("MPV 播放失败：\(msg)", "MPV playback failed: \(msg)"))
                        }
                    } else if endInfo.reason == MPV_END_FILE_REASON_EOF {
                        DispatchQueue.main.async { [weak self] in
                            guard let self, !self.didEmitEOFForCurrentItem else { return }
                            self.didEmitEOFForCurrentItem = true
                            self.onEOF?()
                        }
                    }
                }

            case MPV_EVENT_PROPERTY_CHANGE:
                guard let propPtr = event.pointee.data else { continue }
                let prop = propPtr.assumingMemoryBound(to: mpv_event_property.self).pointee
                let name = String(cString: prop.name)
                handlePropertyChangeOnQueue(mpv: mpv, name: name, prop: prop)

            case MPV_EVENT_SHUTDOWN:
                mpv_set_wakeup_callback(mpv, nil, nil)
                mpv_terminate_destroy(mpv)
                DispatchQueue.main.async { [weak self] in
                    self?.mpv = nil
                    self?.isInitialized = false
                }
                return

            default:
                break
            }
        }
    }

    nonisolated private func handlePropertyChangeOnQueue(mpv: OpaquePointer,
                                                       name: String,
                                                       prop: mpv_event_property) {
        switch name {
        case "time-pos":
            guard prop.format == MPV_FORMAT_DOUBLE, let p = prop.data else { return }
            let secs = p.assumingMemoryBound(to: Double.self).pointee
            if secs.isFinite && secs >= 0 {
                DispatchQueue.main.async { [weak self] in
                    self?.onTimeUpdate?(secs)
                }
            }
        case "duration":
            guard prop.format == MPV_FORMAT_DOUBLE, let p = prop.data else { return }
            let dur = p.assumingMemoryBound(to: Double.self).pointee
            if dur.isFinite && dur > 0 {
                DispatchQueue.main.async { [weak self] in
                    self?.onDurationUpdate?(dur)
                }
            }
        case "demuxer-cache-time":
            guard prop.format == MPV_FORMAT_DOUBLE, let p = prop.data else { return }
            let buf = p.assumingMemoryBound(to: Double.self).pointee
            if buf.isFinite && buf >= 0 {
                DispatchQueue.main.async { [weak self] in
                    self?.onBufferedUpdate?(buf)
                }
            }
        case "pause":
            guard prop.format == MPV_FORMAT_FLAG, let p = prop.data else { return }
            let paused = p.assumingMemoryBound(to: Int32.self).pointee != 0
            DispatchQueue.main.async { [weak self] in
                self?.onPlayingChanged?(!paused)
            }
        case "paused-for-cache":
            guard prop.format == MPV_FORMAT_FLAG, let p = prop.data else { return }
            let buffering = p.assumingMemoryBound(to: Int32.self).pointee != 0
            DispatchQueue.main.async { [weak self] in
                self?.onBufferingChanged?(buffering)
            }
        case "eof-reached":
            guard prop.format == MPV_FORMAT_FLAG, let p = prop.data else { return }
            let eof = p.assumingMemoryBound(to: Int32.self).pointee != 0
            if eof {
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.didEmitEOFForCurrentItem else { return }
                    self.didEmitEOFForCurrentItem = true
                    self.onEOF?()
                }
            }
        case "speed":
            guard prop.format == MPV_FORMAT_DOUBLE, let p = prop.data else { return }
            let sp = Float(p.assumingMemoryBound(to: Double.self).pointee)
            DispatchQueue.main.async { [weak self] in
                self?.onRateChanged?(sp)
            }
        case "track-list":
            refreshTracksOnQueue(mpv)
        case "video-params/primaries":
            let val = readCStringProp(prop) ?? ""
            DispatchQueue.main.async { [weak self] in
                self?.cachedPrimaries = val
                self?.emitVideoRange()
            }
        case "video-params/gamma":
            let val = readCStringProp(prop) ?? ""
            DispatchQueue.main.async { [weak self] in
                self?.cachedGamma = val
                self?.emitVideoRange()
            }
        case "video-params/sig-peak":
            guard prop.format == MPV_FORMAT_DOUBLE, let p = prop.data else { return }
            let peak = p.assumingMemoryBound(to: Double.self).pointee
            DispatchQueue.main.async { [weak self] in
                self?.cachedSigPeak = peak
                self?.emitVideoRange()
            }
        default:
            break
        }
    }

    private func emitVideoRange() {
        let g = cachedGamma.lowercased()
        let p = cachedPrimaries.lowercased()
        let label: String
        if g.contains("pq") || g.contains("smpte2084") || g.contains("hlg") || cachedSigPeak > 1.2 {
            label = "HDR"
        } else if p.contains("bt.2020") {
            label = "HDR"
        } else if !p.isEmpty || !g.isEmpty {
            label = "SDR"
        } else {
            return
        }
        onVideoRangeChanged?(label)
    }

    nonisolated private func refreshTracksOnQueue(_ mpv: OpaquePointer) {
        guard let cstr = mpv_get_property_string(mpv, "track-list") else { return }
        let json = String(cString: cstr)
        mpv_free(cstr)
        guard let data = json.data(using: .utf8),
              let raw = try? JSONDecoder().decode([RawTrack].self, from: data) else { return }

        var audio: [EngineTrackItem] = []
        var subs: [EngineTrackItem] = []
        var selAudio: Int?
        var selSub: Int?

        for t in raw {
            let item = EngineTrackItem(
                id: t.id,
                title: t.title ?? "",
                language: t.lang,
                codec: t.codec,
                channels: t.demuxChannelCount,
                isDefault: t.default == true,
                isExternal: t.external == true,
                isSelected: t.selected == true
            )
            if t.type == "audio" {
                audio.append(item)
                if t.selected == true { selAudio = t.id }
            } else if t.type == "sub" {
                subs.append(item)
                if t.selected == true { selSub = t.id }
            }
        }

        DispatchQueue.main.async { [weak self] in
            self?.onTracksChanged?(audio, subs, selAudio, selSub)
        }
    }

    // MARK: - C Helpers

    nonisolated private func setOption(_ ctx: OpaquePointer, _ key: String, _ value: String) {
        mpv_set_option_string(ctx, key, value)
    }

    nonisolated private func readCStringProp(_ prop: mpv_event_property) -> String? {
        guard prop.format == MPV_FORMAT_STRING, let ptr = prop.data else { return nil }
        let cstrPtr = ptr.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee
        guard let cstrPtr else { return nil }
        return String(cString: cstrPtr)
    }

    nonisolated private func runCommand(_ mpv: OpaquePointer, _ args: [String]) {
        var cStrings: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        cStrings.append(nil)
        defer {
            for ptr in cStrings where ptr != nil {
                free(ptr)
            }
        }
        cStrings.withUnsafeMutableBufferPointer { buf in
            let constPtr = UnsafeMutablePointer<UnsafePointer<CChar>?>(OpaquePointer(buf.baseAddress!))
            mpv_command(mpv, constPtr)
        }
    }

    nonisolated private func setStringArrayProperty(_ mpv: OpaquePointer, name: String, values: [String]) {
        let cStrings: [UnsafeMutablePointer<CChar>?] = values.map { strdup($0) }
        defer {
            for p in cStrings where p != nil { free(p) }
        }
        var childNodes: [mpv_node] = cStrings.map { ptr in
            var n = mpv_node()
            n.format = MPV_FORMAT_STRING
            n.u.string = ptr
            return n
        }
        childNodes.withUnsafeMutableBufferPointer { buf in
            var nodeList = mpv_node_list()
            nodeList.num = Int32(buf.count)
            nodeList.values = buf.baseAddress
            withUnsafeMutablePointer(to: &nodeList) { listPtr in
                var root = mpv_node()
                root.format = MPV_FORMAT_NODE_ARRAY
                root.u.list = listPtr
                mpv_set_property(mpv, name, MPV_FORMAT_NODE, &root)
            }
        }
    }
}

#else

/// 非 Libmpv 环境占位桩（Linux / 纯 Core 构建）
@MainActor
final class MPVPlaybackController {
    static let isAvailable = false
    var onTimeUpdate: ((Double) -> Void)?
    var onBufferedUpdate: ((Double) -> Void)?
    var onDurationUpdate: ((Double) -> Void)?
    var onPlayingChanged: ((Bool) -> Void)?
    var onBufferingChanged: ((Bool) -> Void)?
    var onRateChanged: ((Float) -> Void)?
    var onTracksChanged: (([EngineTrackItem], [EngineTrackItem], Int?, Int?) -> Void)?
    var onVideoRangeChanged: ((String) -> Void)?
    var onError: ((String?) -> Void)?
    var onEOF: (() -> Void)?

    func prepare(url: URL, headers: [String: String] = [:], startAt: Double = 0,
                 autoplay: Bool = true, rate: Float = 1.0,
                 hardwareDecode: Bool = true, hdrPassthrough: Bool = true) {}
    func play() {}
    func pause() {}
    func togglePlay() {}
    func seek(to seconds: Double, precise: Bool = false) {}
    func setRate(_ rate: Float) {}
    func selectAudioTrack(id: Int) {}
    func selectSubtitleTrack(id: Int?) {}
    func addExternalSubtitle(url: URL, select: Bool = false) {}
    func applySubtitleStyle(scale: Double, backgroundOpacity: Double) {}
    func setSubtitleDelay(_ delaySeconds: Double) {}
    func setSubtitleCodepage(_ codepage: String) {}
    func stop() {}
    func shutdown() {}
}
#endif
