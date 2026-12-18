import AVFoundation
import SwiftUI

@main
struct TVPlayerApp: App {
    @StateObject private var session = SessionStore()

    init() {
        ImageCachePolicy.install()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
        }
    }
}

/// 会话：记住服务器地址与 token，重启后免登录
@MainActor
final class SessionStore: ObservableObject {
    @Published var client: JellyfinClient?
    @Published var isLoggedIn = false
    @Published var standaloneMode = false

    @AppStorage("serverURL") var serverURL: String = ""
    @AppStorage("lastUsername") var lastUsername: String = ""
    @AppStorage("serverFlavor") var serverFlavorRaw: String = JellyfinEndpoints.ServerFlavor.jellyfin.rawValue
    @Published private(set) var token: String = ""
    @Published private(set) var userId: String = ""
    @Published var authNotice: String?
    let tokens: TokenStore = KeychainTokenStore()

    var activeFlavor: JellyfinEndpoints.ServerFlavor {
        get { JellyfinEndpoints.ServerFlavor(rawValue: serverFlavorRaw) ?? .jellyfin }
        set { serverFlavorRaw = newValue.rawValue }
    }

    init() {
        let defaults = UserDefaults.standard
        TokenMigration.run(from: defaults.dictionaryRepresentation(),
                           to: tokens, keys: ["token", "userId"])
        defaults.removeObject(forKey: "token")
        defaults.removeObject(forKey: "userId")

        token = tokens.string(forKey: "token") ?? ""
        userId = tokens.string(forKey: "userId") ?? ""
        if !token.isEmpty, let url = URL(string: serverURL) {
            let c = JellyfinClient(baseURL: url, flavor: activeFlavor)
            c.restore(token: token, userId: userId)
            client = c
            isLoggedIn = true
            watchAuth(of: c)
        }

        #if DEBUG
        // 仅 Debug 自动化联调：运行时环境变量注入服务器与 token，不写入 UserDefaults / Keychain。
        if let server = AppEnvironment.debugServerURL,
           let debugToken = AppEnvironment.debugToken,
           let url = URL(string: server) {
            let c = JellyfinClient(baseURL: url, flavor: .jellyfin)
            c.restore(token: debugToken, userId: AppEnvironment.debugUserId ?? "")
            serverURL = server
            client = c
            isLoggedIn = true
            standaloneMode = false
            watchAuth(of: c)
        }
        #endif
    }

    private func watchAuth(of c: JellyfinClient) {
        c.onUnauthorized = { [weak self] in
            self?.handleUnauthorized()
        }
    }

    private func handleUnauthorized() {
        guard isLoggedIn else { return }
        signOut()
        authNotice = L10n.t("登录已失效（服务器不认这个凭据了），请重新登录", "Session expired. Please sign in again.")
    }

    private func persist(token newToken: String, userId newUserId: String) {
        token = newToken
        userId = newUserId
        tokens.set(newToken, forKey: "token")
        tokens.set(newUserId, forKey: "userId")
    }

    func signIn(server: String,
                user: String,
                password: String,
                flavor: JellyfinEndpoints.ServerFlavor? = nil) async throws {
        let trimmedServer = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = user.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedServer) else { throw URLError(.badURL) }
        let chosenFlavor = flavor ?? activeFlavor
        let c = JellyfinClient(baseURL: url, flavor: chosenFlavor)
        watchAuth(of: c)
        try await c.login(username: trimmedUser, password: password)
        activeFlavor = chosenFlavor
        client = c
        isLoggedIn = true
        standaloneMode = false
        serverURL = trimmedServer
        lastUsername = trimmedUser
        persist(token: c.currentToken, userId: c.currentUserId)
        authNotice = nil
    }

    func quickConnectSignIn(server: String, onCode: @escaping @MainActor (String) -> Void) async throws {
        let trimmedServer = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedServer) else { throw URLError(.badURL) }
        let c = JellyfinClient(baseURL: url, flavor: .jellyfin)
        watchAuth(of: c)
        let initiate = try await c.quickConnectInitiate()
        onCode(initiate.Code)
        let ok = try await c.awaitQuickConnect(initiate)
        guard ok else {
            throw NSError(domain: "QuickConnect", code: 408,
                          userInfo: [NSLocalizedDescriptionKey: L10n.t("等待确认超时，重新试一次", "Quick Connect timed out. Please try again.")])
        }
        activeFlavor = .jellyfin
        client = c
        isLoggedIn = true
        standaloneMode = false
        serverURL = trimmedServer
        persist(token: c.currentToken, userId: c.currentUserId)
        authNotice = nil
    }

    func enterStandaloneMode() {
        standaloneMode = true
        authNotice = nil
    }

    func leaveStandaloneMode() {
        standaloneMode = false
    }

    func signOut() {
        client = nil
        isLoggedIn = false
        standaloneMode = false
        tokens.remove("token")
        tokens.remove("userId")
        token = ""
        userId = ""
    }
}

/// 顶部导航栏目
enum RootTab: String, CaseIterable, Identifiable, Hashable {
    case home, library, sources, search, settings
    var id: String { rawValue }
}

struct RootView: View {
    @EnvironmentObject private var session: SessionStore
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue

    var body: some View {
        #if DEBUG
        if let debugItemID = AppEnvironment.debugAutoplayItemID,
           session.isLoggedIn, let client = session.client {
            DebugAutoplayView(client: client, itemID: debugItemID)
        } else {
            regularRoot
        }
        #else
        regularRoot
        #endif
    }

    @ViewBuilder
    private var regularRoot: some View {
        if let testURL = AppEnvironment.testDirectURL {
            PlayerView(directItem: DirectPlayItem.fromRemoteFile(
                sourceId: "e2e-test",
                sourceKind: .directURL,
                fileName: testURL.lastPathComponent.isEmpty ? "test.mkv" : testURL.lastPathComponent,
                fileURL: testURL,
                folderTitle: L10n.t("直连测试", "Direct Playback")
            ))
        } else if AppEnvironment.mockMode {
            MockRootView()
        } else if session.isLoggedIn, let client = session.client {
            MainTabView(client: client)
        } else if session.standaloneMode {
            StandaloneTabView()
        } else {
            LoginView()
        }
    }
}

#if DEBUG
/// Debug 自动化直达播放页：只由 `FP_DEBUG_AUTOPLAY_ITEM_ID` 触发。
/// token 只来自进程环境变量；若未提供 userId，则通过 `/Users/Me` 解析。
@MainActor
private struct DebugAutoplayView: View {
    let client: JellyfinClient
    let itemID: String

    @State private var item: JFItem?
    @State private var failure: String?

    var body: some View {
        Group {
            if let item {
                PlayerView(client: client, item: item)
            } else if let failure {
                VStack(spacing: 16) {
                    Text("Debug autoplay failed")
                        .font(.title2.bold())
                    Text(failure)
                        .font(.body)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .padding(60)
                .background(Color.black)
            } else {
                ProgressView()
                    .background(Color.black)
            }
        }
        .task(id: itemID) {
            await load()
        }
    }

    private func load() async {
        do {
            _ = try await client.resolveCurrentUserId()
            let fetched = try await client.item(itemID)
            item = fetched
            AetherPlaybackController.emitDiagSync("debugAutoplay item=\(itemID) name=\(fetched.Name)")
        } catch {
            failure = error.localizedDescription
            AetherPlaybackController.emitDiagSync("debugAutoplay failed: \(error.localizedDescription)")
        }
    }
}
#endif

/// 主导航容器：tvOS 26 原生悬浮 Liquid Glass TabView + 独立 Search Tab
struct MainTabView: View {
    let client: JellyfinClient
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    @State private var tab: RootTab

