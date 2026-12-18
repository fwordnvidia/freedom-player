import SwiftUI

// MARK: - 「查看全部」

struct ShelfSpec: Identifiable, Equatable {
    enum Source: Equatable {
        case latest
        case library(String)
    }
    let id: String
    let title: String
    let source: Source
}

struct ShelfAllView: View {
    let client: JellyfinClient
    let spec: ShelfSpec
    var showCloseButton: Bool = false

    @Environment(\.dismiss) private var dismiss
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    @State private var items: [JFItem] = []
    @State private var loading = true

    private let columns = [GridItem(.adaptive(minimum: Theme.Metrics.cardWidth), spacing: Theme.Metrics.rowGap)]

    var body: some View {
        ZStack(alignment: .topTrailing) {
            AmbientBackdrop()

            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(spec.title)
                            .font(.system(size: 46, weight: .bold))
                            .tracking(-0.9)
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        if !loading {
                            Text(L10n.t("\(items.count) 项", "\(items.count) items"))
                                .font(.system(size: 17, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(Theme.textSecondary)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 7)
                                .tvGlassCapsule()
                        }
                    }

                    if loading && items.isEmpty {
                        LazyVGrid(columns: columns, spacing: 40) {
                            ForEach(0..<10, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                                    .fill(Theme.surface)
                                    .frame(width: Theme.Metrics.cardWidth, height: Theme.Metrics.cardWidth * 1.5)
                            }
                        }
                        .shimmering()
                    } else if !loading && items.isEmpty {
                        ContentUnavailableView(L10n.t("这里还没有内容", "Nothing Here Yet"), systemImage: "rectangle.stack",
                                               description: Text(L10n.t("该分类下暂时没有可显示的影片。", "No items available in this category.")))
                            .padding(.top, 80)
                    } else {
                        LazyVGrid(columns: columns, spacing: 40) {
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
                    }
                }
                .padding(.horizontal, Theme.Metrics.pageInset)
                .padding(.top, showCloseButton ? 96 : 44)
                .padding(.bottom, 80)
            }
            .scrollClipDisabled()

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
        .task { await load() }
    }

    private func isFolder(_ item: JFItem) -> Bool {
        switch item.itemType {
        case "Folder", "BoxSet", "CollectionFolder": return true
        default: return false
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        if AppEnvironment.mockMode {
            items = MockContent.latest
            return
        }
        switch spec.source {
        case .latest:
            items = (try? await client.latestItems(limit: 120,
                                                   includeItemTypes: "Series,Movie,Video")) ?? []
        case .library(let id):
            let filtered = (try? await client.items(parentId: id, limit: 300,
                                                    includeItemTypes: "Series,Movie,Video,BoxSet")) ?? []
            items = filtered.isEmpty
                ? ((try? await client.items(parentId: id, limit: 300)) ?? [])
                : filtered
        }
    }
}
