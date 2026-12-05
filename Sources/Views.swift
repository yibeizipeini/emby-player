import SwiftUI
import WebKit
import AVKit

/// 禁止 ScrollView 下拉过冲（他 2026-12-01 定：首页与详情页往下
/// 硬拉会露出底下的白色，太丑）。SwiftUI 没有直接开关，借一个
/// 背景探针视图找到底层的 UIScrollView 关掉 bounces。
struct NoOverscrollModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.background(OverscrollProbe())
    }
}

private struct OverscrollProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isHidden = true
        v.isUserInteractionEnabled = false
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async {
            var node = uiView.superview
            while let current = node {
                if let scroll = current as? UIScrollView {
                    scroll.bounces = false
                    scroll.alwaysBounceVertical = false
                    break
                }
                node = current.superview
            }
        }
    }
}

extension View {
    func noOverscroll() -> some View {
        modifier(NoOverscrollModifier())
    }
}

/// Shared duration formatter: ticks -> "2小时15分" / "45分钟".
func formatDuration(_ ticks: Int64) -> String {
    let totalMinutes = Int(ticks / 10_000_000 / 60)
    let h = totalMinutes / 60
    let m = totalMinutes % 60
    return h > 0 ? "\(h)小时\(m)分" : "\(m)分钟"
}


// MARK: - Login

struct LoginView: View {
    @EnvironmentObject var client: EmbyClient
    @State private var server = ""
    @State private var user = ""
    @State private var pass = ""
    @State private var busy = false
    @State private var showPassword = false
    @State private var errorText = ""

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 8) {
                        Image(systemName: "play.rectangle.on.rectangle")
                            .font(.system(size: 52))
                            .foregroundStyle(Color(UIColor.label))
                        Text("Neo")
                            .font(.largeTitle.bold())
                            .foregroundStyle(Color(UIColor.label))
                    }
                    .padding(.top, 48)

                    VStack(spacing: 0) {
                        fieldRow(icon: "server.rack", placeholder: "服务器地址") {
                            TextField("", text: $server, prompt: Text("服务器地址").foregroundColor(Color(UIColor.label).opacity(0.55)))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        Divider().overlay(Color(UIColor.label).opacity(0.25))
                        fieldRow(icon: "person.fill", placeholder: "用户名") {
                            TextField("", text: $user, prompt: Text("用户名").foregroundColor(Color(UIColor.label).opacity(0.55)))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        Divider().overlay(Color(UIColor.label).opacity(0.25))
                        fieldRow(icon: "lock.fill", placeholder: "密码") {
                            HStack(spacing: 8) {
                                Group {
                                    if showPassword {
                                        TextField("", text: $pass, prompt: Text("密码").foregroundColor(Color(UIColor.label).opacity(0.55)))
                                    } else {
                                        SecureField("", text: $pass, prompt: Text("密码").foregroundColor(Color(UIColor.label).opacity(0.55)))
                                    }
                                }
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                Button {
                                    showPassword.toggle()
                                } label: {
                                    Image(systemName: showPassword ? "eye.slash" : "eye")
                                        .foregroundColor(Color(UIColor.label).opacity(0.55))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .foregroundStyle(Color(UIColor.label))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .glassCard()

                    if !errorText.isEmpty {
                        Text(errorText)
                            .foregroundColor(Color(UIColor.label))
                            .font(.footnote)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .glassChip()
                    }

                    Button {
                        Task { await doLogin() }
                    } label: {
                        if busy {
                            ProgressView().tint(Color(UIColor.label))
                        } else {
                            Text("登录")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(busy || server.isEmpty || user.isEmpty)
                }
                .padding(.horizontal, 22)
            }
        }
        .onAppear {
            if server.isEmpty { server = client.server }
            if user.isEmpty { user = client.username }
        }
    }

    private func fieldRow<Content: View>(icon: String, placeholder: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .frame(width: 22)
                .foregroundStyle(Color(UIColor.label).opacity(0.8))
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 13)
    }

    private func doLogin() async {
        busy = true
        errorText = ""
        do {
            try await client.login(server: server, username: user, password: pass)
        } catch {
            errorText = error.localizedDescription
        }
        busy = false
    }
}

// MARK: - Item destination (movies, series and episodes all use DetailView)

struct ItemDestination: View {
    let item: EmbyItem

    var body: some View {
        // One identity per item: without it SwiftUI can hand a recycled
        // detail view (with the previous title's @State) to a new push.
        DetailView(item: item)
            .id(item.Id)
    }
}

// MARK: - Home (poster wall)

/// 「查看全部」网格页的路径值：网格页必须和详情页同在一条路径
/// 栈里，返回才能一层层退（详情 → 全部页 → 首页）。library 只带
/// 库 id，进页后照旧用 fetchLatestInLibrary 现拉。
enum HomeGridRoute: Hashable {
    case resume(title: String, items: [EmbyItem])
    case library(title: String, libraryId: String)
    case favorites(title: String, items: [EmbyItem], locals: [LocalWorkMark])
}

struct HomeView: View {
    @EnvironmentObject var client: EmbyClient
    // 自绘悬浮底栏的接线（MainTabView 持有状态）：当前标签、
    // 切标签、打开搜索。
    var tabSelection: AppTab = .home
    var onTab: (AppTab) -> Void = { _ in }
    var onSearch: () -> Void = {}
    @State private var resume: [EmbyItem] = []
    @State private var favorites: [EmbyItem] = []
    @State private var localFavorites: [LocalWorkMark] = []
    @State private var latest: [EmbyItem] = []
    // 首页分区改用服务器自己的分类（媒体库）名与顺序（他 2026-11-30 要求），
    // 不再用写死的「最新电影 / 最新剧集 / 热门推荐」
    @State private var libraryRows: [(view: EmbyItem, items: [EmbyItem])] = []
    @State private var heroIndex = 0
    // 轮播已备好的图：（作品, 海报 URL）。海报在 load() 的备图阶段
    // 就解析定死（他 2026-11-30 定死：轮播只准用 TMDB 无字高清
    // 海报，没无字海报的作品根本不进轮播），HeroCell 只负责显示
    @State private var heroSlides: [(item: EmbyItem, posterURL: URL)] = []
    // 轮播备图进行中：期间先占住轮播的 560 高，免得「继续观看」
    // 顶到状态栏上、内容到齐后又整页跳一下（2026-11-30 他截图：
    // 冷启动第一次打开先压住时钟、下面大片空白，过一会儿才好）
    @State private var heroLoading = true
    // 首页加载串行化：load() 重入时不并发（并发会互相取消，
    // 子请求成片 cancelled、行数据被清空，见 load() 注释）
    @State private var loadRunning = false
    @State private var loadPending = false
    // 首页导航统一走路径式：同类型同时注册 for: 与 item: 两种目的地
    // 时 item: 那套在他机上点了没反应（v2.43 轮播与继续观看实测），
    // 改成往路径里 append，与海报行的值式链接共用一个目的地。
    // 路径必须是 NavigationPath 而不是 [EmbyItem]：「查看全部」页
    // 也得作为路径值进栈（HomeGridRoute），否则从全部页点进详情
    // 时 append 会把栈重建成 首页→详情、全部页被挤掉，返回直接
    // 落到首页（他 2026-12-02 实报）。
    @State private var homePath = NavigationPath()
    // 「继续观看」查看全部页卡上的 ▶ 直达播放（他 2026-12-01 选的
    // 优化 3）：点按钮不进详情、直接拉起播放器续播
    @State private var homePlayItem: EmbyItem?
    @State private var errorText = ""

    // 轮播自动播放任务（2026-11-30 优化时间逻辑，取代原来雷打不动
    // 的 5 秒 Timer）：任何一次翻页（自动或手动）都重新计 5 秒，
    // 手动滑完不会立刻被自动翻走；手指按住时暂停；页面被详情盖住
    // 或 App 退后台时停，回来再继续
    @Environment(\.scenePhase) private var scenePhase
    @State private var heroTimerTask: Task<Void, Never>?

    private var heroItems: [EmbyItem] { heroSlides.map(\.item) }

    var body: some View {
        NavigationStack(path: $homePath) {
            ZStack {
                AppBackground()
                // 轮播在场（或备图中、占位在场）时内容沉浸式顶到状态
                // 栏下；轮播最终为空时不能忽略顶部安全区，否则第一
                // 行会压到状态栏时钟上（2026-11-30 他截图反馈）。
                // 写法必须是同一个 homeScroll 实例、只切 Edge.Set：
                // 原来 if/else 两个分支在 SwiftUI 里是两个不同身份
                // 的视图，heroLoading 一翻转就整页重建、.task 重跑
                // load()、load 又翻 heroLoading——加载失败时（轮播
                // 恒空）死循环：页面一直闪 + 不停打服务器把限流越
                // 打越死（2026-12-03 01:16 他实报「首页一直闪」，
                // 同分钟日志图片请求连串 429）。
                homeScroll
                    .ignoresSafeArea(edges: heroSlides.isEmpty && !heroLoading ? [] : .top)
            }
            .floatingTabBar(selection: tabSelection, onTab: onTab, onSearch: onSearch)
            .navigationDestination(for: EmbyItem.self) { item in
                ItemDestination(item: item)
            }
            .navigationDestination(for: TMDBWork.self) { work in
                DetailView(tmdbWork: work)
            }
            .navigationDestination(for: HomeGridRoute.self) { route in
                switch route {
                case .resume(let title, let items):
                    WideGridView(title: title, items: items,
                                 onSelect: { homePath.append($0) },
                                 onPlay: { homePlayItem = $0 })
                case .favorites(let title, let items, let locals):
                    FavoritesGridView(title: title, items: items, locals: locals,
                                      onSelect: { homePath.append($0) },
                                      onSelectLocal: { homePath.append($0) })
                case .library(let title, let libraryId):
                    PosterGridView(title: title,
                                   loader: { try await client.fetchLatestInLibrary(parentId: libraryId, limit: 60) },
                                   onSelect: { homePath.append($0) })
                }
            }

            .toolbar(.hidden, for: .navigationBar)
            .fullScreenCover(item: $homePlayItem, onDismiss: {
                Task { await refreshResume() }
            }) { p in
                PlayerScreen(item: p)
            }
            .onAppear { restartHeroAutoplay() }
            .onDisappear { heroTimerTask?.cancel() }
            .onChange(of: heroIndex) { restartHeroAutoplay() }
            .onChange(of: heroSlides.count) { restartHeroAutoplay() }
            .onChange(of: scenePhase) {
                if scenePhase == .active { restartHeroAutoplay() }
                else { heroTimerTask?.cancel() }
            }
        }
    }

    private func restartHeroAutoplay() {
        heroTimerTask?.cancel()
        heroTimerTask = nil
        guard heroSlides.count > 1, scenePhase == .active else { return }
        heroTimerTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if Task.isCancelled { break }
                withAnimation { heroIndex = (heroIndex + 1) % heroSlides.count }
            }
        }
    }

    private var homeScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !heroItems.isEmpty {
                    hero
                } else if heroLoading {
                    heroPlaceholder
                }
                // 真·空状态才出提示（居中灰字，不再是压在轮播上方的
                // 红字条——2026-12-01 他截图吐槽难看且误报：内容明明
                // 加载出来了还挂着「加载失败」）
                if !errorText.isEmpty {
                    emptyState
                } else {
                    rows
                }
            }
            .padding(.bottom, 10)
        }
        .coordinateSpace(name: "homeScrollSpace")
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .userDataDidChange)) { note in
            // Optimistic pass from the mark menu: drop the item from
            // Continue Watching locally, no reload (the follow-up
            // plain post reconciles).
            if let id = note.userInfo?["itemId"] as? String,
               let action = note.userInfo?["action"] as? String {
                if action == "played" || action == "clearResume" {
                    resume.removeAll { $0.Id == id }
                }
                return
            }
            Task { await load() }
        }
        // 下拉刷新已取消（2026-12-01 他定的）：首页不再挂
        // refreshable；加载失败改走空状态里的「重新加载」按钮
        // 同日他又定：首页与详情页都禁止下拉过冲——往下硬拉会
        // 露出底下的白色，太丑；拉伸头图随之失效（minY 不再 >0）
        .noOverscroll()
    }

    // 首页空状态：整页什么都没加载出来时才显示，居中灰色提示
    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30))
                .foregroundColor(.secondary)
            Text(errorText)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button("重新加载") { Task { await load() } }
                .font(.subheadline.weight(.medium))
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 90)
        .padding(.horizontal, 32)
    }

    // 备图期间的轮播占位：等高 560、只放一个转圈，不让下面的行
    // 先顶上来再被轮播挤下去
    private var heroPlaceholder: some View {
        ZStack {
            Color.clear
            ProgressView().tint(Color(UIColor.label))
        }
        .frame(height: 560)
    }

    private var hero: some View {
        // 拉伸头图（2026-11-30 他截图：下拉刷新时轮播上方露出一大
        // 片空白、菊花悬在白片里，很难看）：下拉多少，轮播就往上
        // 撑高多少，底边不动、图始终贴到屏幕顶，菊花落在图上
        GeometryReader { geo in
            let stretch = max(0, geo.frame(in: .named("homeScrollSpace")).minY)
            ZStack(alignment: .bottom) {
            TabView(selection: $heroIndex) {
                ForEach(Array(heroSlides.enumerated()), id: \.element.item.id) { idx, slide in
                    // 轮播图点击进详情（他 2026-11-30 要求）：原来用
                    // NavigationLink 套在分页 TabView 里，点击常被分页手势
                    // 吞掉、点了没反应；改成点按手势 + 状态驱动导航
                    HeroCell(item: slide.item, posterURL: slide.posterURL)
                        .contentShape(Rectangle())
                        .onTapGesture { homePath.append(slide.item) }
                        .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            // 手指按住/拖动轮播时暂停自动播放，松手重新计 5 秒
            .simultaneousGesture(
                DragGesture(minimumDistance: 5)
                    .onChanged { _ in heroTimerTask?.cancel() }
                    .onEnded { _ in restartHeroAutoplay() }
            )
            // 自定义页码点（他 2026-12-01 要切换效果）：系统圆点是死的，
            // 换成当前点拉长成胶囊、切换时弹簧滑动的样式
            HStack(spacing: 5) {
                ForEach(0..<heroSlides.count, id: \.self) { i in
                    Capsule()
                        .fill(i == heroIndex ? Color.white : Color.white.opacity(0.35))
                        .frame(width: i == heroIndex ? 18 : 6, height: 6)
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: heroIndex)
            .padding(.bottom, 10)
            }
            .frame(width: geo.size.width, height: 560 + stretch)
            .offset(y: -stretch)
        }
        .frame(height: 560)
    }

    @ViewBuilder
    private var rows: some View {
        if !resume.isEmpty {
            WideRow(title: "继续观看", items: resume, onPlay: { homePlayItem = $0 }) { homePath.append($0) }
        }
        if !favorites.isEmpty || !localFavorites.isEmpty {
            FavoritesRow(serverItems: favorites, localMarks: localFavorites,
                         onSelect: { homePath.append($0) },
                         onSelectLocal: { homePath.append($0) })
        }
        ForEach(libraryRows, id: \.view.Id) { row in
            PosterRow(title: row.view.Name, items: row.items, gridTitle: row.view.Name, libraryId: row.view.Id, onSelect: { homePath.append($0) })
        }
    }

    /// 加载串行化入口：已经在跑时只记一笔「待重跑」就返回，
    /// 跑完顺手再跑一轮。原来通知一来就并发重跑，两轮互相把
    /// 对方的子请求取消掉（日志里成片的 "xx cancelled"），被
    /// 取消的那一路还会把行数据清空，首页就偶发缺行/不刷新
    /// （2026-12-04 日志 4 次 partial failure 全是 cancelled）。
    /// Light refresh of just the Continue Watching row after
    /// the home player cover dismisses (he reported 2026-12-04
    /// 23:05: home progress stayed stale until he switched
    /// pages — the home cover had no onDismiss, and load()
    /// only runs in .task; DetailView has had the equivalent
    /// refreshAfterPlayback all along).
    private func refreshResume() async {
        if let r = try? await client.fetchResume() { resume = r }
    }

    private func load() async {
        if loadRunning { loadPending = true; return }
        loadRunning = true
        defer { loadRunning = false }
        repeat {
            loadPending = false
            await loadOnce()
        } while loadPending && !Task.isCancelled
    }

    private func isLoadCancelled(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }

    private func loadOnce() async {
        heroLoading = true
        // 上次退出时没报上去的最后进度，在这里补报（他
        // 2026-12-03 20:44 定的欠账：上报失败重试＋下次打开
        // App 补报）。无留存时这一步什么都不做。
        await client.flushPendingStoppedReport()
        // 重载期间撤掉旧的失败提示：原来不清，加载中会同时挂着
        // 转圈占位和「加载失败」两块（他 2026-12-03 01:16 截图
        // 里同屏出现），看着像页面在闪
        errorText = ""
        // 失败必须留痕（他 2026-12-03 01:23 质问：首页加载失败
        // 怎么不加在日志里）：原来全是 try? 静默吞错，失败了日
        // 志里一个字都没有、自动上传也不触发，他只能干瞪眼。
        // 现在逐路记下失败原因（API 层抛的 NSError code 就是
        // HTTP 状态码），全灭走 PLog.error 触发自动上传，部分
        // 失败也记一行备查。
        var failures: [String] = []
        func note(_ what: String, _ error: Error) {
            let ns = error as NSError
            failures.append(ns.domain == "EmbyPlayer"
                ? "\(what) http=\(ns.code)"
                : "\(what) \(ns.localizedDescription)")
        }
        // 被取消不算失败：保留上一轮的数据、不记 failure（取消
        // 多半是页面切换/新一轮加载，数据由下一轮补齐）
        do { resume = try await client.fetchResume() }
        catch { if !isLoadCancelled(error) { resume = []; note("resume", error) } }
        // (refreshResume for post-playback updates lives below load())
        do { favorites = try await client.fetchFavorites() }
        catch { if !isLoadCancelled(error) { favorites = []; note("favorites", error) } }
        localFavorites = LocalMarks.favorites()
        do { latest = try await client.fetchLatest(types: "Movie,Series") }
        catch { if !isLoadCancelled(error) { latest = []; note("latest", error) } }
        // 轮播备图与分类行并行（原来串行：分类行要等轮播把 TMDB
        // 查完才开始，冷启动下面大片空白很久）；备完图先撤占位
        let heroTask = Task { await prepareHero(); heroLoading = false }
        // 服务器分类：按服务器里的顺序逐个取最新入库；非影视库（音乐、
        // 照片、播放列表、收藏、直播等）跳过，取不到内容的库也不出
        let nonVideo: Set<String> = ["music", "musicvideos", "photos", "playlists",
                                     "collections", "boxsets", "livetv", "books", "games"]
        var viewsList: [EmbyItem] = []
        var viewsCancelled = false
        do { viewsList = try await client.fetchViews() }
        catch {
            if isLoadCancelled(error) { viewsCancelled = true }
            else { viewsList = []; note("views", error) }
        }
        var rows: [(view: EmbyItem, items: [EmbyItem])] = []
        for v in viewsList {
            if let ct = v.CollectionType, nonVideo.contains(ct) { continue }
            let items = (try? await client.fetchLatestInLibrary(parentId: v.Id)) ?? []
            if !items.isEmpty { rows.append((v, items)) }
        }
        // 分类行取数被取消时保留旧行，别把整页资源库行抹掉
        if !viewsCancelled { libraryRows = rows }
        await heroTask.value
        // 轮播出了图也算加载成功（随机接口比列表接口晚通时，旧判
        // 定会误报「加载失败」把红字挂在轮播上方，2026-12-01 实拍）
        if resume.isEmpty && favorites.isEmpty && localFavorites.isEmpty && latest.isEmpty && libraryRows.isEmpty && heroSlides.isEmpty {
            errorText = "加载失败或媒体库为空"
            PLog.error(.ui, "home load failed: \(failures.isEmpty ? "all sources empty without error" : failures.joined(separator: "; "))")
        } else {
            errorText = ""
            if !failures.isEmpty {
                PLog.add(.ui, "home load partial failure: \(failures.joined(separator: "; "))")
            }
        }
    }

    /// 轮播备图（他 2026-11-30 定死：只准 TMDB 无字高清海报）：
    /// 随机池 60 部，并发解析无字海报，合格的洗牌后挑 15 部
    /// （他 2026-12-01 要轮播加到 15 部；尽量避开上一轮露过脸的，见函数尾）；
    /// 池用完不足 15 就有几部算几部。随机整体失败/为空时用 latest
    /// 当候选兜底，但兜底作品同样必须过无字海报这一关——没有
    /// 无字海报的作品宁可不进轮播，也不许带字/服务器图凑数
    private func prepareHero() async {
        let random = (try? await client.fetchRandom(limit: 60)) ?? []
        let candidates = random.isEmpty ? latest : random
        // 20 部候选的无字海报改并发查 TMDB（原来逐部串行，冷启动
        // 备图要等很久）；结果按候选原顺序取前 5 个合格的
        let urls: [URL?] = await withTaskGroup(of: (Int, URL?).self) { group in
            for (i, item) in candidates.enumerated() {
                group.addTask { (i, await TMDBClient.shared.fetchTextlessPosterURL(for: item)) }
            }
            var out: [URL?] = Array(repeating: nil, count: candidates.count)
            for await (i, u) in group { out[i] = u }
            return out
        }
        // 合格的先全收下，再洗牌挑 15 部、尽量避开上一轮那几部
        // （他 2026-11-30 反馈：下拉刷新轮播还是老几部——服务器的
        // Random 排序偏黏，原来又按池子顺序取前 5，TMDB 图全的
        // 那几部总是赢；现在记下上轮 ID 存 UserDefaults，新的一轮
        // 优先上没露过脸的，不够数才拿老面孔补）
        var qualified: [(item: EmbyItem, posterURL: URL)] = []
        for (item, u) in zip(candidates, urls) {
            if let u { qualified.append((item: item, posterURL: u)) }
        }
        let lastIDs = Set(UserDefaults.standard.stringArray(forKey: "home_hero_last_ids") ?? [])
        var fresh = qualified.filter { !lastIDs.contains($0.item.Id) }
        var repeats = qualified.filter { lastIDs.contains($0.item.Id) }
        fresh.shuffle()
        repeats.shuffle()
        let slides = Array((fresh + repeats).prefix(15))
        UserDefaults.standard.set(slides.map(\.item.Id), forKey: "home_hero_last_ids")
        heroSlides = slides
        heroIndex = 0
    }
}

/// Title treatment: the title's logo artwork when one can be found
/// (the server's Logo image, else TMDB), plain text otherwise.
struct TitleLogoView: View {
    let logoURL: URL?
    let title: String
    var height: CGFloat = 70
    var centered: Bool = true
    var onPageBackground: Bool = false

    var body: some View {
        if let logoURL {
            CachedAsyncImage(url: logoURL) { img in
                img.resizable().scaledToFit()
                    .shadow(color: onPageBackground ? .black.opacity(0.45) : .clear, radius: 8, x: 0, y: 2)
            } placeholder: {
                fallbackText
            }
            .frame(height: height)
            .frame(maxWidth: 320)
        } else {
            fallbackText
        }
    }

    private var fallbackText: some View {
        Text(title)
            .font(.largeTitle).bold()
            .foregroundColor(onPageBackground ? Color(UIColor.label) : .white)
            .multilineTextAlignment(centered ? .center : .leading)
            .lineLimit(2)
    }
}

/// Backdrop artwork from TMDB only (his rule: never the server's own
/// art): the widest textless backdrop, a texted one when no textless
/// exists. Until it arrives - or if TMDB has nothing - the plain
/// placeholder shows.
struct BackdropImageView: View {
    @EnvironmentObject var client: EmbyClient
    let item: EmbyItem
    var maxWidth: Int = 1920
    var tmdbSize: String = "original"
    var placeholder: Color = .black
    @State private var tmdbURL: URL?

    var body: some View {
        ZStack {
            placeholder
            if let tmdbURL {
                CachedImageView(url: tmdbURL)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .task(id: item.Id) {
            // 偶发黑屏修复：TMDB 搜索/拉图任何一步网络抖动都会返回
            // nil 且不重试，封面就整页黑着；失败隔 1.2 秒重试，
            // 最多 3 次（成功即停，任务取消即停）
            for attempt in 0..<3 {
                if Task.isCancelled { return }
                if let u = await TMDBClient.shared.fetchBackdropURL(for: item, size: tmdbSize) {
                    tmdbURL = u
                    return
                }
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                }
            }
        }
    }
}

struct HeroCell: View {
    @EnvironmentObject var client: EmbyClient
    let item: EmbyItem
    // 轮播主图：URL 由 HomeView 备图阶段解析定死，只会是 TMDB
    // 无字高清海报（他 2026-11-30 定死），这里不再自己找图，
    // 更不许回退服务器图或剧照兜底
    let posterURL: URL
    @State private var logoURL: URL?

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 560)
            // 轮播框是竖长方形（宽×560），原来铺 16:9 横版剧照只能截
            // 中间一条，主体常被切到边上（他 2026-11-30 截图说别扭）。
            // 布局尺寸不变，图源是竖版海报（2:3、构图天生居中）
            .overlay {
                CachedAsyncImage(url: posterURL) { img in
                    img.resizable().scaledToFill()
                } placeholder: {
                    Color.black
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }
            .overlay {
                LinearGradient(colors: [.black.opacity(0.25), .clear, .black.opacity(0.55), Color(UIColor.systemBackground)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay {
            VStack(spacing: 10) {
                Spacer()
                // Logo 始终叠加（他 2026-11-30 明确不许去掉自己的 Logo）；
                // 防双 Logo 靠图源解决：轮播海报只用 TMDB 无字版
                TitleLogoView(logoURL: logoURL, title: item.Name, height: 76, centered: true)
                metaLine
                if let ov = item.Overview, !ov.isEmpty {
                    // 简介字号要比上面 metaLine（subheadline）小一号
                    // （他 2026-12-04 22:47 定的）：用 footnote。
                    Text(ov)
                        .font(.footnote)
                        .foregroundColor(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 28)
                }
                // 首页轮播图的「播放」胶囊与加号他 2026-11-30 先后都
                // 要求移除（整卡点击进详情，按钮只是装饰）
                Spacer().frame(height: 26)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            }
            .clipped()
        .task(id: item.Id) {
            logoURL = client.logoURL(item)
            if logoURL == nil {
                logoURL = await TMDBClient.shared.fetchLogoURL(for: item)
            }
        }
    }

    /// 上映时间，与详情页 premiereText 同格式（yyyy年M月d日，
    /// 没日期退回年份）。他 2026-12-04 22:09 要求轮播图加上
    /// 上映时间和类型：类型本来就在这行里（电影/剧集＋前两个
    /// 题材），缺的是日期；为此 fetchRandom/fetchLatest 的
    /// Fields 一并补了 Genres,PremiereDate，免得字段没拉回来
    /// 这行永远缺料。
    private var premiereText: String? {
        guard let raw = item.PremiereDate, raw.count >= 10 else {
            return item.ProductionYear.map(String.init)
        }
        let comps = raw.prefix(10).split(separator: "-")
        guard comps.count == 3, let y = Int(comps[0]), let m = Int(comps[1]), let d = Int(comps[2]) else {
            return item.ProductionYear.map(String.init)
        }
        return "\(y)年\(m)月\(d)日"
    }

    private var metaLine: some View {
        var parts: [String] = [item.type == "Series" ? "剧集" : "电影"]
        if let p = premiereText {
            parts.append(p)
        }
        if let genres = item.Genres {
            parts += genres.prefix(2)
        }
        // 评分（★ x.x）他 2026-12-04 22:10 明确说不要，轮播
        // 这行只留类型＋上映时间＋题材。
        return HStack(spacing: 6) {
            Text(parts.joined(separator: " · "))
                .font(.subheadline).bold()
                .foregroundColor(.white)
        }
    }
}

struct WideRow: View {
    let title: String
    let items: [EmbyItem]
    var onPlay: ((EmbyItem) -> Void)? = nil
    var onSelect: ((EmbyItem) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 标题行与 PosterRow 对齐：原来只有标题 + 装饰 chevron、
            // 点了没反应（他实测反馈点不开）；改成右侧「查看全部」
            // 入口，NavigationLink{ } label: 写法与 PosterRow 同款
            HStack {
                Text(title)
                    .font(.title3).bold()
                    .foregroundStyle(Color(UIColor.label))
                Spacer()
                NavigationLink(value: HomeGridRoute.resume(title: title, items: items)) {
                    Text("查看全部")
                        .font(.subheadline)
                        .foregroundColor(Color(UIColor.label).opacity(0.75))
                }
            }
            .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in
                        // 链接在这一行两次点不动（值式、直达式都试过，
                        // 他 2026-11-30 在 v2.42 上实测仍点不进去）：与轮播
                        // 图同病，改点按手势 + 首页状态驱动导航，不再用链接
                        WideCard(item: item, onViewDetail: onSelect)
                            .contentShape(Rectangle())
                            // 继续观看点海报直接进播放器播放，不再
                            // 先进详情页（磊哥 2026-12-03 22:22 定的）；
                            // 详情页改走长按菜单里的「查看详情」
                            .onTapGesture {
                                if let onPlay { onPlay(item) } else { onSelect?(item) }
                            }
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

/// Apple TV "Up Next" style wide card: 16:9 backdrop, progress along the
/// bottom edge, title and remaining-time line underneath.
struct WideCard: View {
    @EnvironmentObject var client: EmbyClient
    let item: EmbyItem
    // 全部页里宽度撑满（16:9 按可用宽度算高）；行内保持 240×135
    var fillsWidth: Bool = false
    // 全部页卡上的 ▶ 直达续播（行内不用）
    var onPlay: ((EmbyItem) -> Void)? = nil
    // 长按菜单「查看详情」的去向（宿主给的导航回调；点卡本身
    // 已改成直接播放，详情页就走这一项，2026-12-03 22:22 起）
    var onViewDetail: ((EmbyItem) -> Void)? = nil
    // 图优先 TMDB（服务器没有元数据图）：单集取该集剧照、电影取剧照图，
    // TMDB 没有才退回服务器图
    @State private var tmdbImage: URL?
    // 本季总集数（查看全部页的「共 N 集」）：按剧懒查、客户端缓存
    @State private var seasonTotal: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .bottomLeading) {
                Color(UIColor.label).opacity(0.10)
                // 图走图片磁盘缓存（他 2026-12-01 选的优化 1）：进页
                // 秒出，不再每次重新下载
                if let url = tmdbImage ?? client.backdropURL(item, maxWidth: 640) {
                    CachedImageView(url: url, fallbackURL: episodeFallbackURL)
                }
                // 全部页卡上加料（优化 3）：左下「还剩 X 分钟」徽章、
                // 右下 ▶ 直达续播；行内小卡不加、保持原样
                if let remainText {
                    Text(remainText)
                        .font(.caption2).bold()
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.45), in: Capsule())
                        .padding(.leading, 8)
                        .padding(.bottom, 12)
                }
                // 集数徽章（他 2026-12-02 换的方案）：「第8/12集」
                // 做成图左上角的小胶囊，和左下剩余时间同款样式；
                // 文字版的第几集/共几集不再堆在卡下面
                if fillsWidth, let badge = episodeBadgeText {
                    Text(badge)
                        .font(.caption2).bold()
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.45), in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.leading, 8)
                        .padding(.top, 8)
                }
                if fillsWidth, let onPlay {
                    Button {
                        onPlay(item)
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 13))
                            .foregroundColor(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.black.opacity(0.45), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 8)
                    .padding(.bottom, 12)
                }
                if item.UserData?.Played != true, let pct = item.UserData?.PlayedPercentage, pct > 0, pct < 100 {
                    // Inset from the edges (his 2026-12-05 ask):
                    // flush with the bottom edge it was clipped
                    // by the corner radius and hard to see.
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.black.opacity(0.45)).frame(height: 4)
                            Capsule().fill(Color.white)
                                .frame(width: geo.size.width * CGFloat(pct) / 100, height: 4)
                        }
                    }
                    .frame(height: 4)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                }
            }
            .frame(width: fillsWidth ? nil : 240, height: fillsWidth ? nil : 135)
            .aspectRatio(fillsWidth ? 16.0 / 9.0 : nil, contentMode: .fit)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .itemUserDataMenu(item: item, client: client, oneWayWatched: true,
                              onViewDetail: onViewDetail == nil ? nil : { onViewDetail?(item) })
            Text(item.SeriesName ?? item.Name)
                .font(.subheadline).bold()
                .foregroundStyle(Color(UIColor.label))
                .lineLimit(fillsWidth ? 2 : 1)
                .frame(maxWidth: fillsWidth ? .infinity : 240,
                       alignment: .leading)
            if fillsWidth {
                Text(gridSubtitle)
                    .font(.caption)
                    .foregroundColor(Color(UIColor.label).opacity(0.6))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(Color(UIColor.label).opacity(0.6))
                    .lineLimit(1)
                    .frame(maxWidth: 240, alignment: .leading)
            }
        }
        .task(id: item.Id) {
            if item.type == "Episode" {
                tmdbImage = await TMDBClient.shared.fetchEpisodeStillURL(for: item)
                if fillsWidth, let sid = item.SeriesId,
                   let season = item.ParentIndexNumber {
                    seasonTotal = await client.fetchSeasonTotal(seriesId: sid, season: season)
                }
            } else {
                tmdbImage = await TMDBClient.shared.fetchBackdropURL(for: item, size: "w780")
            }
        }
    }

    // 单集图兜底：单集自己的图（TMDB 剧照/服务器图）拉不到时，
    // 退回所属剧集的服务器剧照，别让卡片空白
    private var episodeFallbackURL: URL? {
        guard item.type == "Episode", let sid = item.SeriesId, !sid.isEmpty else { return nil }
        return client.backdropURL(forId: sid, maxWidth: 640)
    }

    private var remainText: String? {
        guard let total = item.RunTimeTicks, total > 0, item.resumeTicks > 0 else { return nil }
        let remain = max(1, Int((total - item.resumeTicks) / 10_000_000 / 60))
        return "还剩 \(remain) 分钟"
    }

    private var subtitle: String {
        var parts: [String] = []
        if item.type == "Episode" {
            if let s = item.ParentIndexNumber, let e = item.IndexNumber {
                parts.append("第\(s)季第\(e)集")
            }
            if fillsWidth, let total = seasonTotal {
                parts.append("共\(total)集")
            }
            if item.SeriesName != nil {
                parts.append(item.Name)
            }
        } else if let y = item.ProductionYear {
            parts.append(String(y))
        }
        return parts.joined(separator: " · ")
    }

    // 全部页副标题拆两行（他 2026-12-02 截图说太丑）：一行是
    // 「第1季第8集 · 共12集」、一行是单集名，各自只占一行，
    // 集名不再被挤到中间断行。行内小卡仍用上面的一行版。
    private var metaText: String {
        var parts: [String] = []
        if item.type == "Episode" {
            if let s = item.ParentIndexNumber, let e = item.IndexNumber {
                parts.append("第\(s)季第\(e)集")
            }
            if let total = seasonTotal {
                parts.append("共\(total)集")
            }
        } else if let y = item.ProductionYear {
            parts.append(String(y))
        }
        return parts.joined(separator: " · ")
    }

    private var episodeNameText: String? {
        guard item.type == "Episode", item.SeriesName != nil else { return nil }
        return item.Name
    }

    // 全部页卡下只留一行：单集名（没有独立集名时退回信息行；
    // 电影就是年份）。第几集/共几集改走图上的徽章，不再拼进
    // 这行字里（拼长串换行、拆两行他都说丑，2026-12-02 定案）。
    private var gridSubtitle: String {
        if item.type == "Episode" {
            return episodeNameText ?? metaText
        }
        return metaText
    }

    private var episodeBadgeText: String? {
        guard item.type == "Episode", let e = item.IndexNumber else { return nil }
        if let total = seasonTotal {
            return "第\(e)/\(total)集"
        }
        return "第\(e)集"
    }
}