    init(client: JellyfinClient, initialTab: RootTab = .home) {
        self.client = client
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        if #available(tvOS 18.0, *) {
            TabView(selection: $tab) {
                Tab(L10n.t("首页", "Home"), systemImage: "house.fill", value: RootTab.home) {
                    NavigationStack { HomeView(client: client) }
                }
                Tab(L10n.t("媒体库", "Library"), systemImage: "square.stack.fill", value: RootTab.library) {
                    NavigationStack { LibraryView(client: client) }
                }
                Tab(L10n.t("文件源", "Sources"), systemImage: "folder.fill", value: RootTab.sources) {
                    NavigationStack { MediaSourcesView() }
                }
                Tab(L10n.t("设置", "Settings"), systemImage: "gearshape.fill", value: RootTab.settings) {
                    NavigationStack { SettingsView() }
                }
                Tab(L10n.t("搜索", "Search"), systemImage: "magnifyingglass", value: RootTab.search, role: .search) {
                    NavigationStack { SearchView(client: client) }
                }
            }
        } else {
            TabView(selection: $tab) {
                NavigationStack { HomeView(client: client) }
                    .tabItem { Label(L10n.t("首页", "Home"), systemImage: "house.fill") }
                    .tag(RootTab.home)
                NavigationStack { LibraryView(client: client) }
                    .tabItem { Label(L10n.t("媒体库", "Library"), systemImage: "square.stack.fill") }
                    .tag(RootTab.library)
                NavigationStack { MediaSourcesView() }
                    .tabItem { Label(L10n.t("文件源", "Sources"), systemImage: "folder.fill") }
                    .tag(RootTab.sources)
                NavigationStack { SearchView(client: client) }
                    .tabItem { Label(L10n.t("搜索", "Search"), systemImage: "magnifyingglass") }
                    .tag(RootTab.search)
                NavigationStack { SettingsView() }
                    .tabItem { Label(L10n.t("设置", "Settings"), systemImage: "gearshape.fill") }
                    .tag(RootTab.settings)
            }
        }
    }
}

/// 独立无服务器模式（WebDAV / SMB / 直链直连）
struct StandaloneTabView: View {
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    @State private var tab: RootTab = .sources

    var body: some View {
        if #available(tvOS 18.0, *) {
            TabView(selection: $tab) {
                Tab(L10n.t("文件源", "Sources"), systemImage: "folder.fill", value: RootTab.sources) {
                    NavigationStack { MediaSourcesView(showsStandaloneReturnToLogin: true) }
                }
                Tab(L10n.t("设置", "Settings"), systemImage: "gearshape.fill", value: RootTab.settings) {
                    NavigationStack { SettingsView() }
                }
            }
        } else {
            TabView(selection: $tab) {
                NavigationStack { MediaSourcesView(showsStandaloneReturnToLogin: true) }
                    .tabItem { Label(L10n.t("文件源", "Sources"), systemImage: "folder.fill") }
                    .tag(RootTab.sources)
                NavigationStack { SettingsView() }
                    .tabItem { Label(L10n.t("设置", "Settings"), systemImage: "gearshape.fill") }
                    .tag(RootTab.settings)
            }
        }
    }
}

/// 模拟器/CI 截图专用根视图（只在 TVPLAYER_MOCK=1 时可达）
struct MockRootView: View {
    private let client = JellyfinClient(baseURL: URL(string: "http://127.0.0.1:9")!,
                                        deviceId: "mock")

    var body: some View {
        switch AppEnvironment.mockScreen {
        case "login":
            LoginView()
        case "library":
            MainTabView(client: client, initialTab: .library)
        case "sources":
            MainTabView(client: client, initialTab: .sources)
        case "search":
            MainTabView(client: client, initialTab: .search)
        case "settings":
            MainTabView(client: client, initialTab: .settings)
        case "detail":
            NavigationStack {
                DetailView(client: client, item: MockContent.resume[0])
            }
        case "player":
            PlayerView(
                client: client,
                item: MockContent.episode(
                    "e-1-8", "Big Buck Bunny",
                    season: 1, number: 8,
                    name: "第八集 · 林间回响",
                    progress: 0.48
                )
            )
        case "health":
            AudioVideoHealthPanelView()
        case "about":
            AboutOpenSourceView()
        default:
            MainTabView(client: client, initialTab: .home)
        }
    }
}

// MARK: - 登录页

struct LoginView: View {
    @EnvironmentObject private var session: SessionStore
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    @State private var server = ""
    @State private var user = ""
    @State private var password = ""
    @State private var flavor: JellyfinEndpoints.ServerFlavor = .jellyfin
    @State private var busy = false
    @State private var error: String?
    @State private var qcCode: String?
    @State private var qcBusy = false
    @State private var qcTask: Task<Void, Never>?
    @State private var showingAbout = false

    private enum LoginFocus: Hashable { case server, user, password, signIn, quickConnect, standalone, cancelQC }
    @FocusState private var focus: LoginFocus?

