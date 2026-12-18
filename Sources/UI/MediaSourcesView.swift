import SwiftUI
import UIKit

/// 路线 2 媒体源中心：支持本地继续观看、WebDAV / SMB / Emby / Jellyfin 多源管理、以及任意直链即播
struct MediaSourcesView: View {
    @EnvironmentObject private var session: SessionStore
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    var showsStandaloneReturnToLogin: Bool = false

    @State private var sources: [SavedMediaSource] = []
    @State private var recentRecords: [LocalWatchRecord] = []
    @State private var showingAddSource = false
    @State private var showingQuickURL = false
    @State private var playingDirect: DirectPlayItem?
    @State private var playingPlaylist: [DirectPlayItem] = []
    @State private var pendingServerAuth: SavedMediaSource?
    @State private var authPassword = ""
    @State private var authError: String?
    @State private var authBusy = false

    private let sourceColumns = [
        GridItem(.adaptive(minimum: 380), spacing: 28)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Metrics.shelfGap) {
                headerBar

                if !recentRecords.isEmpty {
                    recentShelf
                }

                sourcesGridSection
            }
            .padding(.horizontal, Theme.Metrics.pageInset)
            .padding(.top, 118)
            .padding(.bottom, 100)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollClipDisabled()
        .background(AmbientBackdrop())
        .onAppear { reload() }
        .sheet(isPresented: $showingAddSource, onDismiss: reload) {
            AddMediaSourceView { saved in
                reload()
                if saved.kind == .directURL, let u = saved.normalizedURL {
                    let item = DirectPlayItem.fromRemoteFile(
                        sourceId: saved.id,
                        sourceKind: .directURL,
                        fileName: u.lastPathComponent.isEmpty ? saved.name : u.lastPathComponent,
                        fileURL: u,
                        folderTitle: saved.name
                    )
                    playingPlaylist = [item]
                    playingDirect = item
                }
            }
        }
        .sheet(isPresented: $showingQuickURL) {
            QuickDirectPlaySheet { url, title in
                let name = title.isEmpty ? (url.lastPathComponent.isEmpty ? L10n.t("网络直链", "Direct Stream") : url.lastPathComponent) : title
                let item = DirectPlayItem.fromRemoteFile(
                    sourceId: "quick-url",
                    sourceKind: .directURL,
                    fileName: name,
                    fileURL: url,
                    folderTitle: L10n.t("直链", "Direct URL")
                )
                playingPlaylist = [item]
                playingDirect = item
            }
        }
        .sheet(item: $pendingServerAuth) { src in
            ServerReconnectSheet(
                source: src,
                password: $authPassword,
                error: $authError,
                busy: $authBusy,
                onConnect: { await connectMediaServer(src) },
                onCancel: { pendingServerAuth = nil }
            )
        }
        .fullScreenCover(item: $playingDirect, onDismiss: reload) { item in
            PlayerView(directItem: item, playlist: playingPlaylist)
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("文件源与直连", "Sources & Direct Play"))
                    .font(.system(size: 46, weight: .bold))
                    .tracking(-0.9)
                    .foregroundStyle(Theme.textPrimary)
                Text(L10n.t("无需转码，支持 WebDAV · SMB · Emby · Jellyfin · 任意流媒体直链", "Zero transcoding — WebDAV · SMB · Emby · Jellyfin · Direct URL"))
                    .font(.system(size: 19))
                    .foregroundStyle(Theme.textSecondary)
            }

            Spacer()

            TVGlassContainer(spacing: 14) {
                HStack(spacing: 14) {
                    if showsStandaloneReturnToLogin {
                        Button {
                            session.leaveStandaloneMode()
                        } label: {
                            Label(L10n.t("登录服务器", "Server Sign-In"), systemImage: "person.crop.circle")
                                .font(.system(size: 19, weight: .semibold))
                        }
                        .tvGlassButton()
                        .buttonBorderShape(.capsule)
                    }

                    Button {
                        showingQuickURL = true
                    } label: {
                        Label(L10n.t("播放直链", "Open URL"), systemImage: "link")
                            .font(.system(size: 19, weight: .semibold))
                    }
                    .tvGlassButton()
                    .buttonBorderShape(.capsule)

                    Button {
                        showingAddSource = true
                    } label: {
                        Label(L10n.t("添加媒体源", "Add Source"), systemImage: "plus")
                            .font(.system(size: 19, weight: .semibold))
                    }
                    .tvGlassButton(prominent: true)
                    .buttonBorderShape(.capsule)
                }
            }
        }
    }

    private var recentShelf: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(L10n.t("本地继续观看", "Continue Watching (Local)"))
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Text(L10n.t("\(recentRecords.count) 条", "\(recentRecords.count) items"))
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .tvGlassCapsule()
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 28) {
                    ForEach(recentRecords) { rec in
                        Button {
                            playingPlaylist = [rec.item]
                            playingDirect = rec.item
                        } label: {
                            LocalResumeCard(record: rec)
                        }
                        .buttonStyle(PosterButtonStyle(focusScale: 1.04))
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 4)
            }
            .scrollClipDisabled()
        }
    }

    @ViewBuilder
    private var sourcesGridSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.t("已保存媒体源", "Saved Media Sources"))
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if !sources.isEmpty {
                    Text(L10n.t("\(sources.count) 个媒体源", "\(sources.count) sources"))
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .tvGlassCapsule()
                }
            }

            if sources.isEmpty {
                VStack(spacing: 20) {
                    Image(systemName: "externaldrive.connected.to.line.below")
                        .font(.system(size: 52, weight: .light))
                        .foregroundStyle(Theme.opticalBlue)
                    Text(L10n.t("尚未添加独立媒体源", "No Media Sources Added"))
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(Theme.textPrimary)
                    Text(L10n.t("添加 NAS 的 WebDAV / SMB 共享、Emby / Jellyfin 服务器或网络直链，AetherEngine / MPVKit 将直接解码原画并渲染 ASS / PGS 字幕。",
                                "Add NAS WebDAV / SMB shares, Emby / Jellyfin servers, or direct stream URLs for native direct-play decoding with ASS / PGS subtitle rendering."))
                        .font(.system(size: 19))
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 720)
                    TVGlassContainer(spacing: 14) {
                        HStack(spacing: 14) {
                            Button {
                                showingAddSource = true
                            } label: {
                                Label(L10n.t("添加 WebDAV / SMB / Emby", "Add WebDAV / SMB / Emby"), systemImage: "plus.circle.fill")
                                    .font(.system(size: 20, weight: .semibold))
                            }
                            .tvGlassButton(prominent: true)
                            .buttonBorderShape(.capsule)

                            Button {
                                showingQuickURL = true
                            } label: {
                                Label(L10n.t("输入链接直接播放", "Play Direct URL"), systemImage: "play.fill")
                                    .font(.system(size: 20, weight: .medium))
                            }
                            .tvGlassButton()
                            .buttonBorderShape(.capsule)
                        }
                    }
                    .padding(.top, 6)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 68)
                .padding(.horizontal, 36)
                .tvGlassSurface(corner: 30)
            } else {
                LazyVGrid(columns: sourceColumns, spacing: 26) {
                    ForEach(sources) { src in
                        if src.kind.isFolderBrowserSource {
                            NavigationLink {
                                RemoteFolderBrowserView(source: src, initialURL: src.normalizedURL)
                            } label: {
                                MediaSourceCard(source: src)
                            }
                            .buttonStyle(PosterButtonStyle(focusScale: 1.04))
                            .contextMenu {
                                Button(role: .destructive) {
                                    removeSource(src)
                                } label: {
                                    Label(L10n.t("删除媒体源", "Delete Source"), systemImage: "trash")
                                }
                            }
                        } else {
                            Button {
                                openNonFolderSource(src)
                            } label: {
                                MediaSourceCard(source: src)
                            }
                            .buttonStyle(PosterButtonStyle(focusScale: 1.04))
                            .contextMenu {
                                Button(role: .destructive) {
                                    removeSource(src)
                                } label: {
                                    Label(L10n.t("删除媒体源", "Delete Source"), systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func reload() {
        if AppEnvironment.mockMode {
            sources = MockContent.mediaSources
            recentRecords = MockContent.localWatchRecords
            return
        }
        sources = MediaSourceStore.load()
        recentRecords = LocalPlaybackStore.recentItems()
    }

    private func removeSource(_ src: SavedMediaSource) {
        guard !AppEnvironment.mockMode else { return }
        sources = MediaSourceStore.remove(id: src.id)
    }

    private func openNonFolderSource(_ src: SavedMediaSource) {
        if AppEnvironment.mockMode { return }
        MediaSourceStore.touchLastUsed(id: src.id)
        switch src.kind {
        case .directURL:
            guard let url = src.normalizedURL else { return }
            let item = DirectPlayItem.fromRemoteFile(
                sourceId: src.id,
                sourceKind: .directURL,
                fileName: url.lastPathComponent.isEmpty ? src.name : url.lastPathComponent,
                fileURL: url,
                folderTitle: src.name
            )
            playingPlaylist = [item]
            playingDirect = item
        case .jellyfin, .emby:
            let savedPass = MediaSourceStore.password(for: src.id)
            if !savedPass.isEmpty || src.username.isEmpty {
                authPassword = savedPass
                authError = nil
                Task {
                    await connectMediaServer(src, silentFailToSheet: true)
                }
            } else {
                authPassword = ""
                authError = nil
                pendingServerAuth = src
            }
        case .webdav, .smb:
            break
        }
    }

    private func connectMediaServer(_ src: SavedMediaSource, silentFailToSheet: Bool = false) async {
        authBusy = true
        authError = nil
        defer { authBusy = false }
        let flavor: JellyfinEndpoints.ServerFlavor = src.kind == .emby ? .emby : .jellyfin
        do {
            try await session.signIn(
                server: src.baseURL,
                user: src.username,
                password: authPassword,
                flavor: flavor
            )
            _ = MediaSourceStore.upsert(src, password: authPassword)
            pendingServerAuth = nil
        } catch {
            authError = error.localizedDescription
            if silentFailToSheet {
                pendingServerAuth = src
            }
        }
    }
}

// MARK: - 媒体源卡片 & 本地续播卡片

private struct MediaSourceCard: View {
    let source: SavedMediaSource
    @Environment(\.isFocused) private var isFocused
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue

    var body: some View {
        HStack(spacing: 20) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Theme.opticalBlue.opacity(0.28), Color.white.opacity(0.06)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 72, height: 72)
                Image(systemName: source.kind.systemImage)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(source.name)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Text(source.kind.displayName)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.opticalBlue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .tvGlassCapsule(tint: Theme.opticalBlue.opacity(0.18))
                }

                Text(source.hostLabel)
                    .font(.system(size: 16, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)

                if !source.username.isEmpty {
                    Text(L10n.t("用户 · \(source.username)", "User · \(source.username)"))
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tvGlassSurface(corner: 26)
        .tvFocusRing(isFocused, radius: 26)
    }
}

private struct LocalResumeCard: View {
    let record: LocalWatchRecord
    @Environment(\.isFocused) private var isFocused
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    @State private var poster: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottomLeading) {
                Group {
                    if let poster {
                        Image(uiImage: poster)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        LinearGradient(
                            colors: [Color(red: 0.12, green: 0.16, blue: 0.24),
                                     Color(red: 0.05, green: 0.06, blue: 0.10)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .overlay(
                            Image(systemName: "play.rectangle.fill")
                                .font(.system(size: 40))
                                .foregroundStyle(.white.opacity(0.22))
                        )
                    }
                }
                .frame(width: Theme.Metrics.wideCardWidth, height: Theme.Metrics.wideCardHeight)
                .clipped()

                Theme.cardScrim
                    .frame(height: 98)
                    .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(record.item.sourceKind.displayName)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .tvGlassCapsule(tint: .black.opacity(0.45))

                        ForEach(record.item.badgeSummary.prefix(2), id: \.self) { tag in
                            Text(tag == "Dolby Vision" ? "DV" : tag)
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Theme.opticalBlue)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .tvGlassCapsule(tint: .black.opacity(0.45))
                        }

                        Spacer()
                        Text(TimeFormat.timecode(record.positionSeconds))
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .tvGlassCapsule(tint: .black.opacity(0.5))
                    }

                    ProgressBar(progress: record.progressRatio, width: Theme.Metrics.wideCardWidth - 32, height: 5)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            }
            .frame(width: Theme.Metrics.wideCardWidth, height: Theme.Metrics.wideCardHeight)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.wideCardCorner, style: .continuous))
            .tvFocusRing(isFocused, radius: Theme.Metrics.wideCardCorner)
            .task(id: record.item.posterURL) {
                guard let url = record.item.posterURL else { return }
                poster = await ImageStore.shared.image(for: url)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(record.item.title)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(.white.opacity(isFocused ? 1.0 : 0.9))
                    .lineLimit(1)
                Text(record.item.displaySubtitle ?? record.item.sourceKind.displayName)
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            .frame(width: Theme.Metrics.wideCardWidth, alignment: .leading)
        }
    }
}

// MARK: - WebDAV / SMB 远程目录浏览器

struct RemoteFolderBrowserView: View {
    let source: SavedMediaSource
    let initialURL: URL?

    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    @State private var folders: [(name: String, url: URL)] = []
    @State private var videos: [DirectPlayItem] = []
    @State private var loading = true
    @State private var errorText: String?
    @State private var noticeText: String?
    @State private var playingDirect: DirectPlayItem?
    @State private var manualSubpath = ""
    @State private var showManualPlay = false

    private var activeURL: URL? {
        initialURL ?? source.normalizedURL
    }

    private var pageTitle: String {
        guard let url = activeURL else { return source.name }
        let last = url.lastPathComponent
        if last.isEmpty || last == "/" { return source.name }
        return last
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(pageTitle)
                            .font(.system(size: 44, weight: .bold))
                            .tracking(-0.8)
                            .foregroundStyle(Theme.textPrimary)
                        if let url = activeURL {
                            Text(url.absoluteString)
                                .font(.system(size: 16, design: .monospaced))
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()

                    TVGlassContainer(spacing: 12) {
                        HStack(spacing: 12) {
                            if source.kind == .smb && !SMBDirectoryClient.supportsBrowsing {
                                Button {
                                    showManualPlay = true
                                } label: {
                                    Label(L10n.t("输入文件名播放", "Open Path"), systemImage: "play.fill")
                                        .font(.system(size: 18, weight: .semibold))
                                }
                                .tvGlassButton(prominent: true)
                                .buttonBorderShape(.capsule)
                            }

                            Button {
                                Task { await load() }
                            } label: {
                                Label(L10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                                    .font(.system(size: 18, weight: .semibold))
                            }
                            .tvGlassButton()
                            .buttonBorderShape(.capsule)
                        }
                    }
                }

                if let noticeText {
                    Text(noticeText)
                        .font(.system(size: 18))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .tvGlassSurface(corner: 20)
                }

                if loading && folders.isEmpty && videos.isEmpty {
                    VStack(spacing: 16) {
                        ForEach(0..<4, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(Theme.surface)
                                .frame(height: 92)
                        }
                    }
                    .shimmering()
                } else if let errorText {
                    VStack(spacing: 18) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 44))
                            .foregroundStyle(Theme.danger)
                        Text(L10n.t("无法读取目录", "Unable to Load Directory"))
                            .font(.system(size: 28, weight: .bold))
                        Text(errorText)
                            .font(.system(size: 19))
                            .foregroundStyle(Theme.textSecondary)
                        Button(L10n.t("重试", "Retry")) { Task { await load() } }
                            .tvGlassButton(prominent: true)
                            .buttonBorderShape(.capsule)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 72)
                    .tvGlassSurface(corner: 28)
                } else {
                    if !folders.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(L10n.t("文件夹", "Folders"))
                                .font(.system(size: 24, weight: .bold))
                                .foregroundStyle(Theme.textSecondary)

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 24)], spacing: 20) {
                                ForEach(folders, id: \.url) { folder in
                                    NavigationLink {
                                        RemoteFolderBrowserView(source: source, initialURL: folder.url)
                                    } label: {
                                        FolderTile(name: folder.name)
                                    }
                                    .buttonStyle(PosterButtonStyle(focusScale: 1.03))
                                }
                            }
                        }
                    }

                    if !videos.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(L10n.t("视频文件（\(videos.count)）", "Videos (\(videos.count))"))
                                .font(.system(size: 24, weight: .bold))
                                .foregroundStyle(Theme.textSecondary)

                            LazyVStack(spacing: 16) {
                                ForEach(videos) { item in
                                    Button {
                                        playingDirect = item
                                    } label: {
                                        RemoteVideoRow(item: item)
                                    }
                                    .buttonStyle(PosterButtonStyle(focusScale: 1.02))
                                }
                            }
                        }
                    } else if folders.isEmpty && noticeText == nil {
                        ContentUnavailableView(L10n.t("目录为空", "Empty Folder"), systemImage: "folder",
                                               description: Text(L10n.t("该目录下未发现可播放的视频文件或子目录。", "No playable videos or subfolders were found here.")))
                            .padding(.top, 60)
                    }
                }
            }
            .padding(.horizontal, Theme.Metrics.pageInset)
            .padding(.top, 44)
            .padding(.bottom, 90)
        }
        .scrollClipDisabled()
        .hideTabBarOnPush()
        .background(AmbientBackdrop())
        .task { await load() }
        .sheet(isPresented: $showManualPlay) {
            QuickDirectPlaySheet(
                titleText: L10n.t("打开 SMB 文件", "Open SMB File"),
                placeholder: L10n.t("例如：Movies/Inception.2010.2160p.mkv", "e.g. Movies/Inception.2010.2160p.mkv"),
                defaultURL: ""
            ) { entered, customTitle in
                guard let base = activeURL else { return }
                let pass = MediaSourceStore.password(for: source.id)
                let authBase = SMBDirectoryClient.buildSMBURL(baseURL: base, username: source.username, password: pass)
                let rawStr = entered.absoluteString
                let targetURL: URL
                if rawStr.lowercased().hasPrefix("smb://") {
                    targetURL = SMBDirectoryClient.buildSMBURL(baseURL: entered, username: source.username, password: pass)
                } else {
                    targetURL = authBase.appendingPathComponent(entered.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
                }
                let fname = customTitle.isEmpty ? targetURL.lastPathComponent : customTitle
                playingDirect = DirectPlayItem.fromRemoteFile(
                    sourceId: source.id,
                    sourceKind: .smb,
                    fileName: fname,
                    fileURL: targetURL,
                    folderTitle: source.name
                )
            }
        }
        .fullScreenCover(item: $playingDirect, onDismiss: {
            Task { await load() }
        }) { item in
            PlayerView(directItem: item, playlist: videos.isEmpty ? [item] : videos)
        }
    }

    private func load() async {
        guard let url = activeURL else {
            errorText = L10n.t("无效的媒体源地址", "Invalid media source URL")
            loading = false
            return
        }
        loading = true
        errorText = nil
        noticeText = nil
        defer { loading = false }

        if AppEnvironment.mockMode {
            folders = [(L10n.t("开放电影", "Open Movies"), url.appendingPathComponent("OpenMovies")),
                       (L10n.t("4K Remux 电影", "4K Remux Movies"), url.appendingPathComponent("Movies"))]
            videos = MockContent.directVideos
            return
        }

        let password = MediaSourceStore.password(for: source.id)
        MediaSourceStore.touchLastUsed(id: source.id)

        do {
            switch source.kind {
            case .webdav:
                let client = WebDAVClient(source: source, password: password)
                let listing = try await client.listDirectory(at: url)
                folders = listing.folders.compactMap { entry in
                    guard let child = WebDAVProtocol.resolveURL(href: entry.href, baseURL: url) else { return nil }
                    return (entry.name, child)
                }
                videos = listing.videos
                await enrichWithTMDBIfConfigured()
            case .smb:
                let listing = try await SMBDirectoryClient.listDirectory(
                    source: source,
                    password: password,
                    directoryURL: url
                )
                folders = listing.folders.map { ($0.name, $0.url) }
                videos = listing.videos
                noticeText = listing.notice
                await enrichWithTMDBIfConfigured()
            default:
                errorText = L10n.t("此类型不支持目录浏览", "Folder browsing is not supported for this source type")
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func enrichWithTMDBIfConfigured() async {
        let key = LocalPlaybackStore.tmdbAPIKey()
        guard !key.isEmpty else { return }
        for idx in videos.indices.prefix(16) {
            let item = videos[idx]
            if let meta = await TMDBClient.shared.lookup(
                title: item.seriesTitle ?? item.title,
                year: item.year,
                isEpisode: item.episode != nil
            ) {
                if videos[idx].posterURL == nil {
                    videos[idx].posterURL = meta.posterURL
                }
                videos[idx].backdropURL = meta.backdropURL
                videos[idx].overview = meta.overview
            }
        }
    }
}

private struct FolderTile: View {
    let name: String
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "folder.fill")
                .font(.system(size: 30))
                .foregroundStyle(Theme.opticalBlue)
            Text(name)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tvGlassSurface(corner: 22)
        .tvFocusRing(isFocused, radius: 22)
    }
}