/// 「继续观看」查看全部页：双列宽卡（2026-12-02 他试过单列版后
/// 拍板回退到昨天的双列；单列版 ResumeListCard 与 relativeTimeText
/// 随之删除，其余 v2.68/v2.69 的修复不动）
struct WideGridView: View {
    let title: String
    let items: [EmbyItem]
    var onSelect: ((EmbyItem) -> Void)? = nil
    var onPlay: ((EmbyItem) -> Void)? = nil

    // 双列（他 2026-12-01 选的优化 2）：一排两张、一屏看更多。
    // alignment .top 必不可少（他 2026-12-02 截图报「上下错位」）：
    // 网格默认把较矮的卡在行内垂直居中，左右标题行数不同时
    // 两张卡的图顶就不齐；锁顶对齐后图顶永远一条线。
    private let columns = [GridItem(.flexible(), spacing: 14, alignment: .top),
                           GridItem(.flexible(), spacing: 14, alignment: .top)]

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                    ForEach(items) { item in
                        WideCard(item: item, fillsWidth: true, onPlay: onPlay, onViewDetail: onSelect)
                            .contentShape(Rectangle())
                            // 与首页行同规矩：点海报直接播放，
                            // 详情走长按菜单「查看详情」
                            .onTapGesture {
                                if let onPlay { onPlay(item) } else { onSelect?(item) }
                            }
                    }
                }
                .padding()
            }
        }
        .navigationTitle(title)
    }
}

struct PosterRow: View {
    let title: String
    let items: [EmbyItem]
    let gridTitle: String
    let libraryId: String
    // 点卡走点按手势 + 状态驱动导航（与 WideRow 同款）：NavigationLink
    // 在滚动容器里多次实测点不动（v2.42 起的老毛病），不再用链接
    var onSelect: ((EmbyItem) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.title3).bold()
                    .foregroundStyle(Color(UIColor.label))
                Spacer()
                NavigationLink(value: HomeGridRoute.library(title: gridTitle, libraryId: libraryId)) {
                    Text("查看全部")
                        .font(.subheadline)
                        .foregroundColor(Color(UIColor.label).opacity(0.75))
                }
            }
            .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(items) { item in
                        PosterCell(item: item)
                            .contentShape(Rectangle())
                            .onTapGesture { onSelect?(item) }
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

struct PosterGridView: View {
    let title: String
    let loader: () async throws -> [EmbyItem]
    var onSelect: ((EmbyItem) -> Void)? = nil
    @State private var items: [EmbyItem] = []
    @State private var errorText = ""

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 12)]

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                if !errorText.isEmpty {
                    Text(errorText).foregroundColor(.red).font(.footnote).padding()
                }
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(items) { item in
                        PosterCell(item: item)
                            .contentShape(Rectangle())
                            .onTapGesture { onSelect?(item) }
                    }
                }
                .padding()
            }
        }
        .navigationTitle(title)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            items = try await loader()
            errorText = ""
        } catch {
            errorText = "加载失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - Library grid (folder based, kept for reuse)

struct LibraryView: View {
    @EnvironmentObject var client: EmbyClient
    let folder: EmbyItem
    @State private var items: [EmbyItem] = []
    @State private var errorText = ""

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 12)]

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                if !errorText.isEmpty {
                    Text(errorText).foregroundColor(.red).font(.footnote).padding()
                }
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(items) { item in
                        NavigationLink(value: item) {
                            PosterCell(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
        }
        .navigationTitle(folder.Name)
        .task { await load() }
        .refreshable { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .userDataDidChange)) { note in
            if note.userInfo?["itemId"] != nil { return }
            Task { await load() }
        }
    }

    private func load() async {
        do {
            items = try await client.fetchItems(parentId: folder.Id, types: "Movie,Series")
            errorText = ""
        } catch {
            errorText = "加载失败：\(error.localizedDescription)"
        }
    }
}