    private var canSubmit: Bool {
        !busy
            && !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack {
            PrebakedLoginStageView()
                .ignoresSafeArea()

            HStack(alignment: .center, spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Freedom Player")
                        .font(.system(size: 58, weight: .bold))
                        .tracking(-1.2)
                        .foregroundStyle(Theme.textPrimary)
                        .shadow(color: .black.opacity(0.55), radius: 22, y: 6)

                    Text(L10n.t("不挑服务器算力，不逼你在“原盘杜比音画”与“满血特效字幕”之间二选一。",
                                "No server muscle required. No trade-off between lossless Dolby A/V and full-fidelity effect subtitles."))
                        .font(.system(size: 22, weight: .semibold))
                        .lineSpacing(4)
                        .foregroundStyle(Color(red: 1.0, green: 0.84, blue: 0.58))
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(spacing: 8) {
                        WelcomeFeatureCard(
                            icon: "arrow.triangle.branch",
                            title: L10n.t("三引擎智能接力", "Three engines, one remote"),
                            detail: L10n.t("4K 蓝光原盘自动走 Aether，点亮电视原生杜比视界与全景声；复杂特效字幕番剧可切 MPV (libass)；日常流媒体走系统 AVPlayer 秒播。",
                                           "Aether handles 4K UHD remuxes for native Dolby Vision and Atmos; MPV (libass) restores heavy effect subtitles; AVPlayer plays everyday streams instantly.")
                        )
                        WelcomeFeatureCard(
                            icon: "bolt.horizontal.fill",
                            title: L10n.t("零转码直连原盘", "Direct play, zero transcode"),
                            detail: L10n.t("解码、杜比视界 P7 转换与 TrueHD 7.1.4 全景声渲染都在 Apple TV 本地完成，服务器只需传文件。轻量 NAS 也能跑满 80Mbps。",
                                           "Decoding, DV P7 conversion and TrueHD 7.1.4 rendering happen on Apple TV. Your server only sends the file — even a light NAS can sustain 80Mbps.")
                        )
                        WelcomeFeatureCard(
                            icon: "tv.fill",
                            title: L10n.t("全代际 Apple TV 自适应", "Tuned for every Apple TV 4K"),
                            detail: L10n.t("从 2017 初代 Apple TV 4K（A10X）到最新款 A15，自动匹配最优音画管线，开箱即稳，无需折腾参数。",
                                           "From the 2017 Apple TV 4K (A10X) to the latest A15 model, Freedom Player picks the right audio/video pipeline automatically.")
                        )
                    }
                    .padding(.top, 2)

                    HStack(spacing: 12) {
                        Button {
                            appLanguageRaw = L10n.isEnglish ? AppLanguage.zhHans.rawValue : AppLanguage.en.rawValue
                        } label: {
                            Label(L10n.isEnglish ? "中文 / EN" : "EN / 中文", systemImage: "globe")
                                .font(.system(size: 16, weight: .semibold))
                        }
                        .tvGlassButton()
                        .buttonBorderShape(.capsule)

                        Button {
                            showingAbout = true
                        } label: {
                            Label(L10n.t("关于与开源致谢", "About & Open Source"), systemImage: "info.circle")
                                .font(.system(size: 16, weight: .semibold))
                        }
                        .tvGlassButton()
                        .buttonBorderShape(.capsule)
                    }
                    .padding(.top, 2)
                }
                .padding(.vertical, 24)
                .padding(.horizontal, 26)
                .frame(width: 660, alignment: .leading)
                .loginTintedGlass(beamOn: .trailing, corner: 30)

                Spacer(minLength: 300)

                VStack(alignment: .leading, spacing: 14) {
                    if let notice = session.authNotice {
                        Label(notice, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    TVGlassContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            ForEach([JellyfinEndpoints.ServerFlavor.jellyfin, .emby], id: \.self) { f in
                                let selected = flavor == f
                                Button {
                                    flavor = f
                                } label: {
                                    Text(f == .jellyfin ? "Jellyfin" : "Emby")
                                        .font(.system(size: 16, weight: selected ? .bold : .medium))
                                        .frame(maxWidth: .infinity)
                                }
                                .tvGlassButton(prominent: selected)
                                .buttonBorderShape(.capsule)
                            }
                        }
                    }
                    .focusSection()

                    labeledField(L10n.t("服务器地址", "Server URL"), systemImage: "server.rack") {
                        TextField("http://media.example:8096", text: $server)
                            .font(.system(size: 21))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .focused($focus, equals: .server)
                    }

                    labeledField(L10n.t("用户名", "Username"), systemImage: "person") {
                        TextField(L10n.t("输入用户名", "Enter username"), text: $user)
                            .font(.system(size: 21))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .focused($focus, equals: .user)
                    }

                    labeledField(L10n.t("密码（若无密码可留空）", "Password (optional)"), systemImage: "lock") {
                        SecureField(L10n.t("输入密码", "Enter password"), text: $password)
                            .font(.system(size: 21))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .focused($focus, equals: .password)
                    }

                    if let error {
                        Text(error)
                            .font(.system(size: 17))
                            .foregroundStyle(Theme.danger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if let qcCode {
                        VStack(spacing: 14) {
                            Text(L10n.t("请在手机或电脑的 Jellyfin 网页里确认验证码", "Confirm this code in Jellyfin on your phone or browser"))
                                .font(.system(size: 19))
                                .foregroundStyle(Theme.textSecondary)
                                .multilineTextAlignment(.center)
                            Text(qcCode)
                                .font(.system(size: 64, weight: .heavy, design: .monospaced))
                                .tracking(10)
                                .foregroundStyle(.white)
                            Text(L10n.t("等待确认中（最多 5 分钟）", "Waiting for approval (up to 5 min)"))
                                .font(.system(size: 17))
                                .foregroundStyle(Theme.textTertiary)
                            Button {
                                cancelQuickConnect()
                            } label: {
                                Text(L10n.t("取消 Quick Connect", "Cancel Quick Connect"))
                                    .font(.system(size: 20, weight: .medium))
                                    .frame(maxWidth: .infinity)
                            }
                            .tvGlassButton()
                            .buttonBorderShape(.capsule)
                            .focused($focus, equals: .cancelQC)
                            .padding(.top, 4)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    } else {
                        TVGlassContainer(spacing: 12) {
                            VStack(spacing: 12) {
                                Button {
                                    Task { await signIn() }
                                } label: {
                                    HStack(spacing: 10) {
                                        if busy { ProgressView().scaleEffect(0.75) }
                                        Text(busy ? L10n.t("登录中…", "Signing in…") : L10n.t("登录", "Sign In"))
                                            .font(.system(size: 23, weight: .semibold))
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .tvGlassButton(prominent: true)
                                .buttonBorderShape(.capsule)
                                .focused($focus, equals: .signIn)
                                .disabled(!canSubmit)

                                if flavor == .jellyfin {
                                    Button {
                                        startQuickConnect()
                                    } label: {
                                        HStack(spacing: 10) {
                                            if qcBusy { ProgressView().scaleEffect(0.7) }
                                            Text(qcBusy ? L10n.t("正在申请验证码…", "Requesting code…") : L10n.t("用 Quick Connect 登录", "Sign In with Quick Connect"))
                                                .font(.system(size: 19, weight: .medium))
                                        }
                                        .frame(maxWidth: .infinity)
                                    }
                                    .tvGlassButton()
                                    .buttonBorderShape(.capsule)
                                    .focused($focus, equals: .quickConnect)
                                    .disabled(qcBusy || busy)
                                }

                                Button {
                                    session.enterStandaloneMode()
                                } label: {
                                    Label(L10n.t("WebDAV / SMB / 直链", "WebDAV / SMB / Direct URL"), systemImage: "folder")
                                        .font(.system(size: 18, weight: .medium))
                                        .frame(maxWidth: .infinity)
                                }
                                .tvGlassButton()
                                .buttonBorderShape(.capsule)
                                .focused($focus, equals: .standalone)
                                .disabled(busy || qcBusy)
                            }
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(30)
                .frame(width: 488)
                .loginTintedGlass(beamOn: .leading, corner: 32)
            }
            .padding(.horizontal, 52)
        }
        .onAppear {
            if server.isEmpty { server = session.serverURL }
            if user.isEmpty { user = session.lastUsername }
            flavor = session.activeFlavor
            if focus == nil {
                focus = password.isEmpty ? .password : .signIn
            }
        }
        .onDisappear {
            qcTask?.cancel()
            qcTask = nil
        }
        .fullScreenCover(isPresented: $showingAbout) {
            AboutOpenSourceView()
        }
    }

    private func featurePill(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.system(size: 15, weight: .semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(Theme.textPrimary.opacity(0.9))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .tvGlassCapsule()
    }

    private func labeledField<Field: View>(_ title: String, systemImage: String, @ViewBuilder field: () -> Field) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, 4)
            field()
        }
    }

    private func signIn() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await session.signIn(server: server, user: user, password: password, flavor: flavor)
        } catch {
            let ns = error as NSError
            if ns.code == 401 || error.localizedDescription.contains("401") {
                self.error = L10n.t("用户名或密码不正确，请检查后重试", "Incorrect username or password. Please check and retry.")
            } else {
                self.error = error.localizedDescription
            }
        }
    }

    private func startQuickConnect() {
        qcTask?.cancel()
        qcBusy = true
        error = nil
        qcTask = Task {
            defer { qcBusy = false }
            do {
                try await session.quickConnectSignIn(server: server) { code in
                    qcCode = code
                    focus = .cancelQC
                }
            } catch is CancellationError {
                qcCode = nil
            } catch {
                qcCode = nil
                self.error = error.localizedDescription
            }
        }
    }

    private func cancelQuickConnect() {
        qcTask?.cancel()
        qcTask = nil
        qcCode = nil
        qcBusy = false
        focus = .quickConnect
    }
}

// MARK: - 登录页预烘焙 3700K 光束玉兰舞台 & 有色玻璃折射容器

private struct PrebakedLoginStageView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var player: AVPlayer?

    private static let cachedVideoURL: URL? = {
        guard let dataAsset = NSDataAsset(name: "LoginBloomVideo") else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tvplayer-login-bloom.mp4")
        try? dataAsset.data.write(to: url, options: .atomic)
        return url
    }()

    var body: some View {
        ZStack {
            Image(reduceMotion ? "LoginBackdropFinal" : "LoginBackdropBud")
                .resizable()
                .scaledToFill()

            if !reduceMotion, let player {
                PrebakedBloomPlayerLayer(player: player)
                    .allowsHitTesting(false)
            }
        }
        .onAppear {
            guard !reduceMotion, player == nil, let url = Self.cachedVideoURL else { return }
            let item = AVPlayerItem(url: url)
            let p = AVPlayer(playerItem: item)
            p.actionAtItemEnd = .pause
            p.isMuted = true
            self.player = p
            p.play()
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }
}

private struct PrebakedBloomPlayerLayer: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> StagePlayerUIView {
        let v = StagePlayerUIView()
        v.playerLayer.player = player
        return v
    }

    func updateUIView(_ uiView: StagePlayerUIView, context: Context) {
        uiView.playerLayer.player = player
    }

    final class StagePlayerUIView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = false
            backgroundColor = .clear
            playerLayer.backgroundColor = UIColor.clear.cgColor
            playerLayer.videoGravity = .resizeAspectFill
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            playerLayer.frame = bounds
        }
    }
}