private struct RemoteVideoRow: View {
    let item: DirectPlayItem
    @Environment(\.isFocused) private var isFocused
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    @State private var poster: UIImage?

    private var resumeSeconds: Double {
        LocalPlaybackStore.resumeSeconds(for: item.id)
    }

    var body: some View {
        HStack(spacing: 22) {
            ZStack {
                if let poster {
                    Image(uiImage: poster)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .overlay(
                            Image(systemName: "film")
                                .font(.system(size: 26))
                                .foregroundStyle(.white.opacity(0.35))
                        )
                }
            }
            .frame(width: 82, height: 112)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .task(id: item.posterURL) {
                guard let url = item.posterURL else { return }
                poster = await ImageStore.shared.image(for: url)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text(item.title)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)

                    if let sub = item.displaySubtitle {
                        Text(sub)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.opticalBlue)
                    }
                }

                HStack(spacing: 8) {
                    ForEach(item.badgeSummary, id: \.self) { tag in
                        Text(tag)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .tvGlassCapsule(tint: .white.opacity(0.10))
                    }
                    if !item.externalSubtitles.isEmpty {
                        Text(L10n.t("外挂字幕 \(item.externalSubtitles.count)", "\(item.externalSubtitles.count) Subtitles"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.positive)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .tvGlassCapsule(tint: Theme.positive.opacity(0.15))
                    }
                    if let size = item.formattedFileSize {
                        Text(size)
                            .font(.system(size: 14, design: .monospaced))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    if resumeSeconds > 5 {
                        Text(L10n.t("续播 \(TimeFormat.timecode(resumeSeconds))", "Resume \(TimeFormat.timecode(resumeSeconds))"))
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.opticalBlue)
                    }
                }

                if let overview = item.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                }
            }

            Spacer()

            Image(systemName: "play.fill")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(isFocused ? Theme.glassInk : .white)
                .frame(width: 52, height: 52)
                .background(
                    Circle().fill(isFocused ? Color.white : Color.white.opacity(0.12))
                )
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tvGlassSurface(corner: 24)
        .tvFocusRing(isFocused, radius: 24)
    }
}