struct PosterCell: View {
    @EnvironmentObject var client: EmbyClient
    let item: EmbyItem
    // 海报优先 TMDB（他 2026-11-30 定：服务器没有元数据图），
    // TMDB 没匹配到才退回服务器图
    @State private var tmdbPoster: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                if let url = tmdbPoster ?? client.imageURL(item) {
                    CachedAsyncImage(url: url, fallbackURL: client.imageURL(item)) { img in
                        img.resizable().scaledToFill()
                    } placeholder: {
                        Color(UIColor.label).opacity(0.12)
                    }
                    .frame(width: 110, height: 165)
                    .clipped()
                } else {
                    Color(UIColor.label).opacity(0.12)
                        .frame(width: 110, height: 165)
                        .overlay(Image(systemName: "film").foregroundColor(Color(UIColor.label).opacity(0.6)))
                }
                if item.UserData?.Played != true, let pct = item.UserData?.PlayedPercentage, pct > 0, pct < 100 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.black.opacity(0.45)).frame(height: 4)
                            Capsule().fill(Color.white)
                                .frame(width: geo.size.width * CGFloat(pct) / 100, height: 4)
                        }
                    }
                    .frame(height: 4)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(item.Name)
                .font(.subheadline)
                .foregroundStyle(Color(UIColor.label))
                .lineLimit(2)
                .frame(width: 110, alignment: .leading)
            if let y = item.ProductionYear {
                Text(String(y)).font(.caption2).foregroundColor(Color(UIColor.label).opacity(0.65))
            }
        }
        .task(id: item.Id) {
            tmdbPoster = await TMDBClient.shared.fetchPosterURL(for: item)
        }
        // No long-press mark menu here (his rule, 2026-12-01):
        // only the home Continue Watching cards (WideCard) and
        // the detail page's episode rows offer it.
    }
}

extension Notification.Name {
    /// A card long-press action changed an item's user data
    /// (played mark / resume position); lists reload on it.
    static let userDataDidChange = Notification.Name("userDataDidChange")
}

/// 本地收藏（无服务器资源）的海报卡：与 PosterCell 同尺寸，
/// 图直接用收藏时存下的 TMDB 海报地址
struct LocalPosterCell: View {
    let mark: LocalWorkMark

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let s = mark.poster, let url = URL(string: s) {
                    CachedAsyncImage(url: url) { img in
                        img.resizable().scaledToFill()
                    } placeholder: {
                        Color(UIColor.label).opacity(0.12)
                    }
                    .frame(width: 110, height: 165)
                    .clipped()
                } else {
                    Color(UIColor.label).opacity(0.12)
                        .frame(width: 110, height: 165)
                        .overlay(Image(systemName: "film").foregroundColor(Color(UIColor.label).opacity(0.6)))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(mark.title)
                .font(.subheadline)
                .foregroundStyle(Color(UIColor.label))
                .lineLimit(2)
                .frame(width: 110, alignment: .leading)
            if let y = mark.year {
                Text(String(y)).font(.caption2).foregroundColor(Color(UIColor.label).opacity(0.65))
            }
        }
    }
}

/// 首页「我的收藏」行：服务器收藏（海报卡）在前，本地收藏
/// （TMDB 作品）在后，同一行横滑；「查看全部」进混合网格页
struct FavoritesRow: View {
    let serverItems: [EmbyItem]
    let localMarks: [LocalWorkMark]
    var onSelect: ((EmbyItem) -> Void)? = nil
    var onSelectLocal: ((TMDBWork) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("我的收藏")
                    .font(.title3).bold()
                    .foregroundStyle(Color(UIColor.label))
                Spacer()
                NavigationLink(value: HomeGridRoute.favorites(title: "我的收藏", items: serverItems, locals: localMarks)) {
                    Text("查看全部")
                        .font(.subheadline)
                        .foregroundColor(Color(UIColor.label).opacity(0.75))
                }
            }
            .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(serverItems) { item in
                        PosterCell(item: item)
                            .contentShape(Rectangle())
                            .onTapGesture { onSelect?(item) }
                    }
                    ForEach(localMarks) { mark in
                        LocalPosterCell(mark: mark)
                            .contentShape(Rectangle())
                            .onTapGesture { onSelectLocal?(mark.work) }
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

/// 「我的收藏」查看全部页：服务器收藏与本地收藏混排的海报网格
struct FavoritesGridView: View {
    let title: String
    let items: [EmbyItem]
    let locals: [LocalWorkMark]
    var onSelect: ((EmbyItem) -> Void)? = nil
    var onSelectLocal: ((TMDBWork) -> Void)? = nil

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 12)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(items) { item in
                    PosterCell(item: item)
                        .contentShape(Rectangle())
                        .onTapGesture { onSelect?(item) }
                }
                ForEach(locals) { mark in
                    LocalPosterCell(mark: mark)
                        .contentShape(Rectangle())
                        .onTapGesture { onSelectLocal?(mark.work) }
                }
            }
            .padding()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }
}

extension View {
    /// Long-press actions for item cards (he picked it 2026-12-01):
    /// 标记已看 / 标记未看, plus 移出继续观看 when the item holds a
    /// resume position — that one clears the position WITHOUT a
    /// played mark. System contextMenu by his final pick
    /// (2026-12-01): custom overlays kept getting clipped by the
    /// scroll containers; the system menu is presented in its own
    /// layer and is always fully visible. Actions post
    /// .userDataDidChange so lists refresh.
    func itemUserDataMenu(item: EmbyItem, client: EmbyClient, oneWayWatched: Bool = false,
                          detailStyle: Bool = false, priorEpisodeIds: [String] = [],
                          followingPlayedIds: [String] = [],
                          onViewDetail: (() -> Void)? = nil,
                          onPlay: (() -> Void)? = nil) -> some View {
        self.modifier(ItemUserDataMenu(item: item, client: client, oneWayWatched: oneWayWatched,
                                       detailStyle: detailStyle, priorEpisodeIds: priorEpisodeIds,
                                       followingPlayedIds: followingPlayedIds,
                                       onViewDetail: onViewDetail,
                                       onPlay: onPlay))
    }
}

/// System context menu (his pick, 2026-12-01 21:53, after three
/// custom attempts): the menu is presented by the system in its
/// own layer, so it can never be clipped by a scroll container,
/// covered by a neighbour, or shown incomplete — the three
/// failures of the per-card overlays (v2.65 pressed the title
/// lines, v2.66 was clipped to a sliver by the home rows).
/// Tap-elsewhere and scroll dismissal are native too. The known
/// trade-off he accepted: the system lifts the card as the menu's
/// preview. Actions post .userDataDidChange so lists refresh.
private struct ItemUserDataMenu: ViewModifier {
    let item: EmbyItem
    let client: EmbyClient
    /// 首页版（他 2026-12-03 20:51 选的方案 1）：固定单向
    /// 「标记已观看」，点了只标已看、没有「标记未看」；已看完
    /// 的卡片不显示这一项——但已看完又挂着未看完进度时例外
    /// 显示（冲突优化，他 2026-12-03 22:00 定的，见 body 处）
    var oneWayWatched: Bool = false
    /// 详情页剧集版（他 2026-12-03 21:02 照参考图定、21:11
    /// 修正、22:08 再定）：三项永远都在——「标记已观看」、
    /// 「清除播放进度」、「标记已观看到这集」；不能做的动作
    /// 置灰不可点，不整项隐藏（已看完且没进度时第一项置灰、
    /// 没进度时第二项置灰、第 1 集时第三项置灰）
    var detailStyle: Bool = false
    /// 本集之前同季各集的 Id（不含本集）；非空才显示
    /// 「标记已观看到这集」
    var priorEpisodeIds: [String] = []
    /// 本集之后同季、当前已标已看的各集 Id：「标记已观看
    /// 到这集」的精确口径（他 2026-12-03 22:44 定的）下，
    /// 这批要一并改回未看，让「看到这集」就是停在这集
    var followingPlayedIds: [String] = []
    /// 首页继续观看卡专用（他 2026-12-03 21:18 加的、22:19
    /// 改位置）：非空时菜单在「标记已观看」下面出「查看详情」，
    /// 点了走宿主给的导航回调
    var onViewDetail: (() -> Void)? = nil
    /// 详情页剧集专用（他 2026-12-05 定的）：非空时菜单第一项
    /// 出「播放」，点了走宿主的播放回调
    var onPlay: (() -> Void)? = nil

    private var hasResume: Bool { item.resumeTicks > 0 }
    private var oneWay: Bool { oneWayWatched || detailStyle }

    func body(content: Content) -> some View {
        content.contextMenu {
            if let onPlay {
                Button {
                    onPlay()
                } label: {
                    Label("播放", systemImage: "play.fill")
                }
            }
            if oneWay {
                // 「标记已观看」的统一规矩（磊哥 2026-12-03 22:06
                // 亲口定的）：点了它，就把本地和服务器的播放进度
                // 一起清除、服务器标记成已观看。详情页版三项菜单
                // 永远都在（他 22:08 定的）：已看完又没进度时这
                // 一项没事可做，置灰不可点；已看完但还挂着进度
                // 时（实锤冲突：《Doctor X》第 8 集 Played=true
                // 又挂着 35%）可以点，点下把残留进度清掉对齐。
                // 首页版维持原来的：已看完就不显示这一项。
                if detailStyle || item.UserData?.Played != true || hasResume {
                    Button {
                        let clear = hasResume
                        NotificationCenter.default.post(name: .userDataDidChange, object: nil,
                            userInfo: ["itemId": item.Id, "action": "played"])
                        if clear {
                            NotificationCenter.default.post(name: .userDataDidChange, object: nil,
                                userInfo: ["itemId": item.Id, "action": "clearProgress"])
                        }
                        Task {
                            // 结果要出胶囊（他 2026-12-03 22:37
                            // 定的）：成功绿勾、失败红叉，不再 try?
                            // 闷声失败
                            do {
                                try await client.setPlayed(itemId: item.Id, played: true)
                                if clear { try await client.clearProgress(itemId: item.Id) }
                                ToastCenter.shared.show("已标记已观看")
                            } catch {
                                ToastCenter.shared.show("标记失败", ok: false)
                            }
                            NotificationCenter.default.post(name: .userDataDidChange, object: nil)
                        }
                    } label: {
                        Label("标记已观看", systemImage: "checkmark.circle")
                    }
                    .disabled(detailStyle && item.UserData?.Played == true && !hasResume)
                }
            } else {
            Button {
                let target = item.UserData?.Played != true
                // Optimistic (his complaint, 2026-12-01: "怎么还有
                // 延迟"): patch the local lists FIRST so the card
                // reacts the instant the menu closes; the API call
                // runs after, and a plain second post reconciles
                // with a full reload once it lands.
                NotificationCenter.default.post(name: .userDataDidChange, object: nil,
                    userInfo: ["itemId": item.Id, "action": target ? "played" : "unplayed"])
                // 标已看时同样清进度（磊哥 2026-12-03 22:06 的
                // 统一规矩，见上面单向分支）；标未看不动进度
                let clear = target && hasResume
                if clear {
                    NotificationCenter.default.post(name: .userDataDidChange, object: nil,
                        userInfo: ["itemId": item.Id, "action": "clearProgress"])
                }
                Task {
                    do {
                        try await client.setPlayed(itemId: item.Id, played: target)
                        if clear { try await client.clearProgress(itemId: item.Id) }
                        ToastCenter.shared.show(target ? "已标记已看" : "已标记未看")
                    } catch {
                        ToastCenter.shared.show("标记失败", ok: false)
                    }
                    NotificationCenter.default.post(name: .userDataDidChange, object: nil)
                }
            } label: {
                Label(item.UserData?.Played == true ? "标记未看" : "标记已看",
                      systemImage: item.UserData?.Played == true ? "eye.slash" : "checkmark.circle")
            }
            }
            // 首页继续观看卡的「查看详情」排在「标记已观看」
            // 下面（磊哥 2026-12-03 22:19 改的，21:18 时还是
            // 第一项，他试用后要求换位）
            if let onViewDetail {
                Button {
                    onViewDetail()
                } label: {
                    Label("查看详情", systemImage: "info.circle")
                }
            }
            if detailStyle {
                // 详情页版「清除播放进度」：常驻显示，没播放进度
                // 时置灰不可点（他 2026-12-03 21:11 定的）；动作
                // 只清这一集的进度，不走 clearResume 那套移出逻辑
                Button {
                    NotificationCenter.default.post(name: .userDataDidChange, object: nil,
                        userInfo: ["itemId": item.Id, "action": "clearProgress"])
                    Task {
                        // 和标记一样出成功/失败胶囊（他
                        // 2026-12-03 22:38 补的：「清除播放进度
                        // 也是一样的」）
                        do {
                            try await client.clearProgress(itemId: item.Id)
                            ToastCenter.shared.show("已清除播放进度")
                        } catch {
                            ToastCenter.shared.show("清除失败", ok: false)
                        }
                        NotificationCenter.default.post(name: .userDataDidChange, object: nil)
                    }
                } label: {
                    Label("清除播放进度", systemImage: "arrow.counterclockwise.circle")
                }
                .disabled(!hasResume)
            } else if hasResume {
                Button(role: .destructive) {
                    NotificationCenter.default.post(name: .userDataDidChange, object: nil,
                        userInfo: ["itemId": item.Id, "action": "clearResume"])
                    Task {
                        do {
                            try await client.clearResume(itemId: item.Id)
                            ToastCenter.shared.show("已移出继续观看")
                            // 成功后别再发无参通知：首页收到无参
                            // 通知会整页重拉，而这台服务器的继续
                            // 观看列表慢半拍（2026-12-04 日志实锤：
                            // hide 完当场查仍 stillListed=true），
                            // 重拉会把刚移出的卡又拉回来。补一发
                            // 带参的，首页只做本地移除、不对账。
                            NotificationCenter.default.post(name: .userDataDidChange, object: nil,
                                userInfo: ["itemId": item.Id, "action": "clearResume"])
                        } catch {
                            ToastCenter.shared.show("移出失败", ok: false)
                            NotificationCenter.default.post(name: .userDataDidChange, object: nil)
                        }
                    }
                } label: {
                    Label("移出继续观看", systemImage: "clock.badge.xmark")
                }
            }
            if detailStyle {
                // 三项永远都在（磊哥 2026-12-03 22:08 定的）：
                // 第 1 集前面没有集数可带，这一项置灰不可点，
                // 不再整项隐藏
                Button {
                    // 精确口径（他 2026-12-03 22:44 选的）：标到
                    // 这集 = 停在这集。本集连同之前同季各集标
                    // 已看；本集之后同季、当前已标已看的各集
                    // 改回未看（标未看方向不动进度，老规矩）。
                    // 先逐集发乐观更新（详情页就地打勾/去勾），
                    // 再逐集写服务器，最后发一次无参通知整页
                    // 对账重拉
                    let ids = priorEpisodeIds + [item.Id]
                    for id in ids {
                        NotificationCenter.default.post(name: .userDataDidChange, object: nil,
                            userInfo: ["itemId": id, "action": "played"])
                    }
                    for id in followingPlayedIds {
                        NotificationCenter.default.post(name: .userDataDidChange, object: nil,
                            userInfo: ["itemId": id, "action": "unplayed"])
                    }
                    Task {
                        var failed = false
                        for id in ids {
                            do { try await client.setPlayed(itemId: id, played: true) }
                            catch { failed = true }
                        }
                        for id in followingPlayedIds {
                            do { try await client.setPlayed(itemId: id, played: false) }
                            catch { failed = true }
                        }
                        ToastCenter.shared.show(failed ? "标记失败" : "已标记已观看到这集", ok: !failed)
                        NotificationCenter.default.post(name: .userDataDidChange, object: nil)
                    }
                } label: {
                    Label("标记已观看到这集", systemImage: "checkmark.circle.fill")
                }
                .disabled(priorEpisodeIds.isEmpty)
            }
        }
    }
}

// MARK: - Series episodes (legacy list page, kept for reuse)

struct SeriesView: View {
    @EnvironmentObject var client: EmbyClient
    let series: EmbyItem
    @State private var episodes: [EmbyItem] = []
    @State private var errorText = ""