private struct LoginTintedGlassModifier: ViewModifier {
    let beamOn: HorizontalEdge
    let corner: CGFloat

    private var startEdge: UnitPoint {
        beamOn == .leading ? .topLeading : .topTrailing
    }

    private var endEdge: UnitPoint {
        beamOn == .leading ? .bottomTrailing : .bottomLeading
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        return content
            // 有色玻璃面板：烟熏暖棕黑曜石底座，靠近光束一侧透出柔和 3700K 琥珀微光
            .background(
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(
                        LinearGradient(
                            stops: [
                                .init(color: Color(red: 0.30, green: 0.20, blue: 0.13).opacity(0.42), location: 0.0),
                                .init(color: Color(red: 0.13, green: 0.10, blue: 0.09).opacity(0.62), location: 0.48),
                                .init(color: Color(red: 0.07, green: 0.06, blue: 0.06).opacity(0.76), location: 1.0)
                            ],
                            startPoint: startEdge,
                            endPoint: endEdge
                        )
                    )
                }
            )
            // 半透明玻璃边框 + 3700K 光束折射边缘色散高光
            .overlay(
                ZStack {
                    shape.strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: Color(red: 1.0, green: 0.89, blue: 0.75).opacity(0.76), location: 0.0),
                                .init(color: Color(red: 1.0, green: 0.78, blue: 0.54).opacity(0.36), location: 0.28),
                                .init(color: Color.white.opacity(0.18), location: 0.62),
                                .init(color: Color.white.opacity(0.07), location: 1.0)
                            ],
                            startPoint: startEdge,
                            endPoint: endEdge
                        ),
                        lineWidth: 1.5
                    )
                    RoundedRectangle(cornerRadius: corner - 1.5, style: .continuous)
                        .inset(by: 1.5)
                        .strokeBorder(
                            LinearGradient(
                                stops: [
                                    .init(color: Color(red: 1.0, green: 0.80, blue: 0.58).opacity(0.32), location: 0.0),
                                    .init(color: Color(red: 0.68, green: 0.84, blue: 1.0).opacity(0.12), location: 0.45),
                                    .init(color: Color.clear, location: 1.0)
                                ],
                                startPoint: startEdge,
                                endPoint: endEdge
                            ),
                            lineWidth: 1.0
                        )
                }
            )
            .clipShape(shape)
            .shadow(color: Color(red: 1.0, green: 0.72, blue: 0.44).opacity(0.14), radius: 22, y: 2)
            .shadow(color: .black.opacity(0.45), radius: 28, y: 14)
    }
}

private extension View {
    func loginTintedGlass(beamOn: HorizontalEdge, corner: CGFloat) -> some View {
        modifier(LoginTintedGlassModifier(beamOn: beamOn, corner: corner))
    }
}

// MARK: - 媒体库总览

struct LibraryView: View {
    let client: JellyfinClient
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    @State private var libraries: [JFItem] = []
    @State private var loading = true
    @State private var loadError: String?

    private var gridColumns: [GridItem] {
        let count = (libraries.count == 3 || libraries.count >= 5) ? 3 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 34), count: count)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .firstTextBaseline) {
                    Text(L10n.t("全部媒体库", "Libraries"))
                        .font(.system(size: 46, weight: .bold))
                        .tracking(-0.9)
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                    if !libraries.isEmpty {
                        Text(L10n.t("\(libraries.count) 个媒体库", "\(libraries.count) libraries"))
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .tvGlassCapsule()
                    }
                }

                if loading && libraries.isEmpty {
                    LazyVGrid(columns: gridColumns, spacing: 34) {
                        ForEach(0..<4, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: Theme.radiusL, style: .continuous)
                                .fill(Theme.surface)
                                .frame(height: 290)
                        }
                    }
                    .shimmering()
                } else if let loadError, libraries.isEmpty {
                    VStack(spacing: 18) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 44))
                            .foregroundStyle(Theme.danger)
                        Text(L10n.t("无法加载媒体库", "Cannot Load Libraries"))
                            .font(.system(size: 28, weight: .bold))
                        Text(loadError)
                            .font(.system(size: 19))
                            .foregroundStyle(Theme.textSecondary)
                        Button(L10n.t("重试", "Retry")) { Task { await load() } }
                            .tvGlassButton(prominent: true)
                            .buttonBorderShape(.capsule)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 90)
                    .tvGlassSurface(corner: 28)
                } else if libraries.isEmpty {
                    ContentUnavailableView(L10n.t("暂无媒体库", "No Libraries"), systemImage: "square.stack",
                                           description: Text(L10n.t("请确认服务器已创建媒体库并对当前用户可见。", "Verify libraries exist on your server and are visible to this user.")))
                        .padding(.top, 80)
                } else {
                    LazyVGrid(columns: gridColumns, spacing: 34) {
                        ForEach(libraries) { lib in
                            NavigationLink {
                                GridView(client: client, library: lib)
                            } label: {
                                LibraryTile(client: client, library: lib)
                            }
                            .buttonStyle(PosterButtonStyle(focusScale: 1.04))
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.Metrics.pageInset)
            .padding(.top, 118)
            .padding(.bottom, 90)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollClipDisabled()
        .background(AmbientBackdrop())
        .task { await load() }
    }

    private func load() async {
        loading = true
        loadError = nil
        defer { loading = false }
        if AppEnvironment.mockMode {
            libraries = MockContent.libraries.filter(\.isSupportedVideoLibrary)
            return
        }
        do {
            libraries = try await client.libraries().filter(\.isSupportedVideoLibrary)
        } catch {
            loadError = PlaybackErrorClassifier.displayText(PlaybackErrorClassifier.classify(error))
        }
    }
}

