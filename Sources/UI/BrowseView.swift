import SwiftUI

// MARK: - 文件夹 / 合集浏览

struct ItemBrowserView: View {
    let client: JellyfinClient
    let item: JFItem
    var showCloseButton: Bool = false

    @Environment(\.dismiss) private var dismiss
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    @State private var children: [JFItem] = []
    @State private var loading = true

    private let columns = [GridItem(.adaptive(minimum: Theme.Metrics.cardWidth), spacing: Theme.Metrics.rowGap)]

    var body: some View {
        ZStack(alignment: .topTrailing) {
            AmbientBackdrop()

            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.Name)
                            .font(.system(size: 46, weight: .bold))
                            .tracking(-0.9)
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        if !loading && !children.isEmpty {
                            Text(L10n.t("\(children.count) 项", "\(children.count) items"))
                                .font(.system(size: 17, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(Theme.textSecondary)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 7)
                                .tvGlassCapsule()
                        }
                    }

                    if loading && children.isEmpty {
                        LazyVGrid(columns: columns, spacing: 40) {
                            ForEach(0..<10, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                                    .fill(Theme.surface)
                                    .frame(width: Theme.Metrics.cardWidth, height: Theme.Metrics.cardWidth * 1.5)
                            }
                        }
                        .shimmering()
                    } else if !loading && children.isEmpty {
                        emptyState
                    } else {
                        LazyVGrid(columns: columns, spacing: 40) {
                            ForEach(children) { child in
                                if isFolder(child) {
                                    NavigationLink {
                                        AnyView(ItemBrowserView(client: client, item: child))
                                    } label: {
                                        PosterCard(client: client, item: child)
                                    }
                                    .buttonStyle(PosterButtonStyle())
                                } else {
                                    NavigationLink {
                                        DetailView(client: client, item: child)
                                    } label: {
                                        PosterCard(client: client, item: child)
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
        .task(id: item.Id) { await load() }
    }

    private func isFolder(_ item: JFItem) -> Bool {
        switch item.itemType {
        case "Folder", "BoxSet", "CollectionFolder": return true
        default: return false
        }
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "folder")
                .font(.system(size: 46))
                .foregroundStyle(.white.opacity(0.42))
            Text(L10n.t("这个文件夹里没有可播放的内容", "No Playable Content"))
                .font(.system(size: 24, weight: .bold))
            Text(L10n.t("服务器上该目录可能是空的，或者里面的影片尚未被 Jellyfin 扫描识别。", "This folder may be empty or not yet scanned by your media server."))
                .font(.system(size: 18))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 620)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
        .tvGlassSurface(corner: 28)
    }

    private func load() async {
        loading = true
        defer { loading = false }
        if AppEnvironment.mockMode {
            children = MockContent.latest
            return
        }
        children = (try? await client.items(parentId: item.Id, limit: 200)) ?? []
    }
}
