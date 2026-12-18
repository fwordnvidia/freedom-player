import SwiftUI

struct DetailView: View {
    let client: JellyfinClient
    let item: JFItem
    var showCloseButton: Bool = false

    @Environment(\.dismiss) private var dismiss
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    private enum ActionFocus: Hashable { case play, favorite, watched }
    @FocusState private var actionFocus: ActionFocus?

    @State private var seasons: [JFItem] = []
    @State private var episodes: [JFItem] = []
    @State private var selectedSeason: JFItem?
    @State private var playing: JFItem?
    @State private var isFavorite = false
    @State private var isPlayed = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            backdrop

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .frame(height: 0)
                            .id("detail-top")

                        VStack(alignment: .leading, spacing: Theme.Metrics.shelfGap) {
                            header
                            if !seasons.isEmpty {
                                seasonPicker
                            }
                            contentList
                        }
                        .padding(.horizontal, Theme.Metrics.pageInset)
                        .padding(.top, showCloseButton ? 96 : 64)
                        .padding(.bottom, 96)
                    }
                }
                .scrollClipDisabled()
                .onChange(of: actionFocus) { focused in
                    if focused != nil {
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo("detail-top", anchor: .top)
                        }
                    }
                }
            }

            if showCloseButton {
                Button {
                    dismiss()
                } label: {
                    Label(L10n.t("关闭", "Close"), systemImage: "xmark")
                        .font(.system(size: 20, weight: .semibold))
                }
                .tvGlassButton()
                .padding(.trailing, 56)
                .padding(.top, 44)
            }
        }
        .hideTabBarOnPush()
        .background(Theme.background.ignoresSafeArea())
        .onAppear {
            if actionFocus == nil {
                actionFocus = .play
            }
        }
        .task {
            isFavorite = item.UserData?.IsFavorite ?? false
            isPlayed = item.UserData?.Played ?? false
            await load()
        }
        .fullScreenCover(item: $playing, onDismiss: {
            Task { await reloadCurrent() }
        }) { ep in
            PlayerView(client: client, item: ep)
        }
    }

    /// 优先定位到"正在看且未看完"的一集，其次第一个未看集，最后回退到首集
    private var primaryPlayItem: JFItem? {
        if item.isPlayable { return item }
        if let resuming = episodes.first(where: {
            ($0.UserData?.progress ?? 0) > 0.01 && $0.UserData?.Played != true
        }) {
            return resuming
        }
        if let unwatched = episodes.first(where: { $0.UserData?.Played != true }) {
            return unwatched
        }
        return episodes.first
    }

    private var playButtonTitle: String {
        if item.isPlayable {
            return PlaybackLabels.buttonTitle(for: item)
        }
        if let target = primaryPlayItem {
            let label = target.episodeLabel ?? ""
            if !label.isEmpty {
                let hasProgress = (target.UserData?.progress ?? 0) > 0.01
                return hasProgress ? L10n.t("继续 \(label)", "Resume \(label)") : L10n.t("播放 \(label)", "Play \(label)")
            }
        }
        return PlaybackLabels.buttonTitle(for: item)
    }

    private var backdrop: some View {
        ZStack {
            Theme.background
            AsyncImage(url: client.heroImageURL(item)) { phase in
                if let img = phase.image {
                    img.resizable()
                        .aspectRatio(contentMode: .fill)
                        .blur(radius: 10)
                        .scaleEffect(1.06)
                        .overlay(Theme.heroScrim)
                        .overlay(Theme.heroLeadingScrim)
                } else {
                    AmbientBackdrop()
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var posterPlaceholder: some View {
        if let tag = item.ImageTags?.Primary,
           let hash = item.ImageBlurHashes?.blurHash(for: "Primary", tag: tag),
           let cg = BlurHashImage.cgImage(from: hash) {
            Image(decorative: cg, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .blur(radius: 14)
        } else {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Theme.surface)
                .overlay(
                    Image(systemName: "film")
                        .font(.system(size: 44))
                        .foregroundStyle(.white.opacity(0.22))
                )
        }
    }

    private var headerInlineMeta: String? {
        let parts = [item.ProductionYear.map(String.init), item.runtimeText].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 44) {
            AsyncImage(url: client.posterImageURL(item, width: 540)) { phase in
                if let img = phase.image {
                    img.resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 270, height: 405)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .glassEdge(corner: 24)
                        .shadow(color: .black.opacity(0.65), radius: 30, y: 16)
                } else {
                    posterPlaceholder
                        .frame(width: 270, height: 405)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .glassEdge(corner: 24)
                }
            }

            VStack(alignment: .leading, spacing: 16) {
                if item.itemType == "Episode", let series = item.SeriesName, !series.isEmpty {
                    let badgeText = [series, item.episodeLabel].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                    Text(badgeText)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.opticalBlue)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .tvGlassCapsule(tint: .black.opacity(0.32))
                }

                Text(item.Name)
                    .font(.system(size: 56, weight: .bold))
                    .tracking(-1.1)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .shadow(color: .black.opacity(0.6), radius: 18, y: 4)

                HStack(spacing: 12) {
                    if let inline = headerInlineMeta {
                        Text(inline)
                            .font(.system(size: 20, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                    }
                    if let r = item.OfficialRating, !r.isEmpty {
                        Text(r)
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.textPrimary.opacity(0.88))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(.white.opacity(0.32), lineWidth: 1)
                            )
                    }
                    if let c = item.CommunityRating {
                        chip(String(format: "★ %.1f", c))
                    }
                }

                if let overview = item.Overview, !overview.isEmpty {
                    Text(overview)
                        .font(.system(size: 21))
                        .lineSpacing(5)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(4)
                        .frame(maxWidth: 920, alignment: .leading)
                }

                TVGlassContainer(spacing: 16) {
                    HStack(spacing: 16) {
                        Button {
                            if let target = primaryPlayItem {
                                playing = target
                            }
                        } label: {
                            Label(playButtonTitle, systemImage: "play.fill")
                                .font(.system(size: 24, weight: .semibold))
                        }
                        .tvGlassButton(prominent: true)
                        .buttonBorderShape(.capsule)
                        .focused($actionFocus, equals: .play)
                        .defaultFocus($actionFocus, .play)
                        .disabled(primaryPlayItem == nil)

                        Button {
                            Task { await toggleFavorite() }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isFavorite ? "heart.fill" : "heart")
                                    .foregroundStyle(isFavorite ? Theme.favorite : Theme.textPrimary)
                                Text(isFavorite ? L10n.t("已收藏", "Favorited") : L10n.t("收藏", "Favorite"))
                            }
                            .font(.system(size: 21, weight: .medium))
                        }
                        .tvGlassButton()
                        .buttonBorderShape(.capsule)
                        .focused($actionFocus, equals: .favorite)

                        Button {
                            Task { await togglePlayed() }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isPlayed ? "checkmark.circle.fill" : "checkmark.circle")
                                    .foregroundStyle(isPlayed ? Theme.positive : Theme.textPrimary)
                                Text(isPlayed ? L10n.t("已看过", "Watched") : L10n.t("标记已看", "Mark Watched"))
                            }
                            .font(.system(size: 21, weight: .medium))
                        }
                        .tvGlassButton()
                        .buttonBorderShape(.capsule)
                        .focused($actionFocus, equals: .watched)
                    }
                }
                .padding(.top, 4)

                if let sub = PlaybackLabels.subtitle(for: primaryPlayItem ?? item) {
                    Text(sub)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    private func toggleFavorite() async {
        let target = !isFavorite
        isFavorite = target
        do {
            let ud = try await client.setFavorite(itemId: item.Id, isFavorite: target)
            isFavorite = ud.IsFavorite ?? target
        } catch {
            isFavorite = !target
        }
    }

    private func togglePlayed() async {
        let target = !isPlayed
        isPlayed = target
        do {
            let ud = try await client.setPlayed(itemId: item.Id, played: target)
            isPlayed = ud.Played ?? target
        } catch {
            isPlayed = !target
        }
    }

    private func chip(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 18, weight: .semibold, design: .rounded))
            .tracking(0.3)
            .monospacedDigit()
            .foregroundStyle(Theme.textPrimary.opacity(0.92))
            .goldenPad(18)
            .tvGlassCapsule()
    }

    private var seasonPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            TVGlassContainer(spacing: 14) {
                HStack(spacing: 14) {
                    ForEach(seasons) { s in
                        let isSelected = selectedSeason?.Id == s.Id
                        Button {
                            selectedSeason = s
                            Task { await loadEpisodes(season: s) }
                        } label: {
                            Text(s.Name)
                                .font(.system(size: 20, weight: isSelected ? .bold : .medium))
                        }
                        .tvGlassButton(prominent: isSelected)
                        .buttonBorderShape(.capsule)
                    }
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
        }
        .scrollClipDisabled()
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    @ViewBuilder
    private var contentList: some View {
        if !episodes.isEmpty {
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(episodes) { ep in
                    Button {
                        playing = ep
                    } label: {
                        EpisodeRow(client: client, item: ep)
                    }
                    .buttonStyle(PosterButtonStyle(focusScale: 1.025))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
        }
    }

    private func load() async {
        if AppEnvironment.mockMode {
            seasons = MockContent.seasons
            selectedSeason = seasons.first
            episodes = MockContent.episodes(season: 1)
            return
        }
        if item.itemType == "Series" {
            seasons = (try? await client.seasons(seriesId: item.Id)) ?? []
            if let s = seasons.first {
                selectedSeason = s
                await loadEpisodes(season: s)
            }
        } else if item.itemType == "Episode", let seriesId = item.SeriesId {
            seasons = (try? await client.seasons(seriesId: seriesId)) ?? []
            if let s = seasons.first(where: { $0.Id == item.SeasonId }) ?? seasons.first {
                selectedSeason = s
                await loadEpisodes(season: s, seriesId: seriesId)
            }
        } else if item.itemType == "Season", let seriesId = item.SeriesId {
            await loadEpisodes(season: item, seriesId: seriesId)
        }
    }

    private func reloadCurrent() async {
        if let season = selectedSeason {
            let sid = (item.itemType == "Episode" || item.itemType == "Season") ? item.SeriesId : nil
            await loadEpisodes(season: season, seriesId: sid)
        } else if item.itemType == "Season" || item.itemType == "Episode" {
            await loadEpisodes(season: item, seriesId: item.SeriesId)
        }
    }

    private func loadEpisodes(season: JFItem, seriesId: String? = nil) async {
        let sid = seriesId ?? (item.itemType == "Series" ? item.Id : item.SeriesId ?? item.Id)
        episodes = (try? await client.episodes(seriesId: sid, seasonId: season.Id)) ?? []
    }
}

struct EpisodeRow: View {
    let client: JellyfinClient
    let item: JFItem

    @Environment(\.isFocused) private var isFocused
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue

    var body: some View {
        HStack(spacing: 24) {
            AsyncImage(url: client.posterImageURL(item, width: 560)) { phase in
                if let img = phase.image {
                    img.resizable().aspectRatio(16/9, contentMode: .fill)
                } else {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(.white.opacity(0.08))
                        .overlay(
                            Image(systemName: "play.rectangle")
                                .font(.system(size: 30))
                                .foregroundStyle(.white.opacity(0.25))
                        )
                }
            }
            .frame(width: 280, height: 158)
            .clipped()
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.72)],
                               startPoint: .center, endPoint: .bottom)
                    .frame(height: 60)
                    .allowsHitTesting(false)
            }
            .overlay {
                Image(systemName: "play.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 50, height: 50)
                    .tvGlassCircle(interactive: false)
                    .opacity(isFocused ? 1.0 : 0.0)
                    .scaleEffect(isFocused ? 1.0 : 0.88)
                    .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.white.opacity(isFocused ? 0.35 : 0.12), lineWidth: 1)
            )
            .overlay(alignment: .bottomLeading) {
                if let p = item.UserData?.progress, p > 0.01 {
                    ProgressBar(progress: p, width: 252, height: 5)
                        .padding(14)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    if let ep = item.episodeLabel, !ep.isEmpty {
                        Text(ep)
                            .font(.system(size: 17, weight: .bold, design: .monospaced))
                            .foregroundStyle(Theme.opticalBlue)
                    }
                    Text(item.Name)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if item.UserData?.Played == true {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 19))
                            .foregroundStyle(Theme.positive)
                    }
                    Spacer()
                }
                if let overview = item.Overview {
                    Text(overview)
                        .font(.system(size: 18))
                        .lineSpacing(3)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 16)

            VStack(alignment: .trailing, spacing: 8) {
                if let rt = item.runtimeText {
                    Text(rt)
                        .font(.system(size: 17, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.textTertiary)
                }
                if item.UserData?.Played == true {
                    Text(L10n.t("已看完", "Watched"))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .tvGlassCapsule(tint: .black.opacity(0.32))
                } else if let p = item.UserData?.progress, p > 0.01 {
                    Text(L10n.t("观看至 \(Int(p * 100))%", "\(Int(p * 100))% watched"))
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .tvGlassCapsule(selected: true)
                }
            }
            .frame(width: 148, alignment: .trailing)
        }
        .padding(Theme.Metrics.episodeRowPadding)
        .tvGlassSurface(corner: Theme.Metrics.episodeRowCorner,
                        tint: isFocused ? .white.opacity(0.10) : nil)
        .tvFocusRing(isFocused, radius: Theme.Metrics.episodeRowCorner, outset: 2)
        .opacity(item.UserData?.Played == true && !isFocused ? 0.68 : 1.0)
    }
}
