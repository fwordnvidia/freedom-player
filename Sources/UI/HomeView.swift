import SwiftUI

// MARK: - 首页

struct HomeView: View {
    let client: JellyfinClient
    @State private var resume: [JFItem] = []
    @State private var latest: [JFItem] = []
    @State private var libraries: [JFItem] = []
    /// 首页第二栏：全部电影
    @State private var movies: [JFItem] = []
    @State private var movieLibraryId: String?
    @State private var hero: JFItem?
    @State private var heroCandidates: [JFItem] = []
    @State private var heroIndex = 0
    @State private var showingPlayer: JFItem?
    @State private var selectedDetail: JFItem?
    @State private var loadError: String?
    @State private var loading = true
    @State private var showingHealthPanel = false
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue

    private enum HeroFocus: Hashable { case play, detail }
    @FocusState private var heroFocus: HeroFocus?
    @Namespace private var heroScope

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear
                        .frame(height: 0)
                        .id("home-top")

                    VStack(alignment: .leading, spacing: Theme.Metrics.shelfGap) {
                        HStack {
                            EngineHealthCapsuleButton { showingHealthPanel = true }
                            Spacer()
                        }

                        heroSection

                        if loading && resume.isEmpty && movies.isEmpty {
                            skeletonSection
                        }

                        if !resume.isEmpty {
                            resumeShelf(title: L10n.t("继续观看", "Continue Watching"), items: Array(resume.prefix(12)))
                        }

                        if !movies.isEmpty {
                            moviesShelf(title: L10n.t("全部电影", "All Movies"), items: movies, spec: movieShelfSpec)
                        }

                        if !latestShelfItems.isEmpty {
                            latestShelf(title: L10n.t("最近添加", "Recently Added"), items: latestShelfItems,
                                        spec: ShelfSpec(id: "latest", title: L10n.t("最近添加", "Recently Added"), source: .latest))
                        }

                        if !loading && resume.isEmpty && movies.isEmpty && latest.isEmpty && libraries.isEmpty && loadError == nil {
                            emptyState
                        }
                    }
                    .padding(.horizontal, Theme.Metrics.pageInset)
                    .padding(.top, 110)
                    .padding(.bottom, 110)
                }
            }
            .scrollClipDisabled()
            .applySoftTopScrollEdgeIfAvailable()
            .onChange(of: heroFocus) { focused in
                if focused != nil {
                    withAnimation(.easeOut(duration: 0.25)) {
                        proxy.scrollTo("home-top", anchor: .top)
                    }
                }
            }
        }
        .disabled(loadError != nil)
        .background(alignment: .top) {
            heroBackdrop
                .ignoresSafeArea()
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationDestination(isPresented: Binding(
            get: { selectedDetail != nil },
            set: { if !$0 { selectedDetail = nil } }
        )) {
            if let item = selectedDetail {
                DetailView(client: client, item: item)
            }
        }
        .task { await load() }
        .task(id: heroCandidates.map(\.Id).joined(separator: "|")) {
            guard heroCandidates.count > 1 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                guard !Task.isCancelled else { return }
                if heroFocus == nil {
                    heroIndex = (heroIndex + 1) % heroCandidates.count
                    hero = heroCandidates[heroIndex]
                }
            }
        }
        .fullScreenCover(item: $showingPlayer, onDismiss: {
            Task { await load() }
        }) { item in
            PlayerView(client: client, item: item)
        }
        .fullScreenCover(isPresented: $showingHealthPanel) {
            AudioVideoHealthPanelView()
        }
        .overlay {
            if let loadError {
                ZStack {
                    Theme.background.opacity(0.82).ignoresSafeArea()
                    errorStateView(message: loadError)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: loadError)
    }

    private var movieShelfSpec: ShelfSpec {
        let title = L10n.t("全部电影", "All Movies")
        if let movieLibraryId {
            return ShelfSpec(id: "all-movies", title: title, source: .library(movieLibraryId))
        }
        return ShelfSpec(id: "all-movies", title: title, source: .latest)
    }

    private var latestShelfItems: [JFItem] {
        let resumeIds = Set(resume.map(\.Id))
        let deduped = latest.filter { !resumeIds.contains($0.Id) }
        return Array((deduped.isEmpty ? latest : deduped).prefix(16))
    }

    @ViewBuilder
    private var heroBackdrop: some View {
        GeometryReader { geo in
            if let hero {
                AsyncImage(url: client.heroImageURL(hero)) { phase in
                    if let img = phase.image {
                        img.resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: geo.size.width, height: 980)
                            .scaleEffect(1.02)
                            .overlay(Theme.heroScrim)
                            .overlay(Theme.heroLeadingScrim)
                            .clipped()
                    } else {
                        Theme.background
                    }
                }
                .id(hero.Id)
                .transition(.opacity)
                .animation(.easeInOut(duration: 0.6), value: hero.Id)
            } else {
                Theme.background
            }
        }
        .frame(height: 980)
        .frame(maxWidth: .infinity, alignment: .top)
        .clipped()
        .allowsHitTesting(false)
    }

    // MARK: - Hero 首屏主推区

    private func heroEyebrow(_ hero: JFItem) -> (icon: String, text: String) {
        if let p = hero.UserData?.progress, p > 0.01 {
            if let ep = hero.episodeLabel {
                return ("play.circle.fill", L10n.t("继续观看 · \(ep)", "Continue · \(ep)"))
            }
            return ("play.circle.fill", L10n.t("继续观看 · \(Int(p * 100))%", "Continue · \(Int(p * 100))%"))
        }
        return ("sparkles", hero.itemType == "Series" ? L10n.t("剧集推荐", "Featured Series") : L10n.t("精选推荐", "Featured"))
    }

    private func heroInlineMeta(_ hero: JFItem) -> String? {
        var parts: [String] = []
        if let y = hero.ProductionYear { parts.append(String(y)) }
        if let rt = hero.runtimeText { parts.append(rt) }
        if let ep = hero.episodeLabel, !(hero.UserData?.progress ?? 0 > 0.01) {
            parts.append(ep)
        }
        if let c = hero.CommunityRating {
            parts.append(String(format: "★ %.1f", c))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var heroSection: some View {
        if let hero {
            let eyebrow = heroEyebrow(hero)
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 8) {
                    Image(systemName: eyebrow.icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.opticalBlue)
                    Text(eyebrow.text)
                        .font(.system(size: 17, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textPrimary.opacity(0.92))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .tvGlassCapsule(tint: .black.opacity(0.32))

                Text(hero.SeriesName ?? hero.Name)
                    .font(.system(size: 68, weight: .heavy))
                    .tracking(-1.4)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.62)
                    .frame(maxWidth: 960, alignment: .leading)
                    .shadow(color: .black.opacity(0.65), radius: 24, y: 6)

                HStack(spacing: 12) {
                    if let inline = heroInlineMeta(hero) {
                        Text(inline)
                            .font(.system(size: 20, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                            .shadow(color: .black.opacity(0.75), radius: 8, y: 2)
                    }
                    if let rating = hero.OfficialRating, !rating.isEmpty {
                        Text(rating)
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.textPrimary.opacity(0.88))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(.white.opacity(0.34), lineWidth: 1)
                            )
                    }
                }

                Group {
                    if let overview = hero.Overview, !overview.isEmpty {
                        Text(overview)
                            .font(.system(size: 21))
                            .lineSpacing(4)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                            .shadow(color: .black.opacity(0.65), radius: 14, y: 2)
                    } else {
                        Color.clear.frame(height: 58)
                    }
                }
                .frame(maxWidth: 740, minHeight: 58, alignment: .topLeading)

                HStack(alignment: .center, spacing: 18) {
                    TVGlassContainer(spacing: 16) {
                        HStack(spacing: 16) {
                            Button {
                                if hero.isPlayable {
                                    showingPlayer = hero
                                } else {
                                    selectedDetail = hero
                                }
                            } label: {
                                Label(
                                    hero.isPlayable
                                        ? (hero.UserData?.progress != nil ? L10n.t("继续播放", "Resume") : L10n.t("播放", "Play"))
                                        : (hero.UserData?.progress != nil ? L10n.t("继续观看", "Continue") : L10n.t("立即观看", "Watch Now")),
                                    systemImage: "play.fill"
                                )
                                .font(.system(size: 24, weight: .semibold))
                            }
                            .tvGlassButton(prominent: true)
                            .buttonBorderShape(.capsule)
                            .focused($heroFocus, equals: .play)
                            .prefersDefaultFocus(true, in: heroScope)

                            Button {
                                selectedDetail = hero
                            } label: {
                                Label(L10n.t("详情", "Details"), systemImage: "info.circle")
                                    .font(.system(size: 23, weight: .medium))
                            }
                            .tvGlassButton()
                            .buttonBorderShape(.capsule)
                            .focused($heroFocus, equals: .detail)
                        }
                    }

                    Spacer(minLength: 0)

                    if heroCandidates.count > 1 {
                        HStack(spacing: 8) {
                            ForEach(Array(heroCandidates.prefix(6).enumerated()), id: \.offset) { pair in
                                Capsule()
                                    .fill(pair.offset == heroIndex ? Color.white : .white.opacity(0.28))
                                    .frame(width: pair.offset == heroIndex ? 28 : 7, height: 6)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .tvGlassCapsule(tint: .black.opacity(0.28))
                        .animation(.easeOut(duration: 0.25), value: heroIndex)
                        .allowsHitTesting(false)
                    }
                }
                .padding(.top, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusScope(heroScope)
                .focusSection()
            }
        }
    }

    // MARK: - 横排片单

    /// 继续观看：16:9 Apple TV+ 风格卡片，点击直接续播
    private func resumeShelf(title: String, items: [JFItem]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: 28, weight: .bold))
                .tracking(-0.4)
                .foregroundStyle(Theme.textPrimary)
                .shadow(color: .black.opacity(0.75), radius: 8, y: 2)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 30) {
                    ForEach(items) { item in
                        Button {
                            showingPlayer = item
                        } label: {
                            WidescreenCard(client: client, item: item)
                        }
                        .buttonStyle(PosterButtonStyle(focusScale: 1.05))
                    }
                }
                .padding(.vertical, 24)
                .padding(.horizontal, 6)
            }
            .scrollClipDisabled()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    /// 全部电影：点击进入详情页
    private func moviesShelf(title: String, items: [JFItem], spec: ShelfSpec) -> some View {
        posterShelf(title: title, items: items, spec: spec)
    }

    private func latestShelf(title: String, items: [JFItem], spec: ShelfSpec) -> some View {
        posterShelf(title: title, items: items, spec: spec)
    }

    private func posterShelf(title: String, items: [JFItem], spec: ShelfSpec) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 18) {
                Text(title)
                    .font(.system(size: 28, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(Theme.textPrimary)
                    .shadow(color: .black.opacity(0.75), radius: 8, y: 2)

                NavigationLink {
                    ShelfAllView(client: client, spec: spec)
                } label: {
                    Label(L10n.t("查看全部", "See All"), systemImage: "chevron.right")
                        .font(.system(size: 18, weight: .semibold))
                        .labelStyle(.titleAndIcon)
                }
                .tvGlassButton()
                .buttonBorderShape(.capsule)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Theme.Metrics.rowGap) {
                    ForEach(items) { item in
                        if isFolder(item) {
                            NavigationLink {
                                ItemBrowserView(client: client, item: item)
                            } label: {
                                PosterCard(client: client, item: item)
                            }
                            .buttonStyle(PosterButtonStyle())
                        } else {
                            NavigationLink {
                                DetailView(client: client, item: item)
                            } label: {
                                PosterCard(client: client, item: item)
                            }
                            .buttonStyle(PosterButtonStyle())
                        }
                    }
                }
                .padding(.vertical, 24)
                .padding(.horizontal, 6)
            }
            .scrollClipDisabled()
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
        }
    }

    private func isFolder(_ item: JFItem) -> Bool {
        switch item.itemType {
        case "Folder", "BoxSet", "CollectionFolder": return true
        default: return false
        }
    }

    // MARK: - 占位 / 空态 / 错误态

    private var skeletonSection: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.shelfGap) {
            VStack(alignment: .leading, spacing: 18) {
                bar(widthRatio: 0.48, height: 54, radius: 12)
                HStack(spacing: 12) {
                    bar(width: 92, height: 32, radius: 16)
                    bar(width: 86, height: 32, radius: 16)
                    bar(width: 120, height: 32, radius: 16)
                }
                bar(widthRatio: 0.62, height: 22, radius: 8)
                HStack(spacing: 16) {
                    bar(width: 170, height: 54, radius: 27)
                    bar(width: 132, height: 54, radius: 27)
                }
                .padding(.top, 4)
            }

            VStack(alignment: .leading, spacing: 16) {
                bar(width: 176, height: 28, radius: 8)
                HStack(alignment: .top, spacing: Theme.Metrics.rowGap) {
                    ForEach(0..<6, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                            .fill(Theme.surface)
                            .frame(width: Theme.Metrics.cardWidth,
                                   height: Theme.Metrics.cardWidth * 1.5)
                    }
                }
            }
        }
        .shimmering()
        .allowsHitTesting(false)
    }

    private func bar(width: CGFloat? = nil, widthRatio: CGFloat = 0,
                     height: CGFloat, radius: CGFloat) -> some View {
        GeometryReader { geo in
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Theme.surfaceStrong)
                .frame(width: width ?? geo.size.width * widthRatio, height: height)
        }
        .frame(height: height)
        .frame(maxWidth: widthRatio > 0 ? 900 : nil, alignment: .leading)
    }

    private var emptyState: some View {
        VStack(spacing: 22) {
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(.white.opacity(0.06))
                Image(systemName: "rectangle.stack")
                    .font(.system(size: 42))
                    .foregroundStyle(.white.opacity(0.78))
            }
            .frame(width: 96, height: 96)
            .tvGlassSurface(corner: 26)

            VStack(spacing: 12) {
                Text(L10n.t("这个媒体库还是空的", "Library Is Empty"))
                    .font(.system(size: 30, weight: .bold))
                Text(L10n.t("媒体服务器尚未扫描出可播放影片。确认路径已添加后，在服务端触发媒体库扫描即可。", "No playable items found yet. Verify your library paths and scan your server."))
                    .font(.system(size: 19))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 620)
            }

            Button {
                Task { await load() }
            } label: {
                Text(L10n.t("重新刷新", "Refresh"))
                    .font(.system(size: 20, weight: .semibold))
            }
            .tvGlassButton(prominent: true)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
        .tvGlassSurface(corner: 30)
    }

    private func errorStateView(message: String) -> some View {
        VStack(spacing: 22) {
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(Theme.danger.opacity(0.18))
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 40))
                    .foregroundStyle(Theme.danger)
            }
            .frame(width: 96, height: 96)

            VStack(spacing: 12) {
                Text(L10n.t("连不上服务器", "Cannot Reach Server"))
                    .font(.system(size: 32, weight: .bold))
                Text(message)
                    .font(.system(size: 19))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .frame(maxWidth: 620)
            }

            Button {
                Task { await load() }
            } label: {
                Label(L10n.t("重试连接", "Retry"), systemImage: "arrow.clockwise")
                    .font(.system(size: 21, weight: .semibold))
            }
            .tvGlassButton(prominent: true)
            .padding(.top, 6)
        }
        .padding(48)
        .tvGlassSurface(corner: 32)
    }

    // MARK: - 数据加载

    private func load() async {
        loadError = nil
        loading = true
        defer { loading = false }

        if AppEnvironment.mockMode {
            resume = MockContent.resume
            latest = MockContent.latest
            movies = MockContent.latest
            libraries = MockContent.libraries
            heroCandidates = Array((resume + latest).prefix(5))
            heroIndex = 0
            hero = heroCandidates.first
            return
        }

        do {
            async let r = client.resumeItems(limit: 24)
            async let l = client.latestItems(limit: 24,
                                             includeItemTypes: "Series,Movie,Video")
            async let v = client.libraries()
            let (rr, ll, vv) = try await (r, l, v)

            resume = ContinueWatching.build(from: rr, limit: ContinueWatching.defaultLimit).map(\.item)
            latest = ll
            libraries = vv.filter { $0.itemType == "CollectionFolder" || $0.itemType == "UserView" }

            if let movieLib = vv.first(where: { $0.CollectionType == "movies" }) {
                movieLibraryId = movieLib.Id
                let libMovies = (try? await client.items(parentId: movieLib.Id, limit: 40,
                                                         includeItemTypes: "Movie,Video,BoxSet")) ?? []
                movies = libMovies.isEmpty ? ll.filter { $0.itemType == "Movie" } : libMovies
            } else {
                movieLibraryId = nil
                movies = ll
            }

            var pool: [JFItem] = []
            var seen = Set<String>()
            for item in resume + latest where seen.insert(item.Id).inserted {
                pool.append(item)
            }
            heroCandidates = Array(pool.prefix(5))
            heroIndex = 0
            hero = heroCandidates.first ?? HeroPicker.pick(resume: resume, latest: latest)
        } catch {
            let failure = PlaybackErrorClassifier.classify(error)
            loadError = PlaybackErrorClassifier.displayText(failure)
        }
    }
}

private extension View {
    @ViewBuilder
    func applySoftTopScrollEdgeIfAvailable() -> some View {
        if #available(tvOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }
}