    var body: some View {
        ZStack {
            AppBackground()
            List {
                if !errorText.isEmpty {
                    Text(errorText).foregroundColor(.red).font(.footnote)
                }
                if let ov = series.Overview, !ov.isEmpty {
                    Text(ov).font(.footnote).foregroundColor(.secondary)
                }
                ForEach(episodes) { ep in
                    NavigationLink(value: ep) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(episodeTitle(ep)).font(.body)
                            if ep.UserData?.Played != true, let pct = ep.UserData?.PlayedPercentage, pct > 0, pct < 100 {
                                Text("看到 \(Int(pct))%").font(.caption).foregroundColor(.orange)
                            } else if ep.UserData?.Played == true {
                                Text("已看完").font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
        }
        .navigationTitle(series.Name)
        .task {
            do {
                episodes = try await client.fetchEpisodes(seriesId: series.Id)
                errorText = ""
            } catch {
                errorText = "加载失败：\(error.localizedDescription)"
            }
        }
    }

    private func episodeTitle(_ ep: EmbyItem) -> String {
        if let s = ep.ParentIndexNumber, let e = ep.IndexNumber {
            return "第\(s)季 第\(e)集 · \(ep.Name)"
        }
        return ep.Name
    }
}

// MARK: - Detail (movie / series / episode, redesigned)

struct DetailView: View {
    @EnvironmentObject var client: EmbyClient
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    let item: EmbyItem
    /// Non-nil when the page was entered from a TMDB search hit
    /// or recommendation (his merge, 2026-12-02: ONE detail page
    /// with a resource check — has a library resource → the full
    /// page with Play; none → the same page fed by TMDB data,
    /// play capsule reading 「未加载到相关资源」). The check is
    /// resolveTMDBMatch(): a hit swaps in the real item page
    /// (this same view via ItemDestination); no hit keeps this
    /// instance in no-resource mode (tmdbMode).
    let tmdbWork: TMDBWork?
    @State private var tmdbHit: EmbyItem?
    @State private var tmdbResolved = false
    @State private var tmdbMeta = TMDBWorkMeta()
    @State private var tmdbSeasons: [TMDBSeason] = []
    @State private var tmdbEpisodes: [TMDBEpisode] = []
    @State private var tmdbSeasonSelected = 1

    init(item: EmbyItem) {
        self.item = item
        self.tmdbWork = nil
    }

    init(tmdbWork: TMDBWork) {
        self.tmdbWork = tmdbWork
        self.item = EmbyItem.tmdbPlaceholder(tmdbWork)
    }

    private var tmdbMode: Bool { tmdbWork != nil && tmdbHit == nil }

    @State private var detail: EmbyItem?
    @State private var rootItem: EmbyItem?
    @State private var episodes: [EmbyItem] = []
    @State private var people: [EmbyPerson] = []
    @State private var selectedSeason: Int?
    @State private var didJumpToResume = false
    @State private var selectedPerson: EmbyPerson?
    @State private var playItem: EmbyItem?
    // Detail-page PROBE instance (was the playback precache
    // until 2026-12-03 01:36): a hidden player instance loads
    // the play target while he reads the page, but since his
    // option-1 decision it is NEVER adopted for playback —
    // adoption kept poisoning the video geometry. Its only job
    // now is feeding the media-info probe (real track data the
    // server APIs never return). Playback always cold-starts a
    // fresh instance; the 64KB prewarm still runs alongside.
    @State private var precache = PrecacheBox()
    // Keys the hidden probe view; kept constant now that the
    // box is never consumed (target changes flow through the
    // coordinator's own URL handling).
    @State private var precacheGen = 0
    @State private var mediaInfoExpanded = false
    @State private var mediaInfoItem: EmbyItem? = nil
    @State private var mediaInfoFetchedSources: [EmbyMediaSource]? = nil
    @State private var mediaInfoProbe: MPVStreamProbe? = nil
    @State private var mediaInfoLoading = false
    @State private var logoURL: URL?
    @State private var isFavorite = false
    // 追剧日历（2026-12-05 新功能）：详情页爱心旁边的日历钮，
    // 状态以 TMDB id 对本机追剧名单为准。
    @State private var followTmdbId: Int?
    @State private var isFollowing = false
    // 无资源（TMDB）模式下的本地收藏/标记已看（服务器模式不用）
    @State private var localFavorite = false
    @State private var localWatched = false
    @State private var localTrailers: [EmbyItem] = []
    @State private var webTrailer: TrailerWebTarget?
    @State private var tmdbTrailers: [(name: String, url: String)] = []
    @State private var stills: [URL] = []
    @State private var isPlayed = false
    @State private var stillViewer: StillViewerTarget?
    // 已成功加载过的条目 id：切底部 tab 再切回来时 .task 会重跑，
    // load() 开头先重置全部状态再重拉，页面会闪一下、内容重排
    // （他 2026-12-01 反馈「屏幕動一下」）；同一条目加载过就跳过
    @State private var loadedForId: String?

    private var current: EmbyItem { detail ?? rootItem ?? item }
    private var isSeries: Bool { current.type == "Series" }

    var body: some View {
        ZStack {
            if let hit = tmdbHit {
                DetailView(item: hit)
                    .id(hit.Id)
            } else {
                detailBody
            }
        }
        // Back navigation is the SYSTEM back button (his
        // call 2026-12-03 01:21: every page-level back/close
        // button becomes the system one). This page no longer
        // hides the navigation bar nor draws its own button —
        // the bar's glass chevron floats over the header image
        // (the scroll view ignores the top safe area), exactly
        // like the home grid pages he compared it against. The
        // old custom button (and its suppressBackButton
        // machinery for the TMDB swap-in) is gone: the system
        // owns the one button for the pushed screen, so the
        // double-button and dead-tap failures cannot recur.
        .task {
            if tmdbWork != nil {
                await resolveTMDBMatch()
                await loadTMDBExtras()
            }
        }
    }

    private var detailBody: some View {
        ZStack {
            detailGradientBackground
            // Hidden probe player: FULL-SIZE but effectively
            // invisible (opacity 0.01, under the scroll view,
            // hit-testing off); its mpv instance loads the play
            // target (capped, paused, silent) purely so the
            // media-info section can read real track data from
            // it. It is never adopted for playback anymore
            // (2026-12-03 01:36) — its geometry quirks are
            // irrelevant to probing.
            if let target = precacheTarget {
                MPVPlayerView(coordinator: precache.coordinator,
                              url: client.directStreamURL(target),
                              options: precacheOptions(for: target))
                    .id(precacheGen)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(0.01)
                    .allowsHitTesting(false)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    posterHeader
                    VStack(alignment: .leading, spacing: 22) {
                        playBlock
                        overviewBlock
                        if isSeries {
                            episodesBlock
                        }
                        trailersBlock
                        stillsBlock
                        castBlock
                        if tmdbWork == nil {
                            mediaInfoBlock
                        }
                    }
                    .padding(.horizontal)
                    .padding(.top, 18)
                    .padding(.bottom, 28)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .ignoresSafeArea(edges: .top)
            .noOverscroll()
        }
        .fullScreenCover(item: $playItem, onDismiss: {
            Task { await refreshAfterPlayback() }
        }) { p in
            // Playback ALWAYS starts a fresh player instance
            // (his pick 2026-12-03 01:36, option 1): adopting
            // the detail page's hidden instance kept poisoning
            // the video geometry (black / garbled / portrait
            // strip across v2.85-v2.88). The hidden instance
            // survives only as the media-info probe.
            PlayerScreen(item: p)
        }
        .sheet(item: $selectedPerson) { person in
            PersonView(person: person)
        }
        .fullScreenCover(item: $webTrailer) { target in
            TrailerPlayerView(target: target)
        }
        .fullScreenCover(item: $stillViewer) { target in
            StillViewer(urls: target.urls, startIndex: target.index)
        }
        .task { await load() }
        // Prewarm the play target's stream once it is known (and
        // again if it changes, e.g. the resume episode resolves
        // after the episode list lands): see prewarmStream.
        .task(id: precacheTarget?.Id) {
            precache.targetId = precacheTarget?.Id
            if let target = precacheTarget { client.prewarmStream(for: target) }
        }
        // Long-press actions on episode cards (mark watched / clear
        // resume) post this; refresh the episode strip in place.
        .onReceive(NotificationCenter.default.publisher(for: .userDataDidChange)) { note in
            // Optimistic pass: patch the episode in place so its
            // played mark / progress bar reacts instantly.
            if let id = note.userInfo?["itemId"] as? String,
               let action = note.userInfo?["action"] as? String,
               let idx = episodes.firstIndex(where: { $0.Id == id }) {
                if episodes[idx].UserData == nil {
                    episodes[idx].UserData = EmbyItem.ItemUserData(
                        PlaybackPositionTicks: nil, Played: nil, PlayedPercentage: nil,
                        IsFavorite: nil, PlayCount: nil, LastPlayedDate: nil)
                }
                switch action {
                case "played": episodes[idx].UserData?.Played = true
                case "unplayed": episodes[idx].UserData?.Played = false
                case "clearResume", "clearProgress":
                    episodes[idx].UserData?.PlaybackPositionTicks = 0
                    episodes[idx].UserData?.PlayedPercentage = 0
                default: break
                }
                return
            }
            Task {
                if let d = try? await client.fetchItemDetail(id: current.Id) { detail = d }
                if isSeries {
                    episodes = (try? await client.fetchEpisodes(seriesId: current.Id)) ?? episodes
                }
            }
        }
    }

    // The header is built on a fixed-size clear base with overlays only:
    // an overlay can never change the layout, so the backdrop's intrinsic
    // image size (1920 wide) has no way to push the bottom row off-screen,
    // which is what three rounds of GeometryReader/ZStack framing failed
    // to prevent.
    // MARK: page background (fixed gradient, not poster-derived)

    private var detailGradientBackground: some View {
        // 渐变两版他都不满意（太浅看不出、加深也不合意），2026-11-30
        // 他定：改纯色——浅色纯白、深色纯黑
        (colorScheme == .light ? Color.white : Color.black)
            .ignoresSafeArea()
    }

    // MARK: poster header (reference layout: poster card, centred
    // logo + meta line, action row below in playBlock)

    private var posterHeader: some View {
        VStack(spacing: 14) {
            ZStack(alignment: .bottom) {
                // 封面图底部渐隐进页面背景（他 2026-11-30 看截图说图与背景
                // 有一道硬边、不美观）：图+压暗层一组套渐隐遮罩，下方约
                // 三成高度逐渐透明、露出底下的纯色背景，看起来融为一体
                ZStack {
                    if let w = tmdbWork {
                        Group {
                            // Works arriving without a backdrop
                            // (e.g. followed from the calendar,
                            // whose stored entries predate the
                            // backdrop field) fall back to the
                            // backdrop in the TMDB meta loaded by
                            // loadTMDBExtras.
                            if let url = w.backdropURL ?? tmdbMeta.backdropURL {
                                CachedAsyncImage(url: url) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: {
                                    Color(UIColor.label).opacity(0.08)
                                }
                            } else {
                                Color(UIColor.label).opacity(0.08)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                    } else {
                        BackdropImageView(item: current, placeholder: Color(UIColor.label).opacity(0.08))
                    }
                    LinearGradient(colors: [.clear, .black.opacity(0.45)],
                                   startPoint: .center, endPoint: .bottom)
                }
                .mask(
                    LinearGradient(stops: [
                        .init(color: .black, location: 0.68),
                        .init(color: .clear, location: 1.0)
                    ], startPoint: .top, endPoint: .bottom)
                )
                // Logo 位置：最初抬到 64 避开渐隐区，他 2026-11-30 说再
                // 下调一点，改 40（下半截会轻微压到渐隐上沿）
                TitleLogoView(logoURL: logoURL, title: tmdbWork?.title ?? current.Name, height: 50, centered: true)
                    .shadow(color: .black.opacity(0.5), radius: 8, x: 0, y: 2)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 40)
            }
            // 顶部图曾按他要求从 16:9 扩到 3:2，但主体偏右的剧照被
            // 裁得更狠、半张脸出框（他 2026-11-30 截图说改得不像样子），
            // 改回 16:9 的已知良好状态
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            if !genreLine.isEmpty || !restLine.isEmpty {
                VStack(spacing: 3) {
                    if !genreLine.isEmpty {
                        Text(genreLine)
                            .font(.subheadline).bold()
                            .foregroundColor(Color(UIColor.label))
                            .multilineTextAlignment(.center)
                    }
                    if !restLine.isEmpty {
                        Text(restLine)
                            .font(.footnote)
                            .foregroundColor(Color(UIColor.label).opacity(0.65))
                            .multilineTextAlignment(.center)
                    }
                }
            }
        }
    }

    private var genreLine: String {
        if tmdbWork != nil {
            return tmdbMeta.genres.prefix(3).joined(separator: "/")
        }
        return (current.Genres ?? []).prefix(3).map(genreZH).joined(separator: "/")
    }

    private var restLine: String {
        if tmdbWork != nil {
            return [tmdbMeta.dateText, tmdbMeta.country, tmdbMeta.runtimeText]
                .compactMap { $0 }
                .joined(separator: " · ")
        }
        var parts: [String] = []
        if let d = premiereText { parts.append(d) }
        if let c = countryText { parts.append(c) }
        if let t = current.RunTimeTicks, t > 0 { parts.append(formatDuration(t)) }
        return parts.joined(separator: " · ")
    }

    private var premiereText: String? {
        guard let raw = current.PremiereDate, raw.count >= 10 else {
            return current.ProductionYear.map(String.init)
        }
        let comps = raw.prefix(10).split(separator: "-")
        guard comps.count == 3, let y = Int(comps[0]), let m = Int(comps[1]), let d = Int(comps[2]) else {
            return current.ProductionYear.map(String.init)
        }
        return "\(y)年\(m)月\(d)日"
    }

    private var countryText: String? {
        guard let raw = current.ProductionLocations?.first else { return nil }
        let map: [String: String] = [
            "United States of America": "美国", "United States": "美国",
            "China": "中国", "Japan": "日本", "South Korea": "韩国", "Korea": "韩国",
            "United Kingdom": "英国", "France": "法国", "Germany": "德国",
            "Canada": "加拿大", "Australia": "澳大利亚", "India": "印度",
            "Hong Kong": "香港", "Taiwan": "台湾", "Italy": "意大利",
            "Spain": "西班牙", "Russia": "俄罗斯", "Thailand": "泰国"
        ]
        return map[raw] ?? raw
    }

    // MARK: trailers (local files play in-app; remote links open out)

    private var remoteTrailers: [EmbyItem.RemoteTrailer] {
        (current.RemoteTrailers ?? []).filter { ($0.Url ?? "").hasPrefix("http") }
    }

    /// TMDB-sourced online trailers, minus any the server already
    /// listed (same YouTube video id).
    private var tmdbTrailerList: [(name: String, url: String)] {
        let existing = Set(remoteTrailers.compactMap { t in t.Url.flatMap { youtubeVideoID($0) } })
        return tmdbTrailers.filter { t in
            guard let vid = youtubeVideoID(t.url) else { return true }
            return !existing.contains(vid)
        }
    }

    @ViewBuilder
    private var trailersBlock: some View {
        if !localTrailers.isEmpty || !remoteTrailers.isEmpty || !tmdbTrailerList.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("预告片")
                    .font(.headline)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(localTrailers) { t in
                            trailerCard(title: t.Name, imageURL: client.backdropURL(t)) {
                                playItem = t
                            }
                        }
                        ForEach(Array(remoteTrailers.enumerated()), id: \.offset) { _, t in
                            trailerCard(title: t.Name ?? "预告片", imageURL: nil) {
                                // Online trailers play in-app (his rule: no
                                // jumping out to another app/browser).
                                if let u = t.Url, let url = URL(string: u) {
                                    webTrailer = TrailerWebTarget(url: url)
                                }
                            }
                        }
                        ForEach(Array(tmdbTrailerList.enumerated()), id: \.offset) { _, t in
                            trailerCard(title: t.name, imageURL: youtubeVideoID(t.url).flatMap { URL(string: "https://img.youtube.com/vi/\($0)/hqdefault.jpg") }) {
                                if let url = URL(string: t.url) {
                                    webTrailer = TrailerWebTarget(url: url)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func trailerCard(title: String, imageURL: URL?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    if let imageURL {
                        CachedAsyncImage(url: imageURL) { img in
                            img.resizable().scaledToFill()
                        } placeholder: {
                            Color(UIColor.label).opacity(0.10)
                        }
                    } else {
                        Color(UIColor.label).opacity(0.10)
                    }
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 34))
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.45), radius: 6)
                }
                .frame(width: 200, height: 112)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                // No title text under the trailer card (his call
                // 2026-12-03); the card is image-only now.
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: stills (stills strip from TMDB, tap to view full-screen)

    @ViewBuilder
    private var stillsBlock: some View {
        if !stills.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("剧照")
                    .font(.headline)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(Array(stills.enumerated()), id: \.offset) { idx, u in
                            Button {
                                stillViewer = StillViewerTarget(urls: stills, index: idx)
                            } label: {
                                CachedAsyncImage(url: u) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: {
                                    Color(UIColor.label).opacity(0.10)
                                }
                                .frame(width: 240, height: 135)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func genreZH(_ g: String) -> String {
        switch g.lowercased() {
        case "sci-fi & fantasy": return "科幻奇幻"
        case "science fiction": return "科幻"
        case "fantasy": return "奇幻"
        case "drama": return "剧情"
        case "comedy": return "喜剧"
        case "action": return "动作"
        case "adventure": return "冒险"
        case "animation": return "动画"
        case "crime": return "犯罪"
        case "documentary": return "纪录片"
        case "horror": return "恐怖"
        case "mystery": return "悬疑"
        case "romance": return "爱情"
        case "thriller": return "惊悚"
        case "family": return "家庭"
        case "history": return "历史"
        case "music": return "音乐"
        case "war": return "战争"
        case "western": return "西部"
        case "reality": return "真人秀"
        case "talk": return "脱口秀"
        case "news": return "新闻"
        case "kids": return "儿童"
        default: return g
        }
    }

    private var qualityText: String? {
        if let h = current.Height {
            if h >= 2000 { return "4K" }
            if h >= 1000 { return "1080P" }
            if h >= 700 { return "720P" }
            return nil
        }
        if let w = current.Width {
            if w >= 3800 { return "4K" }
            if w >= 1900 { return "1080P" }
            if w >= 1200 { return "720P" }
        }
        return nil
    }

    // MARK: play button + resume progress

    /// The episode playback resumes at — the single source of truth
    /// shared by the play button, the initial season pick and the
    /// episode strip's auto-scroll, so all three always agree with
    /// Continue Watching. (The old code took the FIRST episode with
    /// a saved position, which is often an earlier episode than the
    /// one Continue Watching shows — his 2026-12-01 report that the
    /// two progress readings disagreed.) Priority: the episode
    /// Continue Watching handed us, else the most recently played
    /// episode still holding a position, else the last such episode
    /// in list order.
    private var resumeEpisode: EmbyItem? {
        guard isSeries, !episodes.isEmpty else { return nil }
        if item.type == "Episode",
           let match = episodes.first(where: { $0.Id == item.Id }),
           match.resumeTicks > 0 {
            return match
        }
        let withPosition = episodes.filter { $0.resumeTicks > 0 }
        guard !withPosition.isEmpty else { return nil }
        if withPosition.contains(where: { !($0.UserData?.LastPlayedDate ?? "").isEmpty }) {
            return withPosition.max(by: {
                ($0.UserData?.LastPlayedDate ?? "") < ($1.UserData?.LastPlayedDate ?? "")
            })
        }
        return withPosition.last
    }

    private var playTarget: EmbyItem? {
        if isSeries {
            if episodes.isEmpty { return nil }
            if let r = resumeEpisode { return r }
            if let u = episodes.first(where: { $0.UserData?.Played != true }) { return u }
            return episodes.first
        }
        return current
    }

    @ViewBuilder
    private var playBlock: some View {
        if tmdbWork != nil {
            tmdbPlayBlock
        } else if let target = playTarget {
            HStack(spacing: 10) {
                Button {
                    playItem = target
                } label: {
                    Label(playLabel(target), systemImage: "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundColor(Color(UIColor.label))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .glassEffect(.regular, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                HStack(spacing: 2) {
                    favoriteIconButton
                    playedIconButton
                    if isSeries { followIconButton }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .glassEffect(.regular, in: Capsule())
            }
        }
    }

    /// The resource check's negative arm (his wording, verbatim):
    /// same capsule shape as the live play block, but inert. The
    /// favourite/played buttons stay live in this mode — they
    /// write to the local marks store (his ask 2026-12-03: works
    /// the server doesn't have must be favouritable/markable
    /// too). While the library match is still resolving the play
    /// capsule shows a spinner instead.
    private var tmdbPlayBlock: some View {
        HStack(spacing: 10) {
            Group {
                if !tmdbResolved {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("加载中")
                            .font(.system(size: 16, weight: .bold))
                    }
                } else {
                    Label("未加载到相关资源", systemImage: "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .foregroundColor(Color(UIColor.label))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .glassEffect(.regular, in: Capsule())
            .contentShape(Capsule())
            HStack(spacing: 2) {
                Button {
                    toggleLocalFavorite()
                } label: {
                    Image(systemName: localFavorite ? "heart.fill" : "heart")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(localFavorite ? .red : Color(UIColor.label))
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button {
                    toggleLocalWatched()
                } label: {
                    Image(systemName: localWatched ? "checkmark.circle.fill" : "checkmark.circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(localWatched ? .green : Color(UIColor.label))
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if tmdbWork?.mediaType == "tv" { followIconButton }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .glassEffect(.regular, in: Capsule())
        }
    }

    private var favoriteIconButton: some View {
        Button {
            toggleFavorite()
        } label: {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(isFavorite ? .red : Color(UIColor.label))
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var playedIconButton: some View {
        Button {
            togglePlayed()
        } label: {
            Image(systemName: isPlayed ? "checkmark.circle.fill" : "checkmark.circle")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(isPlayed ? .green : Color(UIColor.label))
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 追剧日历钮（爱心旁边，他 2026-12-05 定的位置）：剧集才有，
    /// 点一下加入追剧、再点移出，选中态蓝色。
    private var followIconButton: some View {
        Button {
            toggleFollow()
        } label: {
            Image(systemName: isFollowing ? "calendar.badge.checkmark" : "calendar.badge.plus")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(isFollowing ? .blue : Color(UIColor.label))
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func refreshFollowState() {
        if let w = tmdbWork {
            followTmdbId = w.tmdbId
            isFollowing = FollowStore.contains(tmdbId: w.tmdbId)
            return
        }
        guard isSeries else { return }
        Task {
            let tid = await TMDBClient.shared.tmdbId(for: current)
            followTmdbId = tid
            isFollowing = tid.map { FollowStore.contains(tmdbId: $0) } ?? false
        }
    }

    private func toggleFollow() {
        if let w = tmdbWork {
            let entry = FollowEntry(tmdbId: w.tmdbId, embyId: tmdbHit?.Id,
                                    title: w.title,
                                    poster: w.posterURL?.absoluteString,
                                    year: w.year,
                                    backdrop: w.backdropURL?.absoluteString)
            isFollowing = FollowStore.toggle(entry)
            ToastCenter.shared.show(isFollowing ? "已加入追剧" : "已移出追剧")
            NotificationCenter.default.post(name: .userDataDidChange, object: nil)
            return
        }
        Task {
            var tid = followTmdbId
            if tid == nil {
                tid = await TMDBClient.shared.tmdbId(for: current)
                followTmdbId = tid
            }
            guard let tid else {
                ToastCenter.shared.show("未找到排期信息", ok: false)
                return
            }
            let entry = FollowEntry(tmdbId: tid, embyId: current.Id,
                                    title: current.Name,
                                    poster: client.imageURL(current)?.absoluteString,
                                    year: current.ProductionYear,
                                    backdrop: client.backdropURL(current)?.absoluteString)
            isFollowing = FollowStore.toggle(entry)
            ToastCenter.shared.show(isFollowing ? "已加入追剧" : "已移出追剧")
            NotificationCenter.default.post(name: .userDataDidChange, object: nil)
        }
    }

    private func toggleFavorite() {
        let targetId = current.Id
        let newValue = !isFavorite
        isFavorite = newValue
        Task {
            do {
                try await client.setFavorite(itemId: targetId, favorite: newValue)
                // 详情页这对按钮也出成功/失败胶囊（他
                // 2026-12-03 22:44 说的「加上」）
                ToastCenter.shared.show(newValue ? "已收藏" : "已取消收藏")
                // 让首页「我的收藏」行跟着变（普通帖触发首页重拉）
                NotificationCenter.default.post(name: .userDataDidChange, object: nil)
            } catch {
                isFavorite = !newValue
                ToastCenter.shared.show("收藏失败", ok: false)
            }
        }
    }

    /// 无资源模式的收藏/标记：存本机（LocalMarks），收藏变化
    /// 发普通帖让首页「我的收藏」行重拉
    private func toggleLocalFavorite() {
        guard let w = tmdbWork else { return }
        localFavorite.toggle()
        LocalMarks.set(w, favorite: localFavorite)
        // 本地标记是即时写本机、不会失败，但和服务器版保持
        // 一致：点了就有胶囊反馈（他 2026-12-03 22:44）
        ToastCenter.shared.show(localFavorite ? "已收藏" : "已取消收藏")
        NotificationCenter.default.post(name: .userDataDidChange, object: nil)
    }

    private func toggleLocalWatched() {
        guard let w = tmdbWork else { return }
        localWatched.toggle()
        LocalMarks.set(w, watched: localWatched)
        ToastCenter.shared.show(localWatched ? "已标记已观看" : "已标记未看")
    }

    private func togglePlayed() {
        let targetId = current.Id
        let newValue = !isPlayed
        isPlayed = newValue
        // 整部剧的标记是服务器往下铺的（2026-12-04 拿《鱿鱼
        // 游戏》在他自建 Emby 上实测：对剧发一次标记，三季
        // 18 集全部跟着变，标已看时各集进度一并清零）。这里
        // 先把本地剧集列表逐集乐观对齐，绿勾/进度条点完立刻
        // 变，不用退出重进（他 2026-12-04 报的瑕疵）；写失败
        // 整表回滚，最后发无参通知整页对账重拉。
        let snapshot = episodes
        for idx in episodes.indices {
            if episodes[idx].UserData == nil {
                episodes[idx].UserData = EmbyItem.ItemUserData(
                    PlaybackPositionTicks: nil, Played: nil, PlayedPercentage: nil,
                    IsFavorite: nil, PlayCount: nil, LastPlayedDate: nil)
            }
            episodes[idx].UserData?.Played = newValue
            if newValue {
                episodes[idx].UserData?.PlaybackPositionTicks = 0
                episodes[idx].UserData?.PlayedPercentage = 0
            }
        }
        Task {
            do {
                try await client.setPlayed(itemId: targetId, played: newValue)
                ToastCenter.shared.show(newValue ? "已标记已观看" : "已标记未看")
            } catch {
                isPlayed = !newValue
                episodes = snapshot
                ToastCenter.shared.show("标记失败", ok: false)
            }
            NotificationCenter.default.post(name: .userDataDidChange, object: nil)
        }
    }

    private func playLabel(_ target: EmbyItem) -> String {
        // Keep the button short: remaining time already shows in the
        // progress row under the button, so it is not repeated here.
        var suffix = ""
        if isSeries {
            if let s = target.ParentIndexNumber, let e = target.IndexNumber {
                suffix = " · 第\(s)季第\(e)集"
            }
        }
        if target.resumeTicks > 0, let total = target.RunTimeTicks, total > target.resumeTicks {
            return "继续播放\(suffix)"
        }
        return "播放\(suffix)"
    }

    // MARK: overview

    private var overviewBlock: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("简介")
                .font(.headline)
                .foregroundStyle(Color(UIColor.label))
            if let ov = current.Overview, !ov.isEmpty {
                // 简介永远完整显示（他 2026-11-30 定：取消展开/收起
                // 机制，不再按字数截断、没有展开按钮）；字体在
                // subheadline 基础上再小一号，用 footnote
                Text(ov)
                    .font(.footnote)
                    .foregroundStyle(Color(UIColor.label).opacity(0.92))
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("暂无简介")
                    .font(.body)
                    .foregroundColor(Color(UIColor.label).opacity(0.5))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: cast

    private var orderedCast: [EmbyPerson] {
        let src = people.isEmpty ? (current.People ?? []) : people
        func rank(_ t: String?) -> Int {
            switch t {
            case "Director": return 0
            case "Actor": return 1
            case "GuestStar": return 2
            case "Writer": return 3
            default: return 4
            }
        }
        return src.enumerated()
            .sorted { a, b in
                let ra = rank(a.element.type)
                let rb = rank(b.element.type)
                return ra != rb ? ra < rb : a.offset < b.offset
            }
            .map { $0.element }
    }

    @ViewBuilder
    private var castBlock: some View {
        let cast = orderedCast
        if !cast.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("演职人员")
                    .font(.headline)
                    .foregroundStyle(Color(UIColor.label))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(cast) { person in
                            // 点头像看演员资料（他 2026-11-30 要求）
                            Button {
                                selectedPerson = person
                            } label: {
                                PersonCell(person: person)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }


    // MARK: media info（磊哥 2026-12-02 选的建议 5：详情页加「媒体信息」，
    // 折叠放置、默认收起；展开时才按需拉播放目标的 MediaSources——
    // 电影详情本身已带，剧集的单集不在列表字段里、展开时补拉一次）

    @ViewBuilder
    private var mediaInfoBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { mediaInfoExpanded.toggle() }
                if mediaInfoExpanded { Task { await loadMediaInfoIfNeeded() } }
            } label: {
                HStack(spacing: 6) {
                    Text("媒体信息")
                        .font(.headline)
                        .foregroundStyle(Color(UIColor.label))
                    Image(systemName: mediaInfoExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(UIColor.secondaryLabel))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if mediaInfoExpanded {
                mediaInfoContent
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var mediaInfoSources: [EmbyMediaSource]? {
        if let s = mediaInfoFetchedSources, !s.isEmpty { return s }
        if let s = mediaInfoItem?.MediaSources, !s.isEmpty { return s }
        if let s = playTarget?.MediaSources, !s.isEmpty { return s }
        return nil
    }

    private func loadMediaInfoIfNeeded() async {
        // Sources on hand but WITHOUT stream details are not
        // enough: the section then renders only file names and
        // sizes (his report 2026-12-02) — pull the full item,
        // whose sources carry the stream tree.
        if let s = mediaInfoSources,
           s.contains(where: { !($0.MediaStreams ?? []).isEmpty }) { return }
        guard let target = playTarget, !mediaInfoLoading else { return }
        mediaInfoLoading = true
        defer { mediaInfoLoading = false }
        // Every step is logged (2026-12-02: three blind attempts
        // at this fetch all came back bare on his server — stop
        // guessing, record what each endpoint actually returns;
        // the closing PLog.error auto-uploads the log so the
        // server's own answer can be read back).
        func streamCount(_ sources: [EmbyMediaSource]?) -> Int {
            (sources ?? []).reduce(0) { $0 + ($1.MediaStreams?.count ?? 0) }
        }
        PLog.add(.ui, "media info load target=\(target.Id) onHand sources=\(mediaInfoSources?.count ?? -1) streams=\(streamCount(mediaInfoSources))")
        do {
            let full = try await client.fetchFullItemDetail(id: target.Id)
            mediaInfoItem = full
            PLog.add(.ui, "media info full detail sources=\(full.MediaSources?.count ?? -1) streams=\(streamCount(full.MediaSources))")
        } catch {
            PLog.add(.ui, "media info full detail failed: \(error.localizedDescription)")
        }
        if streamCount(mediaInfoSources) == 0 {
            do {
                let sources = try await client.fetchPlaybackSources(id: target.Id)
                PLog.add(.ui, "media info playbackinfo sources=\(sources.count) streams=\(streamCount(sources))")
                if sources.contains(where: { !($0.MediaStreams ?? []).isEmpty }) {
                    mediaInfoFetchedSources = sources
                }
            } catch {
                PLog.add(.ui, "media info playbackinfo failed: \(error.localizedDescription)")
            }
        }
        if streamCount(mediaInfoSources) == 0 {
            await probeMediaInfoFromPrecache(target)
        }
        if streamCount(mediaInfoSources) == 0, mediaInfoProbe == nil {
            PLog.error(.ui, "media info still bare target=\(target.Id)")
        }
    }

    /// 服务器三个接口都不给轨道明细时（drivemby 实锤，日志为证），
    /// 改读详情页预缓存实例里 mpv 的实测轨道（磊哥 2026-12-02
    /// 选的 2 号方案）：预缓存已经把播放目标的文件打开了，它的
    /// 编码/分辨率/音轨/字幕就是真数据。等它把文件加载出来
    /// 为止，最多等约 8 秒。
    private func probeMediaInfoFromPrecache(_ target: EmbyItem) async {
        guard precache.targetId == target.Id else {
            PLog.add(.ui, "media info probe skipped: precache is for another target")
            return
        }
        for _ in 0..<16 {
            if let layer = precache.coordinator.playerLayer {
                let probe = layer.player.streamProbe()
                if probe.hasData {
                    mediaInfoProbe = probe
                    PLog.add(.ui, "media info probe ok video=\(probe.videoText ?? "-") range=\(probe.rangeText ?? "-") audios=\(probe.audioTexts.count) subs=\(probe.subTexts.count)")
                    return
                }
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        PLog.add(.ui, "media info probe empty after waiting")
    }

    @ViewBuilder
    private var mediaInfoContent: some View {
        if let sources = mediaInfoSources {
            VStack(alignment: .leading, spacing: 14) {
                if let probe = mediaInfoProbe,
                   !sources.contains(where: { !($0.MediaStreams ?? []).isEmpty }) {
                    probeInfoView(probe)
                    Divider()
                }
                ForEach(Array(sources.enumerated()), id: \.offset) { idx, ms in
                    if idx > 0 { Divider() }
                    mediaSourceView(ms, index: idx, total: sources.count)
                }
            }
        } else if mediaInfoLoading {
            HStack(spacing: 8) {
                ProgressView()
                Text("加载中…")
                    .font(.footnote)
                    .foregroundStyle(Color(UIColor.secondaryLabel))
            }
        } else {
            Text("暂无媒体信息")
                .font(.footnote)
                .foregroundStyle(Color(UIColor.secondaryLabel))
        }
    }

    /// mpv 实测的行（画质/动态范围/音轨/字幕），与服务器给的
    /// mediaSourceView 同款式排版；只在服务器不给轨道明细时出现
    private func probeInfoView(_ probe: MPVStreamProbe) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let v = probe.videoText {
                infoRow("画质", v)
            }
            if let r = probe.rangeText {
                infoRow("动态范围", r)
            }
            if !probe.audioTexts.isEmpty {
                infoRow("音轨", probe.audioTexts.joined(separator: "；"))
            }
            if !probe.subTexts.isEmpty {
                infoRow("字幕", aggregateSubs(probe.subTexts))
            }
        }
    }

    private func mediaSourceView(_ ms: EmbyMediaSource, index: Int, total: Int) -> some View {
        let streams = ms.MediaStreams ?? []
        let video = streams.first { $0.type == "Video" }
        let audios = streams.filter { $0.type == "Audio" }
        let subs = streams.filter { $0.type == "Subtitle" }
        var fileParts: [String] = []
        if let c = ms.Container, !c.isEmpty { fileParts.append(c.uppercased()) }
        if let b = ms.Bitrate, b > 0 {
            fileParts.append(String(format: "%.1f Mbps", Double(b) / 1_000_000))
        }
        if let sz = ms.Size, sz > 0 {
            fileParts.append(ByteCountFormatter.string(fromByteCount: sz, countStyle: .file))
        }
        return VStack(alignment: .leading, spacing: 6) {
            if total > 1 {
                Text(ms.Name ?? "版本 \(index + 1)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(UIColor.label))
                    .lineLimit(1)
            }
            if let v = video {
                infoRow("画质", videoSummary(v))
                if let range = rangeSummary(v) {
                    infoRow("动态范围", range)
                }
            }
            if !fileParts.isEmpty {
                infoRow("文件", fileParts.joined(separator: " · "))
            }
            if !audios.isEmpty {
                infoRow("音轨", audios.map { audioSummary($0) }.joined(separator: "；"))
            }
            if !subs.isEmpty {
                infoRow("字幕", aggregateSubs(subs.map { subSummary($0) }))
            }
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.footnote)
                .foregroundStyle(Color(UIColor.secondaryLabel))
                .frame(width: 56, alignment: .leading)
            Text(value)
                .font(.footnote)
                .foregroundStyle(Color(UIColor.label).opacity(0.92))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func videoSummary(_ v: EmbyMediaStream) -> String {
        var parts: [String] = []
        if let w = v.Width, let h = v.Height, w > 0, h > 0 {
            var res = "\(w)×\(h)"
            if h >= 2000 || w >= 3800 { res += " · 4K" }
            else if h >= 1400 { res += " · 1440p" }
            else if h >= 1000 { res += " · 1080p" }
            else if h >= 700 { res += " · 720p" }
            else { res += " · SD" }
            parts.append(res)
        }
        if let c = v.Codec, !c.isEmpty { parts.append(codecDisplay(c)) }
        if let fps = v.AverageFrameRate ?? v.RealFrameRate, fps > 0 {
            parts.append(String(format: "%g fps", fps))
        }
        if let d = v.BitDepth, d > 0 { parts.append("\(d) bit") }
        return parts.joined(separator: " · ")
    }

    private func rangeSummary(_ v: EmbyMediaStream) -> String? {
        let t = (v.VideoRangeType ?? "").lowercased()
        switch t {
        case "dolbyvision": return "杜比视界"
        case "hdr10plus": return "HDR10+"
        case "hdr10": return "HDR10"
        case "hlg": return "HLG"
        case "sdr": return "SDR"
        default: break
        }
        let r = (v.VideoRange ?? "").lowercased()
        if r.contains("dolby") || r.contains("dovi") { return "杜比视界" }
        if r.contains("hdr") { return "HDR" }
        if r.contains("sdr") { return "SDR" }
        return nil
    }

    private func audioSummary(_ a: EmbyMediaStream) -> String {
        var parts: [String] = [langName(a.Language)]
        if let c = a.Codec, !c.isEmpty { parts.append(codecDisplay(c)) }
        if let ch = a.Channels, ch > 0 {
            switch ch {
            case 8: parts.append("7.1")
            case 6: parts.append("5.1")
            case 2: parts.append("2.0")
            case 1: parts.append("1.0")
            default: parts.append("\(ch) 声道")
            }
        }
        if a.IsDefault == true { parts.append("默认") }
        return parts.joined(separator: " ")
    }

    /// 字幕动辄几十条同语言重复（磊哥 2026-12-03 截图：一整屏
    /// 「西班牙语 内嵌；西班牙语 内嵌…」）。他的定法：每个语言
    /// 只显示一条，不带数量；中文分简体、繁体两条，排最前面。
    private func aggregateSubs(_ texts: [String]) -> String {
        var seen = Set<String>()
        var unique: [String] = []
        for raw in texts {
            let t = raw.replacingOccurrences(of: " 内嵌", with: "")
            let key = t.split(separator: " ").first.map(String.init) ?? t
            if seen.insert(key).inserted { unique.append(t) }
        }
        func zhRank(_ t: String) -> Int {
            if t.hasPrefix("简体中文") { return 0 }
            if t.hasPrefix("繁体中文") { return 1 }
            if t.hasPrefix("中文") { return 2 }
            return 3
        }
        let zh = unique.filter { zhRank($0) < 3 }.sorted { zhRank($0) < zhRank($1) }
        let rest = unique.filter { zhRank($0) == 3 }
        return (zh + rest).joined(separator: "；")
    }

    /// 字幕的语言标签：中文按代码和标题里的线索拆简体/繁体，
    /// 分不出来就还是「中文」；其他语言走通用 langName。
    private func subLangLabel(_ s: EmbyMediaStream) -> String {
        let raw = (s.Language ?? "").lowercased()
        let title = s.DisplayTitle ?? ""
        let titleUp = title.uppercased()
        let isZh = ["chi", "zho", "zh", "zh-cn", "zh-tw", "zh-hk", "zh-hans", "zh-hant", "chs", "cht"].contains(raw)
            || title.contains("中文") || title.contains("简体") || title.contains("繁体")
        guard isZh else { return langName(s.Language) }
        if raw.contains("hans") || raw == "chs" || raw == "zh-cn" || title.contains("简体") || titleUp.contains("CHS") {
            return "简体中文"
        }
        if raw.contains("hant") || raw == "cht" || raw == "zh-tw" || raw == "zh-hk" || title.contains("繁体") || titleUp.contains("CHT") {
            return "繁体中文"
        }
        return "中文"
    }

    private func subSummary(_ s: EmbyMediaStream) -> String {
        // 「内嵌」两字不要（磊哥 2026-12-03）：内嵌是常态、标了
        // 是废话；只有外挂值得标出来。
        var parts: [String] = [subLangLabel(s)]
        if s.IsExternal == true { parts.append("外挂") }
        if s.IsForced == true { parts.append("强制") }
        if s.IsDefault == true { parts.append("默认") }
        return parts.joined(separator: " ")
    }

    private func codecDisplay(_ raw: String) -> String {
        switch raw.lowercased() {
        case "hevc": return "HEVC"
        case "h264": return "H.264"
        case "av1": return "AV1"
        case "truehd": return "TrueHD"
        case "dts": return "DTS"
        case "eac3": return "Dolby Digital+"
        case "ac3": return "Dolby Digital"
        case "flac": return "FLAC"
        case "aac": return "AAC"
        case "opus": return "Opus"
        default: return raw.uppercased()
        }
    }

    private func langName(_ code: String?) -> String {
        guard let raw = code?.lowercased(), !raw.isEmpty else { return "未知" }
        switch raw {
        case "chi", "zho", "zh", "zh-cn", "zh-tw", "zh-hans", "zh-hant", "chs", "cht": return "中文"
        case "eng": return "英语"
        case "jpn": return "日语"
        case "kor": return "韩语"
        case "fra", "fre": return "法语"
        case "deu", "ger": return "德语"
        case "spa": return "西班牙语"
        case "rus": return "俄语"
        case "ara": return "阿拉伯语"
        case "tha": return "泰语"
        case "vie": return "越南语"
        case "ind": return "印尼语"
        case "msa", "may": return "马来语"
        case "ita": return "意大利语"
        case "por": return "葡萄牙语"
        case "hin": return "印地语"
        case "cat": return "加泰罗尼亚语"
        case "cze", "ces": return "捷克语"
        case "dan": return "丹麦语"
        case "gre", "ell": return "希腊语"
        case "baq", "eus": return "巴斯克语"
        case "fin": return "芬兰语"
        case "fil": return "菲律宾语"
        case "glg": return "加利西亚语"
        case "heb": return "希伯来语"
        case "hrv": return "克罗地亚语"
        case "hun": return "匈牙利语"
        case "nob": return "挪威语"
        case "dut", "nld": return "荷兰语"
        case "pol": return "波兰语"
        case "rum", "ron": return "罗马尼亚语"
        case "swe": return "瑞典语"
        case "tur": return "土耳其语"
        case "ukr": return "乌克兰语"
        default: return raw
        }
    }

    // MARK: episodes (series only)

    private var seasonNumbers: [Int] {
        Array(Set(episodes.compactMap { $0.ParentIndexNumber })).sorted()
    }

    private var shownEpisodes: [EmbyItem] {
        guard let s = selectedSeason else { return episodes }
        return episodes.filter { $0.ParentIndexNumber == s }
    }

    /// Ids of the same-season episodes before `ep` (excluding
    /// `ep` itself), for the long-press menu's「标记已观看到这集」
    /// (his pick, 2026-12-03 21:02). Empty for the season's first
    /// episode — that menu item only appears from episode 2 on.
    private func priorEpisodeIds(of ep: EmbyItem) -> [String] {
        guard let n = ep.IndexNumber else { return [] }
        return shownEpisodes.filter { ($0.IndexNumber ?? Int.max) < n }.map { $0.Id }
    }

    /// Ids of the same-season episodes AFTER `ep` that are
    /// currently marked watched —「标记已观看到这集」改成精确
    /// 口径后要改回未看的那批（他 2026-12-03 22:44 选的：标到
    /// 这集就是停在这集，后面已标的退回未看）。没标已看的
    /// 后续集（含看到一半的）不碰，进度更不动（标未看方向
    /// 不动进度的老规矩）。
    private func followingPlayedIds(of ep: EmbyItem) -> [String] {
        guard let n = ep.IndexNumber else { return [] }
        return shownEpisodes.filter { ($0.IndexNumber ?? Int.min) > n && $0.UserData?.Played == true }.map { $0.Id }
    }

    /// One-shot per detail load: slide the episode strip so the
    /// episode that will play sits at its leading edge (he
    /// 2026-12-01: entering the page should jump straight to the
    /// episode being played). Target is playTarget, NOT just the
    /// resume episode: since 已观看⇒没进度 (his rule, 2026-12-03
    /// 22:13), a finished episode's position reads 0, resumeEpisode
    /// comes back nil, and the strip used to stay stuck at
    /// episode 1 even though the play button pointed at the next
    /// unwatched episode (his report 2026-12-03 22:24). The flag
    /// keeps later manual season switches from yanking the strip
    /// back.
    private func jumpToResumeIfNeeded(_ proxy: ScrollViewProxy) {
        guard !didJumpToResume, let target = playTarget,
              shownEpisodes.contains(where: { $0.Id == target.Id }) else { return }
        didJumpToResume = true
        proxy.scrollTo(target.Id, anchor: .leading)
    }

    /// No-resource mode's episode strip: TMDB seasons/episodes in
    /// the same layout as the server episode strip below.
    @ViewBuilder
    private var tmdbEpisodesBlock: some View {
        if !tmdbSeasons.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("剧集")
                    .font(.headline)
                    .foregroundStyle(Color(UIColor.label))
                if tmdbSeasons.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(tmdbSeasons) { s in
                                Button {
                                    tmdbSeasonSelected = s.number
                                    Task { await loadTMDBEpisodes() }
                                } label: {
                                    Text("第\(s.number)季")
                                        .font(.subheadline).bold()
                                        .foregroundStyle(tmdbSeasonSelected == s.number ? Color(UIColor.systemBackground) : Color(UIColor.label))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(tmdbSeasonSelected == s.number ? Color(UIColor.label) : Color(UIColor.label).opacity(0.14))
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(tmdbEpisodes) { ep in
                            tmdbEpisodeCard(ep)
                        }
                    }
                }
            }
        }
    }

    /// TMDB 详情页点播一集（他 2026-12-05 定的：TMDB 页的剧集
    /// 也能点）：剧在库里匹配上时，按季/集号找到库里那一集播；
    /// 没匹配上就出他定过的那句胶囊文案。
    private func playTMDBEpisode(_ ep: TMDBEpisode) {
        guard let hit = tmdbHit else {
            ToastCenter.shared.show("未加载到相关资源", ok: false)
            return
        }
        let season = tmdbSeasonSelected
        Task {
            let eps = (try? await client.fetchEpisodes(seriesId: hit.Id)) ?? []
            if let match = eps.first(where: { $0.ParentIndexNumber == season && $0.IndexNumber == ep.number }) {
                playItem = match
            } else {
                ToastCenter.shared.show("未加载到相关资源", ok: false)
            }
        }
    }

    private func tmdbEpisodeCard(_ ep: TMDBEpisode) -> some View {
        Button {
            playTMDBEpisode(ep)
        } label: {
            tmdbEpisodeCardContent(ep)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                playTMDBEpisode(ep)
            } label: {
                Label("播放", systemImage: "play.fill")
            }
        }
    }

    private func tmdbEpisodeCardContent(_ ep: TMDBEpisode) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let url = ep.stillURL {
                    CachedAsyncImage(url: url) { img in
                        img.resizable().scaledToFill()
                    } placeholder: {
                        Color(UIColor.label).opacity(0.12)
                    }
                } else {
                    Color(UIColor.label).opacity(0.12)
                        .overlay(Image(systemName: "play.rectangle")
                            .foregroundColor(Color(UIColor.label).opacity(0.6)))
                }
            }
            .frame(width: 200, height: 112)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .bottomTrailing) {
                if let r = ep.runtime, r > 0 {
                    Text(r >= 60 ? "\(r / 60)小时\(r % 60)分" : "\(r)分钟")
                        .font(.caption2).bold()
                        .foregroundColor(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.55))
                        .clipShape(Capsule())
                        .padding(5)
                }
            }
            Text("\(ep.number). \(ep.name ?? "")")
                .font(.subheadline)
                .foregroundStyle(Color(UIColor.label))
                .lineLimit(1)
                .frame(width: 200, alignment: .leading)
            if let ov = ep.overview, !ov.isEmpty {
                Text(ov)
                    .font(.caption)
                    .foregroundStyle(Color(UIColor.label).opacity(0.65))
                    .lineLimit(2)
                    .frame(width: 200, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var episodesBlock: some View {
        if tmdbWork != nil {
            tmdbEpisodesBlock
        } else if !episodes.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("剧集")
                    .font(.headline)
                    .foregroundStyle(Color(UIColor.label))
                if seasonNumbers.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(seasonNumbers, id: \.self) { s in
                                Button {
                                    selectedSeason = s
                                } label: {
                                    Text("第\(s)季")
                                        .font(.subheadline).bold()
                                        .foregroundStyle(selectedSeason == s ? Color(UIColor.systemBackground) : Color(UIColor.label))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(selectedSeason == s ? Color(UIColor.label) : Color(UIColor.label).opacity(0.14))
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(shownEpisodes) { ep in
                                Button {
                                    playItem = ep
                                } label: {
                                    EpisodeCard(episode: ep, priorEpisodeIds: priorEpisodeIds(of: ep),
                                                followingPlayedIds: followingPlayedIds(of: ep),
                                                onPlay: { playItem = ep })
                                }
                                .buttonStyle(.plain)
                                .id(ep.Id)
                            }
                        }
                    }
                    .onAppear { jumpToResumeIfNeeded(proxy) }
                    .onChange(of: selectedSeason) { jumpToResumeIfNeeded(proxy) }
                    .onChange(of: episodes) { jumpToResumeIfNeeded(proxy) }
                }
            }
        }
    }

    /// Continue Watching hands us the episode itself: its stream
    /// URL and resume point are known at first render, long before
    /// the series record and episode list land, so the precache
    /// starts on it immediately instead of waiting for load() to
    /// finish (his call 2026-12-02 on the slow-start analysis: the
    /// server's ~3s first-byte delay starts burning at tap time).
    private var earlyTarget: EmbyItem? {
        item.type == "Episode" ? item : nil
    }

    private var precacheTarget: EmbyItem? {
        // No-resource mode has nothing playable to precache.
        tmdbWork == nil ? (playTarget ?? earlyTarget) : nil
    }

    private func precacheOptions(for target: EmbyItem) -> MPVOptions {
        let o = MPVOptions()
        o.startPlayTime = Double(target.resumeTicks) / 10_000_000
        o.precache = true
        return o
    }

    private func resolveLogo(for base: EmbyItem) async -> URL? {
        if let l = client.logoURL(base) { return l }
        return await TMDBClient.shared.fetchLogoURL(for: base)
    }

    /// After the player closes, the server-side resume position
    /// has moved on (Continue Watching shows the new time), but
    /// this page still renders the user data from when it first
    /// loaded — his report 2026-12-02 23:17: watched 11 minutes,
    /// home updated, the detail page's time didn't. Refetch just
    /// the item and its episode list; TMDB extras don't change.
    private func refreshAfterPlayback() async {
        if tmdbWork != nil { return }
        if let d = try? await client.fetchItemDetail(id: current.Id) {
            detail = d
            isFavorite = d.UserData?.IsFavorite ?? isFavorite
            isPlayed = d.UserData?.Played ?? isPlayed
        }
        if isSeries {
            let eps = await fetchEpisodesIfSeries(current)
            if !eps.isEmpty { episodes = eps }
        }
    }

    private func fetchEpisodesIfSeries(_ base: EmbyItem) async -> [EmbyItem] {
        guard base.type == "Series" else { return [] }
        return (try? await client.fetchEpisodes(seriesId: base.Id)) ?? []
    }

    // MARK: TMDB entry — the resource check, plus the TMDB-data
    // loading that feeds no-resource mode (merged in from the old
    // separate TMDBDetailView, 2026-12-02).

    /// The resource check: search the library for this TMDB work.
    /// A hit swaps the page over to the real item (same view, full
    /// mode); no hit keeps this instance in no-resource mode.
    private func resolveTMDBMatch() async {
        guard let work = tmdbWork else { return }
        let names = [work.title, work.originalTitle].compactMap { $0 }.filter { !$0.isEmpty }
        var candidates: [EmbyItem] = []
        for name in names {
            if let items = try? await client.fetchItems(parentId: "", types: "Movie,Series", recursive: true, search: name) {
                candidates.append(contentsOf: items)
            }
        }
        let year = work.year
        func nameMatches(_ item: EmbyItem) -> Bool {
            names.contains(item.Name) || names.contains(where: { item.Name.contains($0) || $0.contains(item.Name) })
        }
        let exact = candidates.first { item in
            names.contains(item.Name) && (year == nil || item.ProductionYear == nil || item.ProductionYear == year)
        }
        let named = candidates.first { names.contains($0.Name) }
        let fuzzy = candidates.first { item in
            nameMatches(item) && (year == nil || item.ProductionYear == nil || item.ProductionYear == year)
        }
        tmdbHit = exact ?? named ?? fuzzy
        tmdbResolved = true
        refreshFollowState()
    }

    private func loadTMDBExtras() async {
        guard let work = tmdbWork else { return }
        let tmdb = TMDBClient.shared
        async let c = tmdb.fetchCredits(mediaType: work.mediaType, tmdbId: work.tmdbId)
        async let s = tmdb.fetchStills(mediaType: work.mediaType, tmdbId: work.tmdbId)
        async let t = tmdb.fetchTrailersById(mediaType: work.mediaType, tmdbId: work.tmdbId)
        async let l = tmdb.fetchLogoById(mediaType: work.mediaType, tmdbId: work.tmdbId)
        async let m = tmdb.fetchWorkMeta(mediaType: work.mediaType, tmdbId: work.tmdbId)
        people = await c
        stills = await s
        tmdbTrailers = await t
        logoURL = await l
        tmdbMeta = await m
        if work.mediaType == "tv" {
            tmdbSeasons = await tmdb.fetchSeasons(tmdbId: work.tmdbId)
            if let first = tmdbSeasons.first {
                tmdbSeasonSelected = first.number
                await loadTMDBEpisodes()
            }
        }
    }

    private func loadTMDBEpisodes() async {
        guard let work = tmdbWork else { return }
        tmdbEpisodes = await TMDBClient.shared.fetchEpisodes(tmdbId: work.tmdbId, season: tmdbSeasonSelected)
    }

    private func load() async {
        // TMDB no-resource mode: there is no server item to load;
        // resolveTMDBMatch/loadTMDBExtras feed the page instead.
        if tmdbWork != nil { return }
        // 同一条目已加载成功过：直接返回，不重置、不重拉（切 tab 回来无感）
        if loadedForId == item.Id { return }
        // Reset first: this view must never render a previous title's data.
        detail = nil
        rootItem = nil
        people = []
        episodes = []
        selectedSeason = nil
        didJumpToResume = false
        logoURL = nil
        localTrailers = []
        tmdbTrailers = []
        stills = []
        // Continue Watching hands us an EPISODE, not the series: resolve to
        // the series so the tap opens the series page (with its episode
        // list and resume target), not a bare episode page.
        var base = item
        if item.type == "Episode", let sid = item.SeriesId, !sid.isEmpty,
           let series = try? await client.fetchItemDetail(id: sid) {
            rootItem = series
            detail = series
            base = series
        }
        if detail == nil, let d = try? await client.fetchItemDetail(id: base.Id) {
            detail = d
        }
        isFavorite = current.UserData?.IsFavorite ?? false
        isPlayed = current.UserData?.Played ?? false
        if let w = tmdbWork {
            let m = LocalMarks.mark(for: w)
            localFavorite = m?.favorite ?? false
            localWatched = m?.watched ?? false
        }
        refreshFollowState()
        // Everything below is independent, so it all fires at once
        // (his ask 2026-12-02: detail page loads slowly). The old
        // code awaited strictly in sequence — people, logo,
        // trailers, stills, and the EPISODE LIST LAST — so the
        // play button and episodes waited behind four TMDB round
        // trips. Now the episodes are awaited first and land after
        // one server round trip; the TMDB extras fill in as they
        // arrive.
        // Immutable snapshot for the concurrent fetches below:
        // capturing the var `base` in concurrently-executing code
        // warns under Swift 6; base never changes past this point.
        let resolvedBase = base
        async let peopleF = TMDBClient.shared.fetchPeople(for: resolvedBase)
        async let logoF = resolveLogo(for: resolvedBase)
        async let localTrailersF = client.fetchLocalTrailers(itemId: resolvedBase.Id)
        async let tmdbTrailersF = TMDBClient.shared.fetchTrailers(for: resolvedBase)
        async let stillsF = TMDBClient.shared.fetchStills(for: resolvedBase)
        async let episodesF = fetchEpisodesIfSeries(resolvedBase)
        episodes = await episodesF
        if base.type == "Series", selectedSeason == nil {
            // 进页默认停在「要播放的那一集」所在的季（同
            // jumpToResumeIfNeeded 的口径，用 playTarget 不用
            // resumeEpisode：看完一集后要播的是下一集未看的，
            // 它没有续播位置，resumeEpisode 会落空）
            if let r = playTarget, let s = r.ParentIndexNumber {
                selectedSeason = s
            } else {
                selectedSeason = seasonNumbers.first
            }
        }
        // Cast never comes from the Emby server (it returns no People data
        // at all); the app looks the credits up on TMDB itself.
        people = await peopleF
        logoURL = await logoF
        localTrailers = (try? await localTrailersF) ?? []
        tmdbTrailers = await tmdbTrailersF
        stills = await stillsF
        // 核心数据到手才标记已加载；拉不到（断网等）不标记，
        // 下次进来还会重试
        if detail != nil { loadedForId = item.Id }
    }
}


/// Maps a remote-trailer link to something playable inside a web view:
/// YouTube links become embed-player URLs, everything else loads as-is.
/// Extracts the YouTube video id from watch / youtu.be / shorts /
/// live / embed links; nil for non-YouTube links.
private func youtubeVideoID(_ raw: String) -> String? {
    guard let url = URL(string: raw) else { return nil }
    let host = (url.host ?? "").lowercased()
    if host.contains("youtu.be") {
        return url.pathComponents.dropFirst().first
    }
    if host.contains("youtube.com") {
        if url.path.hasPrefix("/embed/") || url.path.hasPrefix("/shorts/") || url.path.hasPrefix("/live/") {
            return url.pathComponents.dropFirst(2).first
        }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "v" })?.value
    }
    return nil
}

struct TrailerWebTarget: Identifiable {
    let id = UUID()
    let url: URL
}

struct StillViewerTarget: Identifiable {
    let id = UUID()
    let urls: [URL]
    let index: Int
}

/// Full-screen viewer for stills: swipe left/right through the whole
/// strip, starting from the tapped still.
struct StillViewer: View {
    let urls: [URL]
    @State private var page: Int
    @Environment(\.dismiss) private var dismiss

    init(urls: [URL], startIndex: Int) {
        self.urls = urls
        _page = State(initialValue: startIndex)
    }

    var body: some View {
        // System close button (his call 2026-12-03 01:21):
        // a NavigationStack hosts the toolbar xmark — the same
        // system glass circle as the overview sheet — instead
        // of the hand-drawn one.
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                TabView(selection: $page) {
                    ForEach(Array(urls.enumerated()), id: \.offset) { idx, u in
                        CachedAsyncImage(url: u) { img in
                            img.resizable().scaledToFit()
                        } placeholder: {
                            ProgressView().tint(.white)
                        }
                        .tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                VStack {
                    Spacer()
                    if urls.count > 1 {
                        Text("\(page + 1) / \(urls.count)")
                            .font(.caption).bold()
                            .foregroundColor(.white.opacity(0.85))
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.45))
                            .clipShape(Capsule())
                    }
                }
                .padding(16)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .fontWeight(.bold)
                    }
                }
            }
        }
    }
}

/// Trailer host: plays the trailer on its YouTube watch page in a
/// web view with a mobile Safari user agent, staying in-app. The
/// embedded player kept refusing playback on his phone (YouTube
/// errors 152/154 - embed-context restrictions), and direct-stream
/// extraction is attestation-gated now (verified live: innertube
/// answers 400/LOGIN_REQUIRED without a PO token). The watch page is
/// YouTube's own supported mobile-web surface and also plays videos
/// that block embedding.
struct TrailerPlayerView: View {
    let target: TrailerWebTarget
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        // System close button (his call 2026-12-03 01:21),
        // same NavigationStack + toolbar pattern as the
        // stills viewer; the web view stays full-bleed under
        // the floating bar.
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                WatchWebView(url: target.url)
                    .ignoresSafeArea()
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .fontWeight(.bold)
                    }
                }
            }
        }
    }
}

struct WatchWebView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Mobile/15E148 Safari/604.1"
        web.backgroundColor = .black
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct PersonCell: View {
    @EnvironmentObject var client: EmbyClient
    let person: EmbyPerson

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if let url = client.personImageURL(person) {
                    CachedAsyncImage(url: url) { img in
                        img.resizable().scaledToFill()
                    } placeholder: {
                        placeholder
                    }
                } else {
                    placeholder
                }
            }
            .frame(width: 76, height: 76)
            .clipShape(Circle())
            Text(person.Name ?? "")
                .font(.caption)
                .foregroundStyle(Color(UIColor.label))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(width: 84)
            Text(person.type == "Director" ? "导演" : (person.type == "GuestStar" ? "客串" : (person.Role ?? person.type ?? "")))
                .font(.caption2)
                .foregroundColor(Color(UIColor.label).opacity(0.6))
                .lineLimit(1)
                .frame(width: 84)
        }
    }

    private var placeholder: some View {
        Circle()
            .fill(Color(UIColor.label).opacity(0.12))
            .overlay(
                Text(String((person.Name ?? "?").prefix(1)))
                    .font(.title2)
                    .foregroundColor(Color(UIColor.label).opacity(0.5))
            )
    }
}

// MARK: - Person detail (actor profile + filmography, his 2026-11-30 ask)

struct PersonView: View {
    @EnvironmentObject var client: EmbyClient
    @Environment(\.dismiss) private var dismiss
    let person: EmbyPerson
    // 资料与作品全部从 TMDB 拉（他 2026-11-30 拍板），不再问服务器
    @State private var detail: TMDBPersonDetail?
    @State private var credits: [TMDBWork] = []
    @State private var loaded = false
    @State private var path = NavigationPath()

    private var movies: [TMDBWork] { credits.filter { $0.mediaType == "movie" } }
    private var seriesList: [TMDBWork] { credits.filter { $0.mediaType == "tv" } }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    if let bio = detail?.biography, !bio.isEmpty {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("简介").font(.headline)
                                .foregroundStyle(Color(UIColor.label))
                            Text(bio)
                                .font(.subheadline)
                                .foregroundStyle(Color(UIColor.label).opacity(0.92))
                                .lineSpacing(4)
                        }
                    }
                    worksRow(title: "电影", works: movies)
                    worksRow(title: "电视剧", works: seriesList)
                    if loaded && (detail?.biography?.isEmpty ?? true) && credits.isEmpty {
                        Text("TMDB 上暂无这位演员的更多资料")
                            .font(.subheadline)
                            .foregroundColor(Color(UIColor.label).opacity(0.5))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .navigationTitle(person.Name ?? "演员资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // 只放 ✕ 本体：工具栏按钮在 iOS 26 自带一圈玻璃
                    // 底，自己再叠一层 glassEffect 就成了他截图里的
                    // 双圈（2026-12-01 他问「這對嗎」——不对，已去）
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationDestination(for: EmbyItem.self) { item in
                ItemDestination(item: item)
            }
        }
        .task { await load() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            Group {
                if let url = detail?.profileURL ?? person.remoteImageURL.flatMap(URL.init(string:)) ?? client.personImageURL(person) {
                    CachedAsyncImage(url: url) { img in
                        img.resizable().scaledToFill()
                    } placeholder: {
                        avatarPlaceholder
                    }
                } else {
                    avatarPlaceholder
                }
            }
            .frame(width: 92, height: 92)
            .clipShape(Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text(person.Name ?? "")
                    .font(.title3).bold()
                    .foregroundStyle(Color(UIColor.label))
                if let roleLine, !roleLine.isEmpty {
                    Text(roleLine)
                        .font(.subheadline)
                        .foregroundColor(Color(UIColor.label).opacity(0.6))
                }
                if let metaLine, !metaLine.isEmpty {
                    Text(metaLine)
                        .font(.footnote)
                        .foregroundColor(Color(UIColor.label).opacity(0.6))
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var avatarPlaceholder: some View {
        Circle()
            .fill(Color(UIColor.label).opacity(0.12))
            .overlay(
                Text(String((person.Name ?? "?").prefix(1)))
                    .font(.largeTitle)
                    .foregroundColor(Color(UIColor.label).opacity(0.5))
            )
    }

    private var roleLine: String? {
        if person.type == "Director" { return "导演" }
        if person.type == "GuestStar" { return "客串" }
        if let r = person.Role, !r.isEmpty { return "饰 \(r)" }
        return person.type
    }

    private var metaLine: String? {
        var parts: [String] = []
        if let born = formatTMDBDate(detail?.birthday) {
            parts.append("\(born)出生")
        }
        if let died = formatTMDBDate(detail?.deathday) {
            parts.append("\(died)逝世")
        }
        if let place = detail?.placeOfBirth, !place.isEmpty {
            parts.append(place)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// TMDB 的日期是 "yyyy-MM-dd"，拼成 "yyyy年M月d日"
    private func formatTMDBDate(_ raw: String?) -> String? {
        guard let raw, raw.count >= 10 else { return nil }
        let comps = raw.prefix(10).split(separator: "-")
        guard comps.count == 3, let y = Int(comps[0]), let m = Int(comps[1]), let d = Int(comps[2]) else { return nil }
        return "\(y)年\(m)月\(d)日"
    }

    @ViewBuilder
    private func worksRow(title: String, works: [TMDBWork]) -> some View {
        if !works.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.headline)
                    .foregroundStyle(Color(UIColor.label))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(works) { work in
                            Button {
                                Task { await openWork(work) }
                            } label: {
                                TMDBWorkCell(work: work)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    /// 点作品进详情：TMDB 的作品不一定在用户片库里，按片名+年份在
    /// 片库里找对应条目，找到才跳；找不到就不动、不弹错
    private func openWork(_ work: TMDBWork) async {
        let types = work.mediaType == "movie" ? "Movie" : "Series"
        let results = (try? await client.fetchItems(parentId: "", types: types, recursive: true, search: work.title)) ?? []
        let matched = results.first { $0.Name == work.title && (work.year == nil || $0.ProductionYear == work.year) }
            ?? results.first { $0.Name == work.title }
            ?? (results.count == 1 ? results[0] : nil)
        if let matched {
            path.append(matched)
        }
    }

    private func load() async {
        let tmdb = TMDBClient.shared
        var tid = person.tmdbId
        if tid == nil, let name = person.Name, !name.isEmpty {
            tid = await tmdb.searchPersonId(name: name)
        }
        if let tid {
            async let d = tmdb.fetchPersonDetail(tmdbId: tid)
            async let c = tmdb.fetchPersonCredits(tmdbId: tid)
            detail = await d
            credits = await c
        }
        loaded = true
    }
}

/// 演员页作品卡：尺寸与 PosterCell 一致（110×165 海报、海报圆角 10），
/// 图直接用 TMDB 海报，标题下多一行年份、一行饰演角色
struct TMDBWorkCell: View {
    let work: TMDBWork

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let url = work.posterURL {
                    CachedAsyncImage(url: url) { img in
                        img.resizable().scaledToFill()
                    } placeholder: {
                        Color(UIColor.label).opacity(0.12)
                    }
                } else {
                    Color(UIColor.label).opacity(0.12)
                        .overlay(Image(systemName: "film").foregroundColor(Color(UIColor.label).opacity(0.6)))
                }
            }
            .frame(width: 110, height: 165)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(work.title)
                .font(.subheadline)
                .foregroundStyle(Color(UIColor.label))
                .lineLimit(2)
                .frame(width: 110, alignment: .leading)
            if let y = work.year {
                Text(String(y)).font(.caption2).foregroundColor(Color(UIColor.label).opacity(0.65))
            }
            if let ch = work.character, !ch.isEmpty {
                Text("饰 \(ch)")
                    .font(.caption2)
                    .foregroundColor(Color(UIColor.label).opacity(0.6))
                    .lineLimit(1)
                    .frame(width: 110, alignment: .leading)
            }
        }
    }
}

// 剧集改竖排列表（他 2026-11-30 在 3 个方案里选了 2，原横排卡片
// 文字塞太满不好看）：一集一行，左小图、右标题+时长+简介 2 行
struct EpisodeCard: View {
    @EnvironmentObject var client: EmbyClient
    let episode: EmbyItem
    /// 本集之前同季各集的 Id（详情页传入），给长按菜单的
    /// 「标记已观看到这集」用；默认空 = 不显示该项
    var priorEpisodeIds: [String] = []
    /// 本集之后同季、当前已标已看的各集 Id（详情页传入）：
    /// 「标记已观看到这集」的精确口径要把这批改回未看
    var followingPlayedIds: [String] = []
    /// 长按菜单「播放」项的回调（详情页传入，他 2026-12-05 定的）
    var onPlay: (() -> Void)? = nil
    // 服务器没这集的图时，从 TMDB 补该集剧照
    @State private var tmdbStill: URL?

    // 横滑小卡（他 2026-11-30 选 3：横滑、简介字体更小、时长移到图上
    // 右下角徽章；图框尺寸同日晚定为与预告片统一 200×112）
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let url = client.imageURL(episode, maxHeight: 300) ?? tmdbStill {
                    CachedAsyncImage(url: url) { img in
                        img.resizable().scaledToFill()
                    } placeholder: {
                        Color(UIColor.label).opacity(0.12)
                    }
                } else {
                    Color(UIColor.label).opacity(0.12)
                        .overlay(Image(systemName: "play.rectangle").foregroundColor(Color(UIColor.label).opacity(0.6)))
                }
            }
            .frame(width: 200, height: 112)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .topTrailing) {
                if episode.UserData?.Played == true {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                        .padding(4)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let t = episode.RunTimeTicks, t > 0 {
                    Text(formatDuration(t))
                        .font(.caption2).bold()
                        .foregroundColor(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.55))
                        .clipShape(Capsule())
                        .padding(5)
                }
            }
            .overlay(alignment: .bottomLeading) {
                // 观看进度改百分比徽章（他 2026-11-30 在 4 方案中选 1）：
                // 图左下角「已看45%」，与右下角时长徽章同款式
                if episode.UserData?.Played != true, let pct = episode.UserData?.PlayedPercentage, pct > 0, pct < 100 {
                    Text("已看\(Int(pct.rounded()))%")
                        .font(.caption2).bold()
                        .foregroundColor(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.55))
                        .clipShape(Capsule())
                        .padding(5)
                }
            }
            .itemUserDataMenu(item: episode, client: client, oneWayWatched: true,
                              detailStyle: true, priorEpisodeIds: priorEpisodeIds,
                              followingPlayedIds: followingPlayedIds,
                              onPlay: onPlay)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.caption).bold()
                    .foregroundStyle(Color(UIColor.label))
                    .lineLimit(2)
                if let ov = episode.Overview, !ov.isEmpty {
                    Text(ov)
                        .font(.system(size: 11))
                        .foregroundColor(Color(UIColor.label).opacity(0.62))
                        .lineSpacing(1)
                        .lineLimit(3)
                }
            }
            .frame(width: 200, height: 68, alignment: .topLeading)
        }
        .contentShape(Rectangle())
        .task(id: episode.Id) {
            if client.imageURL(episode, maxHeight: 300) == nil {
                tmdbStill = await TMDBClient.shared.fetchEpisodeStillURL(for: episode)
            }
        }
    }

    private var title: String {
        if let s = episode.ParentIndexNumber, let e = episode.IndexNumber {
            return "第\(s)季 第\(e)集 · \(episode.Name)"
        }
        return episode.Name
    }
}

// MARK: - Search

struct SearchView: View {
    @EnvironmentObject var client: EmbyClient
    @State private var keyword = ""
    @State private var results: [EmbyItem] = []
    @State private var tmdbResults: [TMDBWork] = []
    @State private var recs: [TMDBWork] = []
    /// Random-recommendation pool (TMDB discover, movies +
    /// series); `recs` is a shuffled slice of it.
    @State private var recPool: [TMDBWork] = []
    @State private var busy = false

    private func shuffleRecs() {
        recs = Array(recPool.shuffled().prefix(18))
    }

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 12)]

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                if keyword.isEmpty {
                    // 没输入时给推荐影片：随机推荐（他 2026-12-02
                    // 23:24 定）——从 TMDB 发现池（电影+剧集、评分
                    // 7 分以上）里随机抽 18 部，标题旁的换一批
                    // 按钮再抽一轮。点任意一部都进详情页
                    if !recs.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("推荐影片")
                                    .font(.headline)
                                    .foregroundStyle(Color(UIColor.label))
                                Spacer()
                                Button {
                                    shuffleRecs()
                                } label: {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(Color(UIColor.secondaryLabel))
                                        .frame(width: 32, height: 32)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal)
                            LazyVGrid(columns: columns, spacing: 16) {
                                ForEach(recs) { work in
                                    NavigationLink(value: work) {
                                        TMDBWorkCell(work: work)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal)
                        }
                        .padding(.vertical)
                    }
                } else {
                    // 统一搜索：服务器里的先出（能播），TMDB 的补在
                    // 后面（服务器没有的也能搜到，他 2026-12-02 定）
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(results) { item in
                            NavigationLink(value: item) {
                                PosterCell(item: item)
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(tmdbResults) { work in
                            NavigationLink(value: work) {
                                TMDBWorkCell(work: work)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding()
                }
            }
        }
        .navigationTitle("搜索")
        // 搜索框固定常驻显示（默认 placement 会藏进导航栏、每次要下拉
        // 才出现，他 2026-11-30 问起）：drawer + always 钉在标题栏下方
        .searchable(text: $keyword, placement: .navigationBarDrawer(displayMode: .always), prompt: "输入片名")
        .onSubmit(of: .search) {
            Task { await doSearch() }
        }
        .task {
            if recPool.isEmpty {
                recPool = await TMDBClient.shared.fetchDiscoverPool()
                if recPool.isEmpty {
                    // Discover unavailable (e.g. no key): fall
                    // back to the old weekly-trending list.
                    recs = await TMDBClient.shared.fetchTrendingMovies()
                } else {
                    shuffleRecs()
                }
            }
        }
        .overlay { if busy { ProgressView().tint(Color(UIColor.label)) } }
    }

    private func doSearch() async {
        busy = true
        defer { busy = false }
        let q = keyword
        async let libFetch = try? client.fetchItems(parentId: "", types: "Movie,Series", recursive: true, search: q)
        async let tmdbFetch = TMDBClient.shared.searchWorks(query: q)
        let lib = await libFetch ?? []
        results = lib
        // TMDB 命中里与服务器结果同片的去掉，避免一格重复出现
        // 两次；剩下的就是服务器没有的
        tmdbResults = await tmdbFetch.filter { work in
            !lib.contains { item in
                (item.Name == work.title || item.Name == work.originalTitle)
                    && (work.year == nil || item.ProductionYear == nil || item.ProductionYear == work.year)
            }
        }
    }
}

/// Detail page for a TMDB title (his 2026-12-02 ask): first
/// try to match it against the library — a match opens the
/// normal detail page. No match keeps this page, which mirrors
/// the library detail page section for section (header with
/// logo + meta lines, 简介, 剧集, 预告片, 剧照, 演职人员), all
/// fed by TMDB. The ONLY difference is playback (his words:
/// 服务器没资源的就播放那不一样，其他跟有资源的一模一样): the
/// play capsule reads 「未加载到相关资源」 and does nothing,
/// and the favourite / played icons sit inert beside it.
// MARK: - 资源库 (tab): Emby login info

struct AccountView: View {
    @EnvironmentObject var client: EmbyClient
    @State private var counts: EmbyClient.ItemCounts?
    @State private var toastText: String?
    @State private var toastOK = true
    @State private var showAdd = false
    @State private var editingEntry: SavedServer?
    @State private var pendingDelete: SavedServer?

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(client.savedServers) { s in
                        serverCard(s)
                    }
                }
                .padding()
            }
        }
        .overlay(alignment: .top) {
            if let toastText {
                HStack(spacing: 6) {
                    Image(systemName: toastOK ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundColor(toastOK ? .green : .red)
                    Text(toastText)
                        .font(.subheadline).bold()
                }
                .foregroundColor(Color(UIColor.label))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .glassEffect(.regular, in: Capsule())
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .navigationTitle("资源库")
        // 右上角只留「添加」（磊哥 2026-12-03 定）：删除、编辑都收进
        // 每张卡自己的菜单里，不再飘一颗全局垃圾桶。
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAdd = true
                } label: {
                    Label("添加", systemImage: "plus.circle.fill")
                        .font(.subheadline).bold()
                }
            }
        }
        .task { await loadCounts() }
        .sheet(isPresented: $showAdd) {
            AccountEditView(adding: true) {
                Task { await loadCounts() }
            }
        }
        .sheet(item: $editingEntry) { entry in
            AccountEditView(editing: entry) {
                Task { await loadCounts() }
            }
        }
        .confirmationDialog("删除这个服务器？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let s = pendingDelete {
                    client.removeServer(s)
                    Task { await loadCounts() }
                }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        }
    }

    /// One card per saved server: identity lines, its own menu with
    /// 编辑 / 删除, tap an inactive card to switch to it. The stats
    /// row lives only on the active card (counts come from the
    /// active connection).
    private func serverCard(_ s: SavedServer) -> some View {
        let isActive = s.id == client.activeServerId
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(!s.note.isEmpty ? s.note : s.username)
                    .font(.headline)
                    .foregroundStyle(Color(UIColor.label))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("Emby")
                    .font(.caption2).bold()
                    .foregroundColor(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color(red: 0.0, green: 0.62, blue: 0.85))
                    .clipShape(Capsule())
                if isActive {
                    Text("使用中")
                        .font(.caption2).bold()
                        .foregroundColor(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.green.opacity(0.18))
                        .clipShape(Capsule())
                }
                Spacer()
                Menu {
                    Button {
                        editingEntry = s
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        pendingDelete = s
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundColor(Color(UIColor.label).opacity(0.55))
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(s.server)
                    .foregroundStyle(Color(UIColor.label))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(s.username)
                    .font(.caption)
                    .foregroundColor(Color(UIColor.label).opacity(0.55))
                    .lineLimit(1)
            }
            if isActive {
                Divider().overlay(Color(UIColor.label).opacity(0.25))
                HStack(spacing: 0) {
                    statItem(value: counts?.MovieCount, label: "电影")
                    Rectangle()
                        .fill(Color(UIColor.label).opacity(0.15))
                        .frame(width: 1, height: 34)
                    statItem(value: counts?.SeriesCount, label: "剧集")
                    Rectangle()
                        .fill(Color(UIColor.label).opacity(0.15))
                        .frame(width: 1, height: 34)
                    statItem(value: counts?.EpisodeCount, label: "总集数")
                }
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 16)
        .contentShape(Rectangle())
        .onTapGesture {
            if !isActive {
                client.switchServer(s)
                Task { await loadCounts() }
            }
        }
    }

    private func loadCounts() async {
        do {
            counts = try await client.fetchItemCounts()
        } catch {
            showToast(error.localizedDescription, ok: false)
        }
    }

    private func statItem(value: Int?, label: String) -> some View {
        VStack(spacing: 3) {
            Text(value.map(String.init) ?? "–")
                .font(.title3).bold()
                .foregroundStyle(Color(UIColor.label))
            Text(label)
                .font(.caption)
                .foregroundColor(Color(UIColor.label).opacity(0.55))
        }
        .frame(maxWidth: .infinity)
    }

    private func showToast(_ text: String, ok: Bool = true) {
        toastOK = ok
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            toastText = text
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if toastText == text {
                withAnimation(.easeOut(duration: 0.25)) { toastText = nil }
            }
        }
    }
}