struct LibraryTile: View {
    let client: JellyfinClient
    let library: JFItem

    @Environment(\.isFocused) private var isFocused
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            GeometryReader { geo in
                AsyncImage(url: client.imageURL(itemId: library.Id, type: "Primary",
                                                tag: library.ImageTags?.Primary, maxWidth: 960)) { phase in
                    if let img = phase.image {
                        img.resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    } else {
                        LinearGradient(
                            colors: [Color(red: 0.14, green: 0.16, blue: 0.21),
                                     Color(red: 0.06, green: 0.07, blue: 0.10)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: librarySymbol)
                                .font(.system(size: 62, weight: .light))
                                .foregroundStyle(.white.opacity(0.14))
                                .padding(30)
                        }
                    }
                }
            }

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.22),
                    .init(color: .black.opacity(0.56), location: 0.68),
                    .init(color: .black.opacity(0.86), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(library.Name)
                        .font(.system(size: 32, weight: .bold))
                        .tracking(-0.5)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .shadow(color: .black.opacity(0.75), radius: 8, y: 2)
                    Text(libraryHint)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary.opacity(0.92))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 5)
                        .tvGlassCapsule(tint: .black.opacity(0.35))
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white.opacity(isFocused ? 1.0 : 0.72))
                    .frame(width: 42, height: 42)
                    .tvGlassCircle(prominent: isFocused, interactive: false)
            }
            .padding(26)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 290)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusL, style: .continuous))
        .tvFocusRing(isFocused, radius: Theme.radiusL)
    }

    private enum LibraryKind { case tv, movie, other }

    private var libraryKind: LibraryKind {
        let ct = (library.CollectionType ?? "").lowercased()
        let name = library.Name.lowercased()
        if ct == "tvshows" || name.contains("tv") || name.contains("show") || name.contains("剧") { return .tv }
        if ct == "movies" || name.contains("movie") || name.contains("电影") { return .movie }
        return .other
    }

    private var libraryHint: String {
        switch libraryKind {
        case .tv: return L10n.t("剧集", "TV Shows")
        case .movie: return L10n.t("电影", "Movies")
        case .other: return L10n.t("媒体库", "Library")
        }
    }

    private var librarySymbol: String {
        switch libraryKind {
        case .tv: return "tv.fill"
        case .movie: return "film.stack.fill"
        case .other: return "square.stack.fill"
        }
    }
}

// MARK: - 库内网格

struct GridView: View {
    let client: JellyfinClient
    let library: JFItem
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    @State private var items: [JFItem] = []
    @State private var loading = true

    private func isFolder(_ item: JFItem) -> Bool {
        switch item.itemType {
        case "Folder", "BoxSet", "CollectionFolder": return true
        default: return false
        }
    }

    private var gridContent: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Theme.Metrics.cardWidth), spacing: Theme.Metrics.rowGap)],
                  spacing: 40) {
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
        .padding(.top, 6)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(alignment: .firstTextBaseline) {
                    Text(library.Name)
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
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Theme.Metrics.cardWidth), spacing: Theme.Metrics.rowGap)],
                              spacing: 40) {
                        ForEach(0..<10, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                                .fill(Theme.surface)
                                .frame(width: Theme.Metrics.cardWidth, height: Theme.Metrics.cardWidth * 1.5)
                        }
                    }
                    .shimmering()
                } else if items.isEmpty {
                    ContentUnavailableView(L10n.t("媒体库暂无内容", "Empty Library"), systemImage: "film.stack",
                                           description: Text(L10n.t("确认服务端已完成该目录扫描。", "Make sure your server has scanned this folder.")))
                        .padding(.top, 80)
                } else {
                    gridContent
                }
            }
            .padding(.horizontal, Theme.Metrics.pageInset)
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .scrollClipDisabled()
        .hideTabBarOnPush()
        .background(AmbientBackdrop())
        .task {
            loading = true
            defer { loading = false }
            if AppEnvironment.mockMode {
                items = MockContent.latest
                return
            }
            let filtered = (try? await client.items(parentId: library.Id, limit: 200,
                                                    includeItemTypes: "Series,Movie,Video,BoxSet")) ?? []
            items = filtered.isEmpty
                ? ((try? await client.items(parentId: library.Id, limit: 200)) ?? [])
                : filtered
        }
    }
}

// MARK: - 设置页