// MARK: - 添加媒体源 / 快速直链 / 服务器验证弹窗

struct AddMediaSourceView: View {
    var onSaved: (SavedMediaSource) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    @State private var kind: MediaSourceKind = .webdav
    @State private var name = ""
    @State private var baseURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var shareName = ""
    @State private var rootPath = ""
    @State private var testing = false
    @State private var statusMessage: String?
    @State private var isError = false

    private var canSave: Bool {
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack {
                    Text(L10n.t("添加媒体源", "Add Media Source"))
                        .font(.system(size: 40, weight: .bold))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                    Button(L10n.t("取消", "Cancel")) { dismiss() }
                        .tvGlassButton()
                        .buttonBorderShape(.capsule)
                }

                TVGlassContainer(spacing: 12) {
                    HStack(spacing: 12) {
                        ForEach(MediaSourceKind.allCases) { k in
                            let selected = kind == k
                            Button {
                                kind = k
                                statusMessage = nil
                            } label: {
                                Label(k.displayName, systemImage: k.systemImage)
                                    .font(.system(size: 18, weight: selected ? .bold : .medium))
                            }
                            .tvGlassButton(prominent: selected)
                            .buttonBorderShape(.capsule)
                        }
                    }
                }
                .focusSection()

                VStack(alignment: .leading, spacing: 18) {
                    formField(L10n.t("显示名称（可选）", "Display Name (Optional)")) {
                        TextField(defaultNamePlaceholder, text: $name)
                    }

                    formField(urlLabel) {
                        TextField(urlPlaceholder, text: $baseURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                    }

                    if kind == .smb {
                        formField(L10n.t("共享名（Share，例如 Media）", "Share Name (e.g. Media)")) {
                            TextField("Media", text: $shareName)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                        }
                    }

                    if kind == .webdav || kind == .smb {
                        formField(L10n.t("子路径（可选，例如 Movies）", "Subpath (Optional, e.g. Movies)")) {
                            TextField("/Movies", text: $rootPath)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                        }
                    }

                    if kind != .directURL {
                        formField(L10n.t("用户名", "Username")) {
                            TextField(L10n.t("用户名（匿名可留空）", "Username (optional for guest)"), text: $username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                        }

                        formField(L10n.t("密码（若无密码可留空）", "Password (optional)")) {
                            SecureField(L10n.t("输入密码", "Password"), text: $password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                        }
                    }
                }
                .padding(28)
                .tvGlassSurface(corner: 28)

                if let statusMessage {
                    Text(statusMessage)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(isError ? Theme.danger : Theme.positive)
                }

                TVGlassContainer(spacing: 16) {
                    HStack(spacing: 16) {
                        if kind != .directURL {
                            Button {
                                Task { await testConnection() }
                            } label: {
                                HStack(spacing: 8) {
                                    if testing { ProgressView().scaleEffect(0.75) }
                                    Text(testing ? L10n.t("测试连接中…", "Testing…") : L10n.t("测试连接", "Test Connection"))
                                        .font(.system(size: 20, weight: .semibold))
                                }
                            }
                            .tvGlassButton()
                            .buttonBorderShape(.capsule)
                            .disabled(!canSave || testing)
                        }

                        Button {
                            save()
                        } label: {
                            Text(L10n.t("保存媒体源", "Save Source"))
                                .font(.system(size: 21, weight: .bold))
                        }
                        .tvGlassButton(prominent: true)
                        .buttonBorderShape(.capsule)
                        .disabled(!canSave || testing)
                    }
                }
            }
            .frame(maxWidth: 1020, alignment: .leading)
            .padding(64)
            .frame(maxWidth: .infinity)
        }
        .background(AmbientBackdrop())
    }

    private var defaultNamePlaceholder: String {
        switch kind {
        case .webdav: return L10n.t("例如：家里 NAS WebDAV", "e.g. Home NAS WebDAV")
        case .smb: return L10n.t("例如：群晖 SMB 影音", "e.g. NAS SMB Media")
        case .emby: return L10n.t("例如：Emby 媒体库", "e.g. Emby Library")
        case .jellyfin: return L10n.t("例如：Jellyfin 服务器", "e.g. Jellyfin Server")
        case .directURL: return L10n.t("例如：4K 测试直链", "e.g. 4K Direct Stream")
        }
    }

    private var urlLabel: String {
        switch kind {
        case .smb: return L10n.t("主机地址（IP 或域名，支持 smb://host）", "Host Address (IP, hostname, or smb://host)")
        case .webdav: return L10n.t("WebDAV 地址（http:// 或 https://）", "WebDAV URL (http:// or https://)")
        case .emby: return L10n.t("Emby 服务器地址（默认端口 8096）", "Emby Server URL (default port 8096)")
        case .jellyfin: return L10n.t("Jellyfin 服务器地址", "Jellyfin Server URL")
        case .directURL: return L10n.t("视频或流媒体直链（http/https/smb）", "Stream or Media URL (http/https/smb)")
        }
    }

    private var urlPlaceholder: String {
        switch kind {
        case .smb: return "nas.example"
        case .webdav: return "http://nas.example:5005/dav"
        case .emby, .jellyfin: return "http://media.example:8096"
        case .directURL: return "http://media.example/video.mkv"
        }
    }

    private func formField<F: View>(_ title: String, @ViewBuilder field: () -> F) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            field()
                .font(.system(size: 21))
        }
    }

    private func draftSource() -> SavedMediaSource {
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = trimmedName.isEmpty ? "\(kind.displayName) · \(trimmedURL)" : trimmedName
        return SavedMediaSource(
            kind: kind,
            name: display,
            baseURL: trimmedURL,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            shareName: shareName.trimmingCharacters(in: .whitespacesAndNewlines),
            rootPath: rootPath.trimmingCharacters(in: .whitespacesAndNewlines),
            lastUsedAt: Date()
        )
    }

    private func testConnection() async {
        testing = true
        statusMessage = nil
        isError = false
        defer { testing = false }
        let draft = draftSource()
        do {
            switch draft.kind {
            case .webdav:
                try await WebDAVClient(source: draft, password: password).testConnection()
                statusMessage = L10n.t("WebDAV 连接成功，目录可正常访问", "WebDAV connected successfully")
            case .jellyfin, .emby:
                guard let url = draft.normalizedURL else { throw URLError(.badURL) }
                let flavor: JellyfinEndpoints.ServerFlavor = draft.kind == .emby ? .emby : .jellyfin
                let c = JellyfinClient(baseURL: url, flavor: flavor)
                try await c.login(username: draft.username, password: password)
                statusMessage = L10n.t("\(draft.kind.displayName) 登录验证成功", "\(draft.kind.displayName) authentication succeeded")
            case .smb:
                guard let url = draft.normalizedURL else { throw URLError(.badURL) }
                if SMBDirectoryClient.supportsBrowsing {
                    _ = try await SMBDirectoryClient.listDirectory(source: draft, password: password, directoryURL: url)
                    statusMessage = L10n.t("SMB 共享连接成功", "SMB share connected successfully")
                } else {
                    statusMessage = L10n.t("已生成标准 smb:// 地址（播放时由内置 SMB 客户端直连）", "Standard smb:// URL ready for direct playback")
                }
            case .directURL:
                break
            }
        } catch {
            isError = true
            statusMessage = error.localizedDescription
        }
    }

    private func save() {
        let draft = draftSource()
        _ = MediaSourceStore.upsert(draft, password: password)
        onSaved(draft)
        dismiss()
    }
}