/// Account editing lives on its own page (his pick: login display and
/// editing separated). The note binds straight to AppStorage, so it saves
/// as he types. Saving with the password field empty keeps the saved
/// login and only moves address / username (his demand, 2026-12-03);
/// typing a password does a full re-login.
struct AccountEditView: View {
    @EnvironmentObject var client: EmbyClient
    @Environment(\.dismiss) private var dismiss
    var adding = false
    /// The saved entry being edited (nil = the active one).
    var editing: SavedServer? = nil
    let onSaved: () -> Void
    @State private var server = ""
    @State private var user = ""
    @State private var pass = ""
    @State private var busy = false
    @State private var showPassword = false
    @State private var testing = false
    @State private var toastText: String?
    @State private var toastOK = true
    @State private var noteText = ""

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(spacing: 0) {
                            editRow(icon: "server.rack", color: .gray) {
                                TextField("", text: $server, prompt: Text("服务器地址").foregroundColor(Color(UIColor.label).opacity(0.55)))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }
                            Divider().padding(.leading, 58).overlay(Color(UIColor.label).opacity(0.25))
                            editRow(icon: "person.fill", color: .blue) {
                                TextField("", text: $user, prompt: Text("用户名").foregroundColor(Color(UIColor.label).opacity(0.55)))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }
                            Divider().padding(.leading, 58).overlay(Color(UIColor.label).opacity(0.25))
                            editRow(icon: "lock.fill", color: .green) {
                                HStack(spacing: 8) {
                                    Group {
                                        if showPassword {
                                            TextField("", text: $pass, prompt: Text("密码").foregroundColor(Color(UIColor.label).opacity(0.55)))
                                        } else {
                                            SecureField("", text: $pass, prompt: Text("密码").foregroundColor(Color(UIColor.label).opacity(0.55)))
                                        }
                                    }
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    Button {
                                        showPassword.toggle()
                                    } label: {
                                        Image(systemName: showPassword ? "eye.slash" : "eye")
                                            .foregroundColor(Color(UIColor.label).opacity(0.55))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                        .glassCard(cornerRadius: 16)

                        // 备注单独一张卡：每个服务器存自己的备注
                        //（磊哥 2026-12-03 修：以前是全局一份，添加
                        // 新服务器时会把当前服务器的备注带过去）。
                        VStack(spacing: 0) {
                            editRow(icon: "note.text", color: .orange) {
                                TextField("", text: $noteText, prompt: Text("备注").foregroundColor(Color(UIColor.label).opacity(0.55)))
                                    .textInputAutocapitalization(.never)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                        .glassCard(cornerRadius: 16)

                        Button {
                            Task { await runTest() }
                        } label: {
                            if testing {
                                ProgressView().tint(Color(UIColor.label))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            } else {
                                Text("测试连接")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                        }
                        .buttonStyle(.glass)
                        .disabled(testing || server.isEmpty)

                        Button {
                            Task { await save() }
                        } label: {
                            if busy {
                                ProgressView().tint(Color(UIColor.label))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            } else {
                                Text(adding ? "添加并登录" : ((pass.isEmpty || pass == (targetEntry?.password ?? "")) ? "保存" : "保存并重新登录"))
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(busy || server.isEmpty || user.isEmpty || (adding && pass.isEmpty))
                    }
                    .padding()
                }
            }
            .overlay(alignment: .top) {
                if let toastText {
                    HStack(spacing: 6) {
                        Image(systemName: toastOK ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundColor(toastOK ? .green : .red)
                        Text(toastText)
                            .font(.subheadline).bold()
                    }
                    .foregroundColor(Color(UIColor.label))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .glassEffect(.regular, in: Capsule())
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .navigationTitle(adding ? "添加服务器" : "编辑账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                if let editing {
                    server = editing.server
                    user = editing.username
                    pass = editing.password
                    noteText = editing.note
                } else if !adding {
                    server = client.server
                    user = client.username
                    pass = targetEntry?.password ?? ""
                    noteText = targetEntry?.note ?? ""
                }
            }
        }
    }

    private var targetEntry: SavedServer? {
        if let editing { return editing }
        return client.savedServers.first(where: { $0.id == client.activeServerId })
    }

    private func editRow<Content: View>(icon: String, color: Color, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 30, height: 30)
                .background(color)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 12)
    }

    /// 连通测试结果走顶部胶囊（与设置页同款）：通了报延迟，
    /// 不通就报连不上，不用保存也能先测地址对不对。
    private func runTest() async {
        testing = true
        do {
            let ms = try await client.testConnection(server: server)
            showToast("连接正常 \(ms)ms", ok: true)
        } catch {
            showToast("连不上", ok: false)
        }
        testing = false
    }

    private func showToast(_ text: String, ok: Bool) {
        toastOK = ok
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            toastText = text
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if toastText == text {
                withAnimation(.easeOut(duration: 0.25)) { toastText = nil }
            }
        }
    }

    private func save() async {
        busy = true
        do {
            let savedId: String
            if adding {
                try await client.login(server: server, username: user, password: pass)
                savedId = client.activeServerId
            } else if let entry = targetEntry {
                if pass.isEmpty || pass == entry.password {
                    // Password untouched (it is pre-filled from the
                    // saved entry): keep the saved login, just move
                    // the address / username (verified inside).
                    try await client.updateServerEntry(entry, server: server, username: user)
                    savedId = client.savedServers.first(where: { $0.userId == entry.userId })?.id ?? entry.id
                } else if entry.id == client.activeServerId {
                    try await client.login(server: server, username: user, password: pass)
                    savedId = client.activeServerId
                } else {
                    try await client.reloginServerEntry(entry, server: server, username: user, password: pass)
                    savedId = client.savedServers.first(where: { $0.userId == entry.userId })?.id ?? entry.id
                }
            } else {
                try await client.login(server: server, username: user, password: pass)
                savedId = client.activeServerId
            }
            client.setNote(noteText, forId: savedId)
            onSaved()
            dismiss()
        } catch {
            showToast(error.localizedDescription, ok: false)
        }
        busy = false
    }
}

// MARK: - Settings (tab)

struct SettingsView: View {
    @EnvironmentObject var client: EmbyClient
    @AppStorage("appearance_mode") private var appearanceMode = 0
    @State private var logFileURL: URL?
    @AppStorage("log_upload_token") private var logUploadToken = ""
    @AppStorage("tmdb_api_key") private var tmdbApiKey = ""
    // (logUploadStatus state deleted with its row label, 2026-12-02)
    @State private var cacheSizeText: String = "计算中"
    @State private var toastText: String?
    @State private var toastOK = true
    // 自定义 TMDB API（磊哥 2026-12-03 照参考图定的新样式）：
    // 开关行 + 打开后展开地址/Key/测试连接并保存，不要旧的小窗了。
    @AppStorage("tmdb_custom_enabled") private var tmdbCustomEnabled = false
    @AppStorage("tmdb_api_base") private var tmdbApiBase = "https://api.themoviedb.org"
    @State private var tmdbBaseDraft = ""
    @State private var tmdbKeyDraft = ""
    @State private var tmdbTesting = false
    @State private var tmdbDraftsReady = false
    // 光鸭云盘本地解析（磊哥 2026-12-04 拍板，方案 B：App 内
    // 短信登录、独立令牌，跟服务器 OpenList 那套互不干扰）。
    @State private var gyPhone = ""
    @State private var gyCode = ""
    @State private var gyLoggedIn = false
    @State private var gyBusy = false
    @State private var gyCodeSent = false

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    sectionHeader("外观")
                    HStack(spacing: 12) {
                        appearanceTile(title: "跟随系统", tag: 0)
                        appearanceTile(title: "浅色模式", tag: 1)
                        appearanceTile(title: "深色模式", tag: 2)
                    }
                    .padding(14)
                    .glassCard(cornerRadius: 16)

                    // 播放与手势合并成一个入口跳二级页（磊哥
                    // 2026-12-05：设置第一页就一个「播放和手势」，
                    // 不要全部铺在第一页）。
                    NavigationLink {
                        PlaybackSettingsView()
                    } label: {
                        HStack(spacing: 12) {
                            settingsIcon("play.circle", .red)
                            Text("播放和手势")
                                .foregroundStyle(Color(UIColor.label))
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote).bold()
                                .foregroundColor(Color(UIColor.label).opacity(0.35))
                        }
                        .padding(14)
                    }
                    .buttonStyle(.plain)
                    .glassCard(cornerRadius: 16)

                    sectionHeader("缓存")
                    VStack(spacing: 0) {
                        settingRow(icon: "internaldrive", color: .gray, title: "缓存大小", value: cacheSizeText)
                        Divider().padding(.leading, 56)
                        Button {
                            clearCache()
                        } label: {
                            HStack(spacing: 12) {
                                settingsIcon("trash", .red)
                                Text("清除缓存")
                                    .foregroundStyle(Color(UIColor.label))
                                Spacer()
                            }
                            .padding(14)
                        }
                        .buttonStyle(.plain)
                    }
                    .glassCard(cornerRadius: 16)

                    sectionHeader("数据")
                    VStack(spacing: 0) {
                        HStack(spacing: 12) {
                            Text("自定义 TMDB API")
                                .foregroundStyle(Color(UIColor.label))
                            Spacer()
                            Toggle("", isOn: $tmdbCustomEnabled)
                                .labelsHidden()
                        }
                        .padding(14)
                        if tmdbCustomEnabled {
                            Divider()
                            HStack(spacing: 12) {
                                Text("API 地址")
                                    .foregroundStyle(Color(UIColor.label))
                                Spacer()
                                TextField("", text: $tmdbBaseDraft)
                                    .multilineTextAlignment(.trailing)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                                    .keyboardType(.URL)
                                    .foregroundStyle(Color(UIColor.label))
                            }
                            .padding(14)
                            Divider()
                            HStack(spacing: 12) {
                                Text("API Key")
                                    .foregroundStyle(Color(UIColor.label))
                                Spacer()
                                TextField("请输入 API Key", text: $tmdbKeyDraft)
                                    .multilineTextAlignment(.trailing)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                                    .foregroundStyle(Color(UIColor.label))
                            }
                            .padding(14)
                            Divider()
                            Button {
                                testAndSaveTMDB()
                            } label: {
                                Text("测试连接并保存")
                                    .frame(maxWidth: .infinity)
                                    .foregroundStyle(Color(UIColor.label))
                                    .padding(14)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(tmdbTesting)
                        }
                    }
                    .glassCard(cornerRadius: 16)

                    sectionHeader("光鸭云盘")
                    VStack(spacing: 0) {
                        if gyLoggedIn {
                            HStack(spacing: 12) {
                                settingsIcon("cloud.fill", .blue)
                                Text("已登录")
                                    .foregroundStyle(Color(UIColor.label))
                                Spacer()
                                Text(gyPhone)
                                    .foregroundStyle(Color(UIColor.label).opacity(0.5))
                            }
                            .padding(14)
                            Divider().padding(.leading, 56)
                            Button {
                                Task {
                                    await GuangyaService.shared.logout()
                                    gyLoggedIn = false
                                    gyCodeSent = false
                                    gyCode = ""
                                    showToast("已退出")
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    settingsIcon("rectangle.portrait.and.arrow.right", .red)
                                    Text("退出登录")
                                        .foregroundStyle(Color(UIColor.label))
                                    Spacer()
                                }
                                .padding(14)
                            }
                            .buttonStyle(.plain)
                        } else {
                            HStack(spacing: 12) {
                                settingsIcon("phone.fill", .green)
                                TextField("手机号", text: $gyPhone)
                                    .keyboardType(.phonePad)
                                    .autocorrectionDisabled()
                                    .foregroundStyle(Color(UIColor.label))
                            }
                            .padding(14)
                            Divider().padding(.leading, 56)
                            HStack(spacing: 12) {
                                settingsIcon("message.fill", .orange)
                                TextField("验证码", text: $gyCode)
                                    .keyboardType(.numberPad)
                                    .autocorrectionDisabled()
                                    .foregroundStyle(Color(UIColor.label))
                                Button(gyCodeSent ? "重新获取" : "获取验证码") {
                                    sendGuangyaCode()
                                }
                                .disabled(gyBusy || gyPhone.count < 11)
                            }
                            .padding(14)
                            Divider().padding(.leading, 56)
                            Button {
                                signInGuangya()
                            } label: {
                                Text("登录")
                                    .frame(maxWidth: .infinity)
                                    .foregroundStyle(Color(UIColor.label))
                                    .padding(14)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(gyBusy || gyCode.isEmpty)
                        }
                    }
                    .glassCard(cornerRadius: 16)

                    sectionHeader("日志")
                    VStack(spacing: 0) {
                        if let url = logFileURL {
                            ShareLink(item: url) {
                                HStack(spacing: 12) {
                                    settingsIcon("doc.text", .blue)
                                    Text("导出日志")
                                        .foregroundStyle(Color(UIColor.label))
                                    Spacer()
                                    Image(systemName: "square.and.arrow.up")
                                        .foregroundColor(Color(UIColor.label).opacity(0.6))
                                }
                                .padding(14)
                            }
                            .buttonStyle(.plain)
                            Divider().padding(.leading, 56)
                        }
                        // 日志上传令牌的设置行已移除（磊哥 2026-12-03）：
                        // 令牌值仍留在本机存储里，「上传日志」照常用它，
                        // 只是设置页不再有这一行。
                        Button {
                            // No status text on the row (he 2026-12-02:
                            // 「右边提示删除了」); the result goes to
                            // the top popup capsule instead (his
                            // follow-up the same night: 「上传成功提示
                            // 放到弹出胶囊里」), same toast as 清除/
                            // 清空. Success and failure both toast.
                            let token = logUploadToken.trimmingCharacters(in: .whitespacesAndNewlines)
                            Task {
                                let ok = await LogUploader.upload(token: token)
                                showToast(ok ? "已上传" : "上传失败", ok: ok)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                settingsIcon("arrow.up.doc", .green)
                                Text("上传日志")
                                    .foregroundStyle(Color(UIColor.label))
                                Spacer()
                            }
                            .padding(14)
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 56)
                        Button {
                            PLog.clear()
                            ALog.clear()
                            refreshLogFile()
                            showToast("已清空")
                        } label: {
                            HStack(spacing: 12) {
                                settingsIcon("trash", .red)
                                Text("清空日志")
                                    .foregroundStyle(Color(UIColor.label))
                                Spacer()
                            }
                            .padding(14)
                        }
                        .buttonStyle(.plain)
                    }
                    .glassCard(cornerRadius: 16)

                    // 页脚三件套（版本号 / TMDB Logo / 声明）统一节奏：
                    // 同一个灰度、等距 10、声明限宽让两行长度接近，
                    // 看着更和谐（2026-12-01 他连着提的）
                    VStack(spacing: 10) {
                        Text("版本 2.124")
                            .font(.caption)
                            .foregroundColor(Color(UIColor.label).opacity(0.5))
                        Image("TMDBLogo")
                            .resizable()
                            .scaledToFit()
                            .frame(height: 28)
                        Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
                            .font(.footnote)
                            .foregroundColor(Color(UIColor.label).opacity(0.5))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 300)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)

                }
                .padding()
            }
        }
        .overlay(alignment: .top) {
            if let toastText {
                HStack(spacing: 6) {
                    // 失败要红叉（磊哥 2026-12-03：日志上传失败
                    // 提示红色的 X），别再一律对勾。
                    Image(systemName: toastOK ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundColor(toastOK ? .green : .red)
                    Text(toastText)
                        .font(.subheadline).bold()
                }
                .foregroundColor(Color(UIColor.label))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .glassEffect(.regular, in: Capsule())
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .navigationTitle("设置")
        .onAppear { refreshLogFile(); refreshCacheSize(); initTMDBDrafts(); initGuangya() }
    }

    private func initTMDBDrafts() {
        guard !tmdbDraftsReady else { return }
        tmdbDraftsReady = true
        // 开关从没存过时（旧版升上来的）：已经填过密钥就算打开，
        // 别让升级把他现成的 TMDB 配置关掉。
        if UserDefaults.standard.object(forKey: "tmdb_custom_enabled") == nil {
            tmdbCustomEnabled = !tmdbApiKey.isEmpty
        }
        tmdbBaseDraft = tmdbApiBase.isEmpty ? "https://api.themoviedb.org" : tmdbApiBase
        tmdbKeyDraft = tmdbApiKey
    }

    private func initGuangya() {
        gyLoggedIn = GuangyaStore.isLoggedIn
        if gyPhone.isEmpty { gyPhone = GuangyaStore.phone }
    }

    private func sendGuangyaCode() {
        gyBusy = true
        Task {
            do {
                try await GuangyaService.shared.sendSMSCode(phone: gyPhone)
                gyCodeSent = true
                showToast("验证码已发送")
            } catch {
                showToast(error.localizedDescription, ok: false)
            }
            gyBusy = false
        }
    }

    private func signInGuangya() {
        gyBusy = true
        Task {
            do {
                try await GuangyaService.shared.signIn(phone: gyPhone, code: gyCode)
                gyLoggedIn = true
                gyCode = ""
                gyCodeSent = false
                showToast("已登录")
            } catch {
                showToast(error.localizedDescription, ok: false)
            }
            gyBusy = false
        }
    }

    private func testAndSaveTMDB() {
        let base = tmdbBaseDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = tmdbKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        tmdbTesting = true
        Task {
            let ok = await TMDBClient.shared.verify(key: key, base: base)
            tmdbTesting = false
            if ok {
                tmdbApiKey = key
                tmdbApiBase = base.isEmpty ? "https://api.themoviedb.org" : base
                showToast("已保存")
            } else {
                showToast("连接失败", ok: false)
            }
        }
    }

    private func refreshCacheSize() {
        let bytes = Int64(URLCache.shared.currentDiskUsage + URLCache.shared.currentMemoryUsage)
            + ImageCacheStore.shared.diskUsage()
        cacheSizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func clearCache() {
        ImageCacheStore.shared.clearAll()
        URLCache.shared.removeAllCachedResponses()
        WKWebsiteDataStore.default().removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: Date(timeIntervalSince1970: 0)
        ) {}
        refreshCacheSize()
        showToast("已清除")
    }

    /// 顶部弹出胶囊回执（磊哥 2026-12-02 定的，取代按钮文字
    /// 变「已清除」还一直挂着的旧做法）：弹一下，2 秒自动收；
    /// 清除缓存、清空日志共用同一个。
    private func showToast(_ text: String, ok: Bool = true) {
        toastOK = ok
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            toastText = text
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if toastText == text {
                withAnimation(.easeOut(duration: 0.25)) { toastText = nil }
            }
        }
    }

    private func refreshLogFile() {
        // 设置里只出一个「日志」导出（磊哥 2026-12-02 定）：分享时
        // 自动打包成 zip，里面是两个独立 .log 文件（播放器一个、
        // App 一个）；记录与上传也仍然是两个 log 各走各的。
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("emby-logs.zip")
        let zip = ZipStore.zip(files: [
            (name: "emby-player.log", data: Data(PLog.text().utf8)),
            (name: "emby-app.log", data: Data(ALog.text().utf8)),
        ])
        try? zip.write(to: url, options: .atomic)
        logFileURL = url
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.subheadline).bold()
            .foregroundColor(Color(UIColor.label).opacity(0.55))
            .padding(.leading, 4)
    }