struct SettingsView: View {
    @EnvironmentObject private var session: SessionStore
    @AppStorage(L10n.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue
    @AppStorage("subScale") private var subScale: Double = 1.0
    @AppStorage("subBgV2") private var subBg: Double = 0.0
    @AppStorage("autoSkipIntro") private var autoSkipIntro = true
    @AppStorage(TrackPreferenceKey.autoNext) private var autoNext = true
    @AppStorage(TrackPreferenceKey.speed) private var rate: Double = 1.0
    @AppStorage(PreferenceStorage.backendKey) private var backendRaw: String = PlayerBackendPreference.auto.rawValue
    @AppStorage(PreferenceStorage.dvP7ModeKey) private var dvP7ModeRaw: String = DolbyVisionP7Mode.auto.rawValue
    @AppStorage(PreferenceStorage.spatialAudioLayoutKey) private var spatialLayoutRaw: String = SpatialAudioLayoutPreference.auto.rawValue
    @AppStorage(PreferenceStorage.dvPanelModeKey) private var dvPanelModeRaw: String = DolbyVisionPanelMode.auto.rawValue
    @AppStorage(PreferenceStorage.mpvHwdecKey) private var mpvHwdec = true
    @AppStorage(PreferenceStorage.mpvHDRKey) private var mpvHDR = true
    @State private var tmdbKey: String = LocalPlaybackStore.tmdbAPIKey()
    @State private var cleared = false
    @State private var cacheCleared = false
    @State private var localCleared = false
    @State private var confirmSignOut = false
    @State private var showingHealthPanel = false
    @State private var showingAbout = false
    @FocusState private var topToggleFocused: Bool

    private var selectedBackend: PlayerBackendPreference {
        PlayerBackendPreference(rawValue: backendRaw) ?? .auto
    }

    private var selectedDVP7Mode: DolbyVisionP7Mode {
        DolbyVisionP7Mode.fromStorage(dvP7ModeRaw)
    }

    private var selectedSpatialLayout: SpatialAudioLayoutPreference {
        SpatialAudioLayoutPreference.fromStorage(spatialLayoutRaw)
    }

    private var selectedDVPanelMode: DolbyVisionPanelMode {
        DolbyVisionPanelMode.fromStorage(dvPanelModeRaw)
    }

    private var selectedLanguage: AppLanguage {
        AppLanguage(rawValue: appLanguageRaw) ?? .system
    }

    static var versionText: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(v) (\(b))"
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear
                        .frame(height: 0)
                        .id("settings-top")

                    VStack(alignment: .leading, spacing: 30) {
                        HStack(alignment: .center) {
                            Text(L10n.t("设置", "Settings"))
                                .font(.system(size: 48, weight: .bold))
                                .tracking(-0.9)
                                .foregroundStyle(Theme.textPrimary)

                            Spacer()

                            HStack(spacing: 8) {
                                Circle()
                                    .fill(session.isLoggedIn ? Theme.positive : Theme.opticalBlue)
                                    .frame(width: 8, height: 8)
                                Text(session.isLoggedIn
                                     ? L10n.t("已连接 \(session.activeFlavor == .emby ? "Emby" : "Jellyfin") · \(URL(string: session.serverURL)?.host ?? session.serverURL)",
                                              "Connected to \(session.activeFlavor == .emby ? "Emby" : "Jellyfin") · \(URL(string: session.serverURL)?.host ?? session.serverURL)")
                                     : L10n.t("独立文件源模式（WebDAV / SMB / 直链）", "Standalone Mode (WebDAV / SMB / Direct URL)"))
                                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .tvGlassCapsule()
                        }
                        .padding(.bottom, 4)

                        HStack {
                            EngineHealthCapsuleButton { showingHealthPanel = true }
                            Spacer()
                        }

                        card(L10n.t("播放", "Playback")) {
                            row(L10n.t("自动连播下一集", "Auto-Play Next Episode"), detail: L10n.t("一集结束后倒计时自动播放下一集", "Automatically advance to the next episode with a countdown")) {
                                Button {
                                    autoNext.toggle()
                                } label: {
                                    toggleBadge(autoNext)
                                }
                                .tvGlassButton()
                                .buttonBorderShape(.capsule)
                                .focused($topToggleFocused)
                            }

                            divider

                            row(L10n.t("自动跳过片头", "Auto-Skip Intro"), detail: L10n.t("根据服务端章节或片头标记自动跳过", "Skip intro automatically when segment or chapter markers exist")) {
                                Button {
                                    autoSkipIntro.toggle()
                                } label: {
                                    toggleBadge(autoSkipIntro)
                                }
                                .tvGlassButton()
                                .buttonBorderShape(.capsule)
                            }

                            divider

                            VStack(alignment: .leading, spacing: 14) {
                                rowTitle(L10n.t("默认倍速", "Default Speed"), detail: L10n.t("播放器打开时默认使用的播放速率", "Playback rate applied when starting playback"))
                                TVGlassContainer(spacing: 12) {
                                    HStack(spacing: 12) {
                                        ForEach(PlaybackSpeed.options, id: \.self) { r in
                                            let selected = abs(rate - Double(r)) < 0.001
                                            Button {
                                                rate = Double(r)
                                            } label: {
                                                Text(PlaybackSpeed.label(r))
                                                    .font(.system(size: 19, weight: selected ? .bold : .medium, design: .rounded))
                                                    .frame(minWidth: 68)
                                            }
                                            .tvGlassButton(prominent: selected)
                                            .buttonBorderShape(.capsule)
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusSection()

                            divider

                            VStack(alignment: .leading, spacing: 14) {
                                rowTitle(L10n.t("播放内核", "Playback Engine"), detail: selectedBackend.detail)
                                TVGlassContainer(spacing: 12) {
                                    HStack(spacing: 12) {
                                        ForEach(PlayerBackendPreference.allCases) { opt in
                                            let selected = selectedBackend == opt
                                            Button {
                                                backendRaw = opt.rawValue
                                            } label: {
                                                Text(opt.title)
                                                    .font(.system(size: 18, weight: selected ? .bold : .medium))
                                            }
                                            .tvGlassButton(prominent: selected)
                                            .buttonBorderShape(.capsule)
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusSection()

                            divider

                            VStack(alignment: .leading, spacing: 12) {
                                rowTitle(L10n.t("杜比视界 Profile 7 解锁路径", "Dolby Vision Profile 7 Mode"), detail: selectedDVP7Mode.detail)
                                TVGlassContainer(spacing: 12) {
                                    HStack(spacing: 12) {
                                        ForEach(DolbyVisionP7Mode.allCases) { mode in
                                            let selected = selectedDVP7Mode == mode
                                            Button {
                                                dvP7ModeRaw = mode.rawValue
                                            } label: {
                                                Text(mode.title)
                                                    .font(.system(size: 18, weight: selected ? .bold : .medium))
                                            }
                                            .tvGlassButton(prominent: selected)
                                            .buttonBorderShape(.capsule)
                                        }
                                    }
                                }
                                let caps = AetherPlaybackController.builtInCapabilitiesSummary
                                if !caps.isEmpty {
                                    Text(caps)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(Theme.opticalBlue)
                                }
                                if DeviceHardware.isLegacyA10XAppleTV {
                                    Text(L10n.t(
                                        "当前设备（\(DeviceHardware.machineIdentifier)）在“自动”档下将自动使用「标准 P8.1 直通 + 7.1.4 空间音频」，兼顾 4K 原盘流畅度与全景声输出",
                                        "Device (\(DeviceHardware.machineIdentifier)) Auto preset uses P8.1 Passthrough + 7.1.4 spatial audio for smooth 4K UHD playback and Atmos output."
                                    ))
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(Theme.textSecondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusSection()

                            divider

                            VStack(alignment: .leading, spacing: 12) {
                                rowTitle(L10n.t("杜比视界面板声明", "Dolby Vision Panel Declaration"), detail: selectedDVPanelMode.detail)
                                TVGlassContainer(spacing: 12) {
                                    HStack(spacing: 12) {
                                        ForEach(DolbyVisionPanelMode.allCases) { mode in
                                            let selected = selectedDVPanelMode == mode
                                            Button {
                                                dvPanelModeRaw = mode.rawValue
                                            } label: {
                                                Text(mode.title)
                                                    .font(.system(size: 18, weight: selected ? .bold : .medium))
                                            }
                                            .tvGlassButton(prominent: selected)
                                            .buttonBorderShape(.capsule)
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusSection()

                            divider

                            VStack(alignment: .leading, spacing: 14) {
                                rowTitle(L10n.t("TrueHD / DTS:X 天空声道渲染", "TrueHD / DTS:X Spatial Audio"),
                                         detail: L10n.t("“自动”在 Apple TV 4K 初代上使用 P8.1 直通 + 7.1.4 对象渲染；在 A12 及以上设备使用曲线折叠 + 7.1.4。统一输出 24-bit PCM / Dolby MAT 给全景声功放或回音壁",
                                                        "Auto uses P8.1 Passthrough + 7.1.4 object rendering on A10X Apple TV 4K, and Curve Folding + 7.1.4 on A12+. Outputs 24-bit PCM / Dolby MAT for Atmos receivers and soundbars"))
                                TVGlassContainer(spacing: 12) {
                                    HStack(spacing: 12) {
                                        ForEach(SpatialAudioLayoutPreference.allCases) { layout in
                                            let selected = selectedSpatialLayout == layout
                                            Button {
                                                spatialLayoutRaw = layout.rawValue
                                            } label: {
                                                Text(layout.title)
                                                    .font(.system(size: 18, weight: selected ? .bold : .medium, design: .rounded))
                                                    .frame(minWidth: 68)
                                            }
                                            .tvGlassButton(prominent: selected)
                                            .buttonBorderShape(.capsule)
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusSection()

                            divider

                            row(L10n.t("MPV 硬件解码 (VideoToolbox)", "MPV Hardware Decode (VideoToolbox)"),
                                detail: L10n.t("4K HEVC / H.264 走 Apple Silicon 硬件解码，低功耗零掉帧", "Hardware decode 4K HEVC / H.264 on Apple Silicon")) {
                                Button {
                                    mpvHwdec.toggle()
                                } label: {
                                    toggleBadge(mpvHwdec)
                                }
                                .tvGlassButton()
                                .buttonBorderShape(.capsule)
                            }

                            divider

                            row(L10n.t("MPV HDR 色彩直通", "MPV HDR Passthrough"),
                                detail: L10n.t("向电视输出 HDR10 / PQ 色域提示，SDR 电视可关闭以使用色调映射", "Signal HDR10 / PQ colorspace to your TV; disable on SDR displays for tone mapping")) {
                                Button {
                                    mpvHDR.toggle()
                                } label: {
                                    toggleBadge(mpvHDR)
                                }
                                .tvGlassButton()
                                .buttonBorderShape(.capsule)
                            }
                        }

                        card(L10n.t("界面语言", "Language")) {
                            VStack(alignment: .leading, spacing: 14) {
                                rowTitle(L10n.t("界面显示语言", "Display Language"),
                                         detail: L10n.t("切换即时生效，支持跟随 tvOS 系统语言、简体中文或 English",
                                                        "Takes effect immediately across all screens"))
                                TVGlassContainer(spacing: 12) {
                                    HStack(spacing: 12) {
                                        ForEach(AppLanguage.allCases) { lang in
                                            let selected = selectedLanguage == lang
                                            Button {
                                                appLanguageRaw = lang.rawValue
                                            } label: {
                                                Text(lang.title)
                                                    .font(.system(size: 18, weight: selected ? .bold : .medium))
                                            }
                                            .tvGlassButton(prominent: selected)
                                            .buttonBorderShape(.capsule)
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusSection()
                        }

                        card(L10n.t("字幕", "Subtitles")) {
                            subtitlePreview
                                .padding(.bottom, 8)

                            row(L10n.t("字号倍率", "Font Scale"), detail: L10n.t("调节播放器外挂字幕显示大小", "Adjust rendered subtitle size")) {
                                HStack(spacing: 14) {
                                    Text(String(format: "%.1f×", subScale))
                                        .font(.system(size: 18, weight: .semibold, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundStyle(Theme.textSecondary)
                                        .frame(minWidth: 56, alignment: .trailing)

                                    TVGlassContainer(spacing: 12) {
                                        HStack(spacing: 12) {
                                            Button {
                                                subScale = max(0.6, (subScale - 0.1 * 1.0).roundedToTenth)
                                            } label: {
                                                Image(systemName: "minus")
                                                    .font(.system(size: 20, weight: .semibold))
                                                    .frame(width: 44, height: 44)
                                            }
                                            .tvGlassButton()
                                            .buttonBorderShape(.circle)
                                            .disabled(subScale <= 0.61)

                                            Button {
                                                subScale = min(2.0, (subScale + 0.1).roundedToTenth)
                                            } label: {
                                                Image(systemName: "plus")
                                                    .font(.system(size: 20, weight: .semibold))
                                                    .frame(width: 44, height: 44)
                                            }
                                            .tvGlassButton()
                                            .buttonBorderShape(.circle)
                                            .disabled(subScale >= 1.99)
                                        }
                                    }
                                }
                            }
                            divider
                            row(L10n.t("背景遮罩不透明度", "Background Opacity"), detail: L10n.t("半透明底框有助于浅色画面阅读", "Translucent backdrop improves readability over bright scenes")) {
                                HStack(spacing: 14) {
                                    Text(subBg < 0.01 ? L10n.t("无底框", "None") : "\(Int((subBg * 100).rounded()))%")
                                        .font(.system(size: 18, weight: .semibold, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundStyle(Theme.textSecondary)
                                        .frame(minWidth: 64, alignment: .trailing)

                                    TVGlassContainer(spacing: 12) {
                                        HStack(spacing: 12) {
                                            Button {
                                                subBg = max(0.0, (subBg - 0.1).roundedToTenth)
                                            } label: {
                                                Image(systemName: "minus")
                                                    .font(.system(size: 20, weight: .semibold))
                                                    .frame(width: 44, height: 44)
                                            }
                                            .tvGlassButton()
                                            .buttonBorderShape(.circle)
                                            .disabled(subBg <= 0.01)

                                            Button {
                                                subBg = min(0.9, (subBg + 0.1).roundedToTenth)
                                            } label: {
                                                Image(systemName: "plus")
                                                    .font(.system(size: 20, weight: .semibold))
                                                    .frame(width: 44, height: 44)
                                            }
                                            .tvGlassButton()
                                            .buttonBorderShape(.circle)
                                            .disabled(subBg >= 0.89)
                                        }
                                    }
                                }
                            }
                        }

                        card(L10n.t("数据与缓存", "Data & Cache")) {
                            row(L10n.t("记住的音轨与字幕", "Saved Track Preferences"), detail: L10n.t("清空后每部影片恢复服务器默认选择", "Reset per-title audio and subtitle selections to defaults")) {
                                Button {
                                    PreferenceStorage.clearAllTrackPreferences()
                                    cleared = true
                                    Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                                        cleared = false
                                    }
                                } label: {
                                    if cleared {
                                        Label(L10n.t("已清空", "Cleared"), systemImage: "checkmark.circle.fill")
                                            .foregroundStyle(Theme.positive)
                                    } else {
                                        Text(L10n.t("清空记录", "Clear"))
                                    }
                                }
                                .tvGlassButton()
                                .buttonBorderShape(.capsule)
                                .disabled(cleared)
                            }
                            divider
                            row(L10n.t("海报图片缓存", "Poster Image Cache"), detail: L10n.t("服务端替换封面但客户端仍显示旧图时使用", "Clear cached artwork if updated on the server")) {
                                Button {
                                    ImageCachePolicy.clear()
                                    cacheCleared = true
                                    Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                                        cacheCleared = false
                                    }
                                } label: {
                                    if cacheCleared {
                                        Label(L10n.t("已清空", "Cleared"), systemImage: "checkmark.circle.fill")
                                            .foregroundStyle(Theme.positive)
                                    } else {
                                        Text(L10n.t("清空缓存", "Clear Cache"))
                                    }
                                }
                                .tvGlassButton()
                                .buttonBorderShape(.capsule)
                                .disabled(cacheCleared)
                            }
                        }

                        card(L10n.t("媒体源与刮削", "Sources & Metadata")) {
                            VStack(alignment: .leading, spacing: 10) {
                                rowTitle(L10n.t("TMDB API Key（可选）", "TMDB API Key (Optional)"),
                                         detail: L10n.t("填写后，WebDAV / SMB 目录浏览将自动匹配海报与简介", "When set, WebDAV / SMB folders fetch posters and overviews from TMDB"))
                                TextField(L10n.t("输入 TMDB v3 API Key 或 v4 Read Token（留空不刮削）", "TMDB v3 API Key or v4 Read Token (optional)"), text: $tmdbKey)
                                    .font(.system(size: 19))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled(true)
                                    .onChange(of: tmdbKey) { newValue in
                                        LocalPlaybackStore.setTMDBAPIKey(newValue)
                                    }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusSection()

                            divider

                            row(L10n.t("本地直连观看记录", "Local Direct-Play History"), detail: L10n.t("清空 WebDAV / SMB / 直链的「本地继续观看」进度", "Clear local resume positions for WebDAV / SMB / Direct URLs")) {
                                Button {
                                    LocalPlaybackStore.clearAll()
                                    TMDBClient.shared.clearCache()
                                    localCleared = true
                                    Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                                        localCleared = false
                                    }
                                } label: {
                                    if localCleared {
                                        Label(L10n.t("已清空", "Cleared"), systemImage: "checkmark.circle.fill")
                                            .foregroundStyle(Theme.positive)
                                    } else {
                                        Text(L10n.t("清空记录", "Clear"))
                                    }
                                }
                                .tvGlassButton()
                                .buttonBorderShape(.capsule)
                                .disabled(localCleared)
                            }
                        }

                        card(L10n.t("服务器与账号", "Server & Account")) {
                            row(session.isLoggedIn ? L10n.t("服务器地址", "Server URL") : L10n.t("连接状态", "Connection"),
                                detail: session.isLoggedIn ? session.serverURL : L10n.t("当前处于无服务器直连模式（可在「文件源」中管理源）", "Standalone direct-play mode (manage sources in the Sources tab)"),
                                interactive: false) { EmptyView() }
                            divider
                            row(L10n.t("当前版本", "Version"), detail: Self.versionText, interactive: false) { EmptyView() }
                            divider
                            if session.isLoggedIn {
                                row(L10n.t("退出当前账号", "Sign Out"), detail: L10n.t("退出后需重新输入密码或使用 Quick Connect 登录", "You will need to sign in again with password or Quick Connect")) {
                                    Button(L10n.t("退出登录", "Sign Out"), role: .destructive) {
                                        confirmSignOut = true
                                    }
                                    .tvGlassButton()
                                    .buttonBorderShape(.capsule)
                                }
                            } else {
                                row(L10n.t("连接媒体服务器", "Connect Media Server"), detail: L10n.t("返回登录页以接入 Jellyfin 或 Emby 服务器", "Return to sign-in screen for Jellyfin or Emby")) {
                                    Button(L10n.t("登录 Jellyfin / Emby", "Sign In to Jellyfin / Emby")) {
                                        session.leaveStandaloneMode()
                                    }
                                    .tvGlassButton(prominent: true)
                                    .buttonBorderShape(.capsule)
                                }
                            }
                        }

                        card(L10n.t("致谢与开源协议", "Credits & License")) {
                            row(L10n.t("开源协议", "Open Source License"),
                                detail: "GNU General Public License v3.0 (GPL-3.0)",
                                interactive: false) { EmptyView() }
                            divider
                            row(L10n.t("关于与开源致谢", "About & Open-Source Notices"),
                                detail: L10n.t("版本、真实依赖版本、作者与许可证清单", "Version, pinned dependency versions, authors and licenses"),
                                interactive: true) {
                                Button(L10n.t("查看完整致谢", "View Notices")) {
                                    showingAbout = true
                                }
                                .tvGlassButton()
                                .buttonBorderShape(.capsule)
                            }
                        }

                        Text(L10n.t(
                            "提示：若某片源无法起播，可在「播放内核」里切换 AetherEngine 与 MPVKit 对比效果。",
                            "Tip: You can switch between AetherEngine and MPVKit in Playback Engine above if a source needs a different decoder."
                        ))
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.top, 4)
                    }
                    .frame(maxWidth: 1180, alignment: .leading)
                    .padding(.horizontal, Theme.Metrics.pageInset)
                    .padding(.top, 118)
                    .padding(.bottom, 90)
                    .frame(maxWidth: .infinity)
                }
            }
            .onChange(of: topToggleFocused) { focused in
                if focused {
                    withAnimation(.easeOut(duration: 0.25)) {
                        proxy.scrollTo("settings-top", anchor: .top)
                    }
                }
            }
        }
        .background(AmbientBackdrop())
        .confirmationDialog(L10n.t("确定退出登录？", "Sign Out?"), isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button(L10n.t("退出登录", "Sign Out"), role: .destructive) { session.signOut() }
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.t("本地已保存的音轨、字幕与播放记录偏好仍会保留。", "Your saved track preferences and local playback history will be preserved."))
        }
        .fullScreenCover(isPresented: $showingHealthPanel) {
            AudioVideoHealthPanelView()
        }
        .fullScreenCover(isPresented: $showingAbout) {
            AboutOpenSourceView()
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(.white.opacity(0.08))
            .frame(height: 1)
    }

    private func toggleBadge(_ isOn: Bool) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isOn ? Theme.positive : Color.white.opacity(0.32))
                .frame(width: 9, height: 9)
            Text(isOn ? L10n.t("已开启", "On") : L10n.t("已关闭", "Off"))
                .font(.system(size: 18, weight: .semibold, design: .rounded))
        }
        .frame(minWidth: 102)
    }

    private func card<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: 18, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, 8)
            VStack(alignment: .leading, spacing: 18) {
                content()
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tvGlassSurface(corner: 30)
        }
    }

    private func rowTitle(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text(detail)
                .font(.system(size: 17))
                .monospacedDigit()
                .foregroundStyle(Theme.textTertiary)
        }
    }

    @ViewBuilder
    private func row<C: View>(_ title: String, detail: String,
                              interactive: Bool = true,
                              @ViewBuilder control: () -> C) -> some View {
        let content = HStack(alignment: .center, spacing: 24) {
            rowTitle(title, detail: detail)
            Spacer(minLength: 20)
            control()
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if interactive {
            content.focusSection()
        } else {
            content
        }
    }

    private var subtitlePreview: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(
                colors: [
                    Color(red: 0.10, green: 0.14, blue: 0.21),
                    Color(red: 0.16, green: 0.15, blue: 0.18),
                    Color(red: 0.05, green: 0.06, blue: 0.09)
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            .overlay(
                RadialGradient(
                    colors: [Theme.opticalBlue.opacity(0.16), .clear],
                    center: .topTrailing,
                    startRadius: 10,
                    endRadius: 420
                )
            )
            .overlay(
                LinearGradient(colors: [.clear, .black.opacity(0.42)],
                               startPoint: .center, endPoint: .bottom)
            )

            VStack(spacing: 5) {
                Text(L10n.t("这一句是字幕实时预览效果", "This is a live subtitle preview"))
                    .font(.system(size: 28 * subScale, weight: .semibold))
                Text("Subtitle live preview · 1080p / 4K HDR")
                    .font(.system(size: 21 * subScale))
                    .foregroundStyle(.white.opacity(0.88))
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.90), radius: 4, y: 2)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.black.opacity(subBg))
            )
            .padding(.bottom, 26)
        }
        .frame(height: 210)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.22), .white.opacity(0.05)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
    }
}

private extension Double {
    var roundedToTenth: Double { (self * 10).rounded() / 10 }
}