struct QuickDirectPlaySheet: View {
    var titleText: String? = nil
    var placeholder: String? = nil
    var defaultURL: String = ""
    var onPlay: (URL, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    @State private var urlText = ""
    @State private var customTitle = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Text(titleText ?? L10n.t("快速播放直链", "Quick Direct Play"))
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Button(L10n.t("取消", "Cancel")) { dismiss() }
                    .tvGlassButton()
                    .buttonBorderShape(.capsule)
            }

            VStack(alignment: .leading, spacing: 16) {
                Text(L10n.t("媒体地址", "Media URL"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                TextField(placeholder ?? L10n.t("http(s):// 或 smb://user:pass@host/share/movie.mkv", "http(s):// or smb://user:pass@host/share/movie.mkv"), text: $urlText)
                    .font(.system(size: 21))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)

                Text(L10n.t("标题（可选）", "Title (Optional)"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                TextField(L10n.t("留空将自动从文件名识别", "Leave blank to infer from filename"), text: $customTitle)
                    .font(.system(size: 21))
            }
            .padding(28)
            .tvGlassSurface(corner: 26)

            if let error {
                Text(error)
                    .font(.system(size: 18))
                    .foregroundStyle(Theme.danger)
            }

            Button {
                let raw = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let url = URL(string: raw), !raw.isEmpty {
                    onPlay(url, customTitle.trimmingCharacters(in: .whitespacesAndNewlines))
                    dismiss()
                } else {
                    error = L10n.t("请输入有效的 URL 或文件路径", "Please enter a valid URL or file path")
                }
            } label: {
                Label(L10n.t("立即播放", "Play Now"), systemImage: "play.fill")
                    .font(.system(size: 22, weight: .bold))
            }
            .tvGlassButton(prominent: true)
            .buttonBorderShape(.capsule)
        }
        .frame(maxWidth: 960, alignment: .leading)
        .padding(64)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(AmbientBackdrop())
        .onAppear {
            if urlText.isEmpty && !defaultURL.isEmpty {
                urlText = defaultURL
            }
        }
    }
}

private struct ServerReconnectSheet: View {
    let source: SavedMediaSource
    @Binding var password: String
    @Binding var error: String?
    @Binding var busy: Bool
    let onConnect: () async -> Void
    let onCancel: () -> Void
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(L10n.t("连接到 \(source.name)", "Connect to \(source.name)"))
                .font(.system(size: 36, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
            Text("\(source.kind.displayName) · \(source.baseURL)")
                .font(.system(size: 18, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)

            SecureField(L10n.t("输入密码（若无密码可留空）", "Password (optional)"), text: $password)
                .font(.system(size: 22))
                .padding(20)
                .tvGlassSurface(corner: 20)

            if let error {
                Text(error)
                    .font(.system(size: 18))
                    .foregroundStyle(Theme.danger)
            }

            TVGlassContainer(spacing: 14) {
                HStack(spacing: 14) {
                    Button(L10n.t("取消", "Cancel"), action: onCancel)
                        .tvGlassButton()
                        .buttonBorderShape(.capsule)
                    Button {
                        Task { await onConnect() }
                    } label: {
                        HStack(spacing: 8) {
                            if busy { ProgressView().scaleEffect(0.75) }
                            Text(busy ? L10n.t("连接中…", "Connecting…") : L10n.t("连接", "Connect"))
                        }
                        .font(.system(size: 21, weight: .bold))
                    }
                    .tvGlassButton(prominent: true)
                    .buttonBorderShape(.capsule)
                    .disabled(busy)
                }
            }
        }
        .frame(maxWidth: 780, alignment: .leading)
        .padding(64)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(AmbientBackdrop())
    }
}