    private func appearanceTile(title: String, tag: Int) -> some View {
        Button {
            appearanceMode = tag
        } label: {
            VStack(spacing: 8) {
                appearancePreview(tag)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(Color(UIColor.label))
                Image(systemName: appearanceMode == tag ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundColor(appearanceMode == tag ? .blue : Color(UIColor.label).opacity(0.3))
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func appearancePreview(_ tag: Int) -> some View {
        ZStack {
            if tag == 0 {
                HStack(spacing: 0) {
                    Color.white
                    Color(white: 0.12)
                }
            } else if tag == 1 {
                Color.white
            } else {
                Color(white: 0.12)
            }
            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: 2)
                    .frame(width: 20, height: 5)
                RoundedRectangle(cornerRadius: 2)
                    .frame(width: 30, height: 4)
                RoundedRectangle(cornerRadius: 2)
                    .frame(width: 25, height: 4)
            }
            .foregroundColor(tag == 1 ? Color.black.opacity(0.7) : (tag == 2 ? Color.white.opacity(0.85) : Color.gray))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 9)
        }
        .frame(width: 54, height: 72)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color(UIColor.label).opacity(0.18), lineWidth: 1)
        )
    }

    private func settingsIcon(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 30, height: 30)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func toggleRow(icon: String, color: Color, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            settingsIcon(icon, color)
            Text(title)
                .foregroundStyle(Color(UIColor.label))
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
        }
        .padding(14)
    }

    private func settingRow(icon: String, color: Color, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            settingsIcon(icon, color)
            Text(title)
                .foregroundStyle(Color(UIColor.label))
            Spacer()
            Text(value)
                .foregroundColor(Color(UIColor.label).opacity(0.6))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(14)
    }

}

