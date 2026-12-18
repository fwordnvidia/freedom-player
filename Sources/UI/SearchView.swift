import SwiftUI

/// 全库搜索（挂载在原生 Search Tab 的 NavigationStack 内）
struct SearchView: View {
    let client: JellyfinClient

    @State private var term = ""
    @State private var localPool: [JFItem] = []
    @State private var poolLoaded = false
    @State private var results: [JFItem] = []
    @State private var searching = false
    @State private var error: String?
    @AppStorage("searchHistory") private var historyRaw = ""
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if let error {
                    Text(error)
                        .font(.system(size: 20))
                        .foregroundStyle(Theme.danger)
                }

                if results.isEmpty {
                    emptyState
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text(L10n.t("搜索结果", "Results"))
                            .font(.system(size: 32, weight: .bold))
                            .tracking(-0.5)
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Text(L10n.t("\(results.count) 项", "\(results.count) items"))
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .tvGlassCapsule()
                    }

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: Theme.Metrics.cardWidth), spacing: Theme.Metrics.rowGap)],
                        spacing: 40
                    ) {
                        ForEach(results) { item in
                            if isFolder(item) {
                                NavigationLink {
                                    ItemBrowserView(client: client, item: item)
                                } label: {
                                    PosterCard(client: client, item: item, highlight: term)
                                }
                                .buttonStyle(PosterButtonStyle())
                            } else {
                                NavigationLink {
                                    DetailView(client: client, item: item)
                                } label: {
                                    PosterCard(client: client, item: item, highlight: term)
                                }
                                .buttonStyle(PosterButtonStyle())
                            }
                        }
                    }
                    .padding(.vertical, 12)
                }
            }
            .padding(.horizontal, Theme.Metrics.pageInset)
            .padding(.top, 30)
            .padding(.bottom, 90)
        }
        .scrollClipDisabled()
        .background(AmbientBackdrop())
        .navigationTitle(L10n.t("搜索", "Search"))
        .searchable(text: $term, prompt: Text(L10n.t("搜索片名、剧名或拼音首字母", "Search titles or initials")))
        .task(id: term) { await debounceSearch() }
        .onAppear {
            if AppEnvironment.mockMode && historyRaw.isEmpty {
                remember("三体")
                remember("Big Buck Bunny")
                remember("Big Buck Bunny")
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VStack(alignment: .leading, spacing: 28) {
                if !history.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text(L10n.t("最近搜索", "Recent Searches"))
                                .font(.system(size: 24, weight: .bold))
                                .foregroundStyle(Theme.textSecondary)
                            Spacer()
                            Button(L10n.t("清空历史", "Clear History")) {
                                historyRaw = ""
                            }
                            .tvGlassButton()
                            .buttonBorderShape(.capsule)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .focusSection()

                        ScrollView(.horizontal, showsIndicators: false) {
                            TVGlassContainer(spacing: 14) {
                                HStack(spacing: 14) {
                                    ForEach(history, id: \.self) { q in
                                        Button {
                                            term = q
                                        } label: {
                                            Label(q, systemImage: "clock.arrow.circlepath")
                                                .font(.system(size: 20, weight: .medium))
                                        }
                                        .tvGlassButton()
                                        .buttonBorderShape(.capsule)
                                    }
                                }
                            }
                            .padding(.vertical, 8)
                            .padding(.horizontal, 4)
                        }
                        .scrollClipDisabled()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .focusSection()
                    }
                }
                hint(L10n.t("输入片名、剧名或拼音首字母开始搜索", "Enter a movie or show title to search"), systemImage: "sparkle.magnifyingglass")
            }
        } else if !searching {
            hint(L10n.t("没有匹配「\(term)」的条目", "No matches for \"\(term)\""), systemImage: "questionmark.folder")
        } else {
            VStack(spacing: 16) {
                ProgressView().scaleEffect(1.3)
                Text(L10n.t("搜索中…", "Searching…"))
                    .font(.system(size: 22))
                    .foregroundStyle(Theme.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 110)
        }
    }

    private func hint(_ text: String, systemImage: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: systemImage)
                .font(.system(size: 46))
                .foregroundStyle(Theme.opticalBlue.opacity(0.85))
            Text(text)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: 640)
        .padding(.vertical, 48)
        .padding(.horizontal, 40)
        .tvGlassSurface(corner: 28)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 56)
    }

    private func isFolder(_ item: JFItem) -> Bool {
        switch item.itemType {
        case "Folder", "BoxSet", "CollectionFolder": return true
        default: return false
        }
    }

    // MARK: - 行为

    private func debounceSearch() async {
        error = nil
        guard let q = SearchRanking.normalize(term) else {
            results = []
            searching = false
            return
        }
        searching = true
        try? await Task.sleep(nanoseconds: UInt64(SearchRanking.debounceSeconds * 1_000_000_000))
        guard !Task.isCancelled else { return }

        if AppEnvironment.mockMode {
            var pool: [JFItem] = []
            var seen = Set<String>()
            for item in MockContent.resume + MockContent.latest where seen.insert(item.Id).inserted {
                pool.append(item)
            }
            let lower = q.lowercased()
            let direct = pool.filter { $0.Name.lowercased().contains(lower) }
            let pinyin = PinyinSearch.isAsciiLetters(PinyinSearch.normalize(q))
                ? PinyinSearch.filter(pool, query: q)
                : []
            var merged: [JFItem] = []
            var mergedSeen = Set<String>()
            for item in direct + pinyin where mergedSeen.insert(item.Id).inserted {
                merged.append(item)
            }
            results = SearchRanking.rank(merged)
            searching = false
            return
        }

        do {
            async let remoteHits = client.search(term: q)
            let local = PinyinSearch.isAsciiLetters(PinyinSearch.normalize(q))
                ? PinyinSearch.filter(await ensurePool(), query: q)
                : []

            let hits = (try? await remoteHits) ?? []
            guard !Task.isCancelled else { return }

            var merged: [JFItem] = []
            var seen = Set<String>()
            for item in local + hits where seen.insert(item.Id).inserted {
                merged.append(item)
            }
            results = SearchRanking.rank(merged)
            if !results.isEmpty { remember(q) }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            results = []
        }
        searching = false
    }

    private func ensurePool() async -> [JFItem] {
        if poolLoaded { return localPool }
        poolLoaded = true
        let pool = (try? await client.allVideos(limit: 400)) ?? []
        localPool = pool
        return pool
    }

    // MARK: - 搜索历史

    private var history: [String] {
        guard let data = historyRaw.data(using: .utf8),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return list
    }

    private func remember(_ q: String) {
        var list = history.filter { $0 != q }
        list.insert(q, at: 0)
        if list.count > 8 { list = Array(list.prefix(8)) }
        guard let data = try? JSONEncoder().encode(list),
              let text = String(data: data, encoding: .utf8) else { return }
        historyRaw = text
    }
}