// MARK: - 播放和手势（设置二级页）

/// Second-level settings page behind the single「播放和手势」
/// entry on the Settings first page (his 2026-12-05 layout):
/// 播放 section on top with the player switches, 手势 section
/// below with the gesture switches. Helpers are local copies —
/// this view must stay self-contained.
struct PlaybackSettingsView: View {
    @AppStorage("skip_segments_enabled") private var skipSegmentsEnabled = true
    @AppStorage("auto_preload_next") private var autoPreloadNext: Bool = true
    @AppStorage("auto_play_next") private var autoPlayNextEnabled: Bool = true
    @AppStorage("player_show_speed") private var showSpeed = true
    @AppStorage("player_show_clock") private var showClock = true
    @AppStorage("player_show_battery") private var showBattery = true
    @AppStorage("gesture_double_tap") private var gestureDoubleTap: Bool = false
    @AppStorage("gesture_swipe_seek") private var gestureSwipeSeek: Bool = false
    @AppStorage("gesture_side_adjust") private var gestureSideAdjust: Bool = false
    @AppStorage("gesture_long_press_boost") private var gestureLongPressBoost: Bool = false

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    sectionHeader("播放")
                    VStack(spacing: 0) {
                        toggleRow(icon: "forward.end", color: .orange, title: "自动跳过片头片尾", isOn: $skipSegmentsEnabled)
                        Divider().padding(.leading, 56)
                        toggleRow(icon: "arrow.down.to.line", color: .cyan, title: "自动预加载下一集", isOn: $autoPreloadNext)
                        Divider().padding(.leading, 56)
                        toggleRow(icon: "forward.end.alt", color: .pink, title: "自动播放下一集", isOn: $autoPlayNextEnabled)
                        Divider().padding(.leading, 56)
                        toggleRow(icon: "arrow.down", color: .blue, title: "显示网速", isOn: $showSpeed)
                        Divider().padding(.leading, 56)
                        toggleRow(icon: "clock", color: .purple, title: "显示时间", isOn: $showClock)
                        Divider().padding(.leading, 56)
                        toggleRow(icon: "battery.100", color: .green, title: "显示电量", isOn: $showBattery)
                    }
                    .glassCard(cornerRadius: 16)

                    sectionHeader("手势")
                    VStack(spacing: 0) {
                        toggleRow(icon: "hand.tap", color: .blue, title: "双击快退 / 快进", isOn: $gestureDoubleTap)
                        Divider().padding(.leading, 56)
                        toggleRow(icon: "arrow.left.and.right", color: .orange, title: "滑动拖动进度", isOn: $gestureSwipeSeek)
                        Divider().padding(.leading, 56)
                        toggleRow(icon: "sun.max", color: .purple, title: "滑动调亮度 / 音量", isOn: $gestureSideAdjust)
                        Divider().padding(.leading, 56)
                        toggleRow(icon: "speedometer", color: .green, title: "长按临时倍速", isOn: $gestureLongPressBoost)
                    }
                    .glassCard(cornerRadius: 16)
                }
                .padding()
            }
        }
        .navigationTitle("播放和手势")
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.subheadline).bold()
            .foregroundColor(Color(UIColor.label).opacity(0.55))
            .padding(.leading, 4)
    }

    private func settingsIcon(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 30, height: 30)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func toggleRow(icon: String, color: Color, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            settingsIcon(icon, color)
            Text(title)
                .foregroundStyle(Color(UIColor.label))
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
        }
        .padding(14)
    }
}
