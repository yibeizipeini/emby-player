import SwiftUI
import WebKit
import AVKit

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
                        Text("Emby 播放器")
                            .font(.largeTitle.bold())
                            .foregroundStyle(Color(UIColor.label))
                    }
                    .padding(.top, 48)

                    VStack(spacing: 0) {
                        fieldRow(icon: "server.rack", placeholder: "服务器地址，如 192.168.1.10:8096") {
                            TextField("", text: $server, prompt: Text("服务器地址，如 192.168.1.10:8096").foregroundColor(Color(UIColor.label).opacity(0.55)))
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
                            SecureField("", text: $pass, prompt: Text("密码").foregroundColor(Color(UIColor.label).opacity(0.55)))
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

struct HomeView: View {
    @EnvironmentObject var client: EmbyClient
    @State private var resume: [EmbyItem] = []
    @State private var latest: [EmbyItem] = []
    @State private var latestMovies: [EmbyItem] = []
    @State private var latestSeries: [EmbyItem] = []
    @State private var topRated: [EmbyItem] = []
    @State private var heroIndex = 0
    @State private var errorText = ""

    private let heroTimer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private var heroItems: [EmbyItem] {
        let withBackdrop = latest.filter { !($0.BackdropImageTags?.isEmpty ?? true) }
        return Array((withBackdrop.isEmpty ? latest : withBackdrop).prefix(5))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if !errorText.isEmpty {
                            Text(errorText)
                                .foregroundColor(.red)
                                .font(.footnote)
                                .padding(.horizontal)
                        }
                        if !heroItems.isEmpty {
                            hero
                        }
                        rows
                    }
                    .padding(.bottom, 10)
                }
                .ignoresSafeArea(edges: .top)
            }
            .navigationDestination(for: EmbyItem.self) { item in
                ItemDestination(item: item)
            }
            .toolbar(.hidden, for: .navigationBar)
            .task { await load() }
            .refreshable { await load() }
            .onReceive(heroTimer) { _ in
                guard heroItems.count > 1 else { return }
                withAnimation {
                    heroIndex = (heroIndex + 1) % heroItems.count
                }
            }
        }
    }

    private var hero: some View {
        TabView(selection: $heroIndex) {
            ForEach(Array(heroItems.enumerated()), id: \.element.id) { idx, item in
                NavigationLink(value: item) {
                    HeroCell(item: item)
                }
                .buttonStyle(.plain)
                .tag(idx)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .always))
        .frame(height: 560)
    }

    @ViewBuilder
    private var rows: some View {
        if !resume.isEmpty {
            WideRow(title: "继续观看", items: resume)
        }
        if !latest.isEmpty {
            PosterRow(title: "最新入库", items: latest, gridTitle: "最新入库") {
                try await client.fetchLatest(types: "Movie,Series", limit: 60)
            }
        }
        if !latestMovies.isEmpty {
            PosterRow(title: "最新电影", items: latestMovies, gridTitle: "最新电影") {
                try await client.fetchLatest(types: "Movie", limit: 60)
            }
        }
        if !latestSeries.isEmpty {
            PosterRow(title: "最新剧集", items: latestSeries, gridTitle: "最新剧集") {
                try await client.fetchLatest(types: "Series", limit: 60)
            }
        }
        if !topRated.isEmpty {
            PosterRow(title: "热门推荐", items: topRated, gridTitle: "热门推荐") {
                try await client.fetchTopRated(limit: 60)
            }
        }
    }

    private func load() async {
        resume = (try? await client.fetchResume()) ?? []
        latest = (try? await client.fetchLatest(types: "Movie,Series")) ?? []
        latestMovies = (try? await client.fetchLatest(types: "Movie")) ?? []
        latestSeries = (try? await client.fetchLatest(types: "Series")) ?? []
        topRated = (try? await client.fetchTopRated()) ?? []
        if resume.isEmpty && latest.isEmpty && latestMovies.isEmpty && latestSeries.isEmpty && topRated.isEmpty {
            errorText = "加载失败或媒体库为空，下拉重试"
        } else {
            errorText = ""
        }
    }
}

/// Title treatment: the title's logo artwork when one can be found
/// (the server's Logo image, else TMDB), plain text otherwise.
struct TitleLogoView: View {
    let logoURL: URL?
    let title: String
    var height: CGFloat = 70
    var centered: Bool = true

    var body: some View {
        if let logoURL {
            AsyncImage(url: logoURL) { phase in
                if let img = phase.image {
                    img.resizable().scaledToFit()
                } else {
                    fallbackText
                }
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
            .foregroundColor(.white)
            .multilineTextAlignment(centered ? .center : .leading)
            .lineLimit(2)
    }
}

/// Backdrop artwork: the server's own image first, with TMDB's high-res
/// textless backdrop laid over it once it arrives (needs the TMDB key
/// from Settings; without a key or a match the server art stays).
struct BackdropImageView: View {
    @EnvironmentObject var client: EmbyClient
    let item: EmbyItem
    var maxWidth: Int = 1920
    var tmdbSize: String = "original"
    var placeholder: Color = .black
    @State private var tmdbURL: URL?

    var body: some View {
        ZStack {
            if let url = client.backdropURL(item, maxWidth: maxWidth) {
                AsyncImage(url: url) { phase in
                    if let img = phase.image {
                        img.resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
            if let tmdbURL {
                AsyncImage(url: tmdbURL) { phase in
                    if let img = phase.image {
                        img.resizable().scaledToFill()
                    } else {
                        Color.clear
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .task(id: item.Id) {
            tmdbURL = await TMDBClient.shared.fetchBackdropURL(for: item, size: tmdbSize)
        }
    }
}

struct HeroCell: View {
    @EnvironmentObject var client: EmbyClient
    let item: EmbyItem
    @State private var logoURL: URL?

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 560)
            .overlay { BackdropImageView(item: item, tmdbSize: "w1280") }
            .overlay {
                LinearGradient(colors: [.black.opacity(0.25), .clear, .black.opacity(0.55), Color(UIColor.systemBackground)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay {
            VStack(spacing: 10) {
                Spacer()
                Text("最新")
                    .font(.caption).bold()
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.45))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 1))
                TitleLogoView(logoURL: logoURL, title: item.Name, height: 76, centered: true)
                metaLine
                if let ov = item.Overview, !ov.isEmpty {
                    Text(ov)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 28)
                }
                HStack(spacing: 12) {
                    Label("播放", systemImage: "play.fill")
                        .font(.headline)
                        .foregroundColor(.black)
                        .padding(.horizontal, 44)
                        .padding(.vertical, 12)
                        .background(Color.white)
                        .clipShape(Capsule())
                    Image(systemName: "plus")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .glassEffect(.regular, in: Circle())
                }
                .padding(.top, 6)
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

    private var metaLine: some View {
        var parts: [String] = [item.type == "Series" ? "剧集" : "电影"]
        if let genres = item.Genres {
            parts += genres.prefix(2)
        }
        return HStack(spacing: 6) {
            Text(parts.joined(separator: " · "))
                .font(.subheadline).bold()
                .foregroundColor(.white)
            if let r = item.CommunityRating {
                Text("★ \(String(format: "%.1f", r))")
                    .font(.subheadline).bold()
                    .foregroundColor(.white)
            }
        }
    }
}

struct WideRow: View {
    let title: String
    let items: [EmbyItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.title3).bold()
                    .foregroundStyle(Color(UIColor.label))
                Image(systemName: "chevron.right")
                    .font(.subheadline).bold()
                    .foregroundColor(Color(UIColor.label).opacity(0.5))
            }
            .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in
                        NavigationLink(value: item) {
                            WideCard(item: item)
                        }
                        .buttonStyle(.plain)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .bottomLeading) {
                if let url = client.backdropURL(item, maxWidth: 640) {
                    AsyncImage(url: url) { phase in
                        if let img = phase.image {
                            img.resizable().scaledToFill()
                        } else {
                            Color(UIColor.label).opacity(0.10)
                        }
                    }
                } else {
                    Color(UIColor.label).opacity(0.10)
                }
                if let pct = item.UserData?.PlayedPercentage, pct > 0, pct < 100 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.black.opacity(0.45)).frame(height: 4)
                            Rectangle().fill(Color.red)
                                .frame(width: geo.size.width * CGFloat(pct) / 100, height: 4)
                        }
                    }
                    .frame(height: 4)
                }
            }
            .frame(width: 300, height: 169)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            Text(item.SeriesName ?? item.Name)
                .font(.subheadline).bold()
                .foregroundStyle(Color(UIColor.label))
                .lineLimit(1)
                .frame(width: 300, alignment: .leading)
            Text(subtitle)
                .font(.caption)
                .foregroundColor(Color(UIColor.label).opacity(0.6))
                .lineLimit(1)
                .frame(width: 300, alignment: .leading)
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if item.type == "Episode" {
            if let s = item.ParentIndexNumber, let e = item.IndexNumber {
                parts.append("第\(s)季第\(e)集")
            }
            if item.SeriesName != nil {
                parts.append(item.Name)
            }
        } else if let y = item.ProductionYear {
            parts.append(String(y))
        }
        if let total = item.RunTimeTicks, total > 0, item.resumeTicks > 0 {
            let remain = max(1, Int((total - item.resumeTicks) / 10_000_000 / 60))
            parts.append("还剩 \(remain) 分钟")
        }
        return parts.joined(separator: " · ")
    }
}

struct PosterRow: View {
    let title: String
    let items: [EmbyItem]
    let gridTitle: String
    let loader: () async throws -> [EmbyItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.title3).bold()
                    .foregroundStyle(Color(UIColor.label))
                Spacer()
                NavigationLink {
                    PosterGridView(title: gridTitle, loader: loader)
                } label: {
                    Text("查看全部")
                        .font(.subheadline)
                        .foregroundColor(Color(UIColor.label).opacity(0.75))
                }
            }
            .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(items) { item in
                        NavigationLink(value: item) {
                            PosterCell(item: item)
                        }
                        .buttonStyle(.plain)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                if let url = client.imageURL(item) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let img):
                            img.resizable().scaledToFill()
                        default:
                            Color(UIColor.label).opacity(0.12)
                        }
                    }
                    .frame(width: 110, height: 165)
                    .clipped()
                } else {
                    Color(UIColor.label).opacity(0.12)
                        .frame(width: 110, height: 165)
                        .overlay(Image(systemName: "film").foregroundColor(Color(UIColor.label).opacity(0.6)))
                }
                if let pct = item.UserData?.PlayedPercentage, pct > 0, pct < 100 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.black.opacity(0.45)).frame(height: 4)
                            Rectangle().fill(Color.red)
                                .frame(width: geo.size.width * CGFloat(pct) / 100, height: 4)
                        }
                    }
                    .frame(height: 4)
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
                            if let pct = ep.UserData?.PlayedPercentage, pct > 0, pct < 100 {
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
    let item: EmbyItem
    @State private var detail: EmbyItem?
    @State private var rootItem: EmbyItem?
    @State private var episodes: [EmbyItem] = []
    @State private var people: [EmbyPerson] = []
    @State private var selectedSeason: Int?
    @State private var overviewExpanded = false
    @State private var playItem: EmbyItem?
    @State private var logoURL: URL?
    @State private var isFavorite = false
    @State private var localTrailers: [EmbyItem] = []
    @State private var webTrailer: TrailerWebTarget?
    @State private var tmdbTrailers: [(name: String, url: String)] = []
    @State private var stills: [URL] = []
    @State private var contentRatings: [(region: String, code: String)] = []
    @State private var isPlayed = false
    @State private var tmdbVote: Double?
    @State private var seasonRatings: [Int: Double] = [:]
    @State private var seasonRatingsFromTMDB = false
    @State private var stillViewer: StillViewerTarget?

    private var current: EmbyItem { detail ?? rootItem ?? item }
    private var isSeries: Bool { current.type == "Series" }

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 22) {
                        posterHeader
                        playBlock
                        overviewBlock
                        ratingsRow
                        if isSeries {
                            episodesBlock
                        }
                        trailersBlock
                        stillsBlock
                        castBlock
                        parentsGuideBlock
                        resourceBlock
                    }
                    .padding(.horizontal)
                    .padding(.top, 16)
                    .padding(.bottom, 28)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .ignoresSafeArea(edges: .top)
            .overlay(alignment: .topLeading) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.35), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 16)
                .padding(.top, 6)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .fullScreenCover(item: $playItem) { p in
            PlayerScreen(item: p)
        }
        .fullScreenCover(item: $webTrailer) { target in
            TrailerPlayerView(target: target)
        }
        .fullScreenCover(item: $stillViewer) { target in
            StillViewer(urls: target.urls, startIndex: target.index)
        }
        .task { await load() }
    }

    // MARK: header: backdrop banner + logo overlay

    // The header is built on a fixed-size clear base with overlays only:
    // an overlay can never change the layout, so the backdrop's intrinsic
    // image size (1920 wide) has no way to push the bottom row off-screen,
    // which is what three rounds of GeometryReader/ZStack framing failed
    // to prevent.
    // MARK: poster header (reference layout: poster card, centred
    // logo + meta line, action row below in playBlock)

    private var posterHeader: some View {
        VStack(spacing: 14) {
            Color.clear
                .frame(maxWidth: .infinity)
                .aspectRatio(0.82, contentMode: .fit)
                .overlay {
                    if let url = client.imageURL(current, maxHeight: 1200) {
                        AsyncImage(url: url) { phase in
                            if let img = phase.image {
                                img.resizable().scaledToFill()
                            } else {
                                Color(UIColor.label).opacity(0.08)
                            }
                        }
                    } else {
                        BackdropImageView(item: current, placeholder: Color(UIColor.label).opacity(0.08))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 28))
            TitleLogoView(logoURL: logoURL, title: current.Name, height: 50, centered: true)
            if !metaLine.isEmpty {
                Text(metaLine)
                    .font(.subheadline)
                    .foregroundColor(Color(UIColor.label).opacity(0.65))
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var metaLine: String {
        var parts: [String] = []
        let genres = (current.Genres ?? []).prefix(3).map(genreZH)
        if !genres.isEmpty { parts.append(genres.joined(separator: "/")) }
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
                        AsyncImage(url: imageURL) { phase in
                            switch phase {
                            case .success(let img):
                                img.resizable().scaledToFill()
                            default:
                                Color(UIColor.label).opacity(0.10)
                            }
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
                Text(title)
                    .font(.caption)
                    .foregroundColor(Color(UIColor.label).opacity(0.75))
                    .lineLimit(1)
                    .frame(width: 200, alignment: .leading)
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
                                AsyncImage(url: u) { phase in
                                    switch phase {
                                    case .success(let img):
                                        img.resizable().scaledToFill()
                                    default:
                                        Color(UIColor.label).opacity(0.10)
                                    }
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

    // MARK: meta line (year / genres / duration / rating / quality)

    /// Chips under the title logo: year first, genres right beside it,
    /// then duration / rating / quality.
    private var metaParts: [String] {
        var parts: [String] = []
        if let y = current.ProductionYear {
            parts.append(String(y))
        }
        if let t = current.RunTimeTicks, t > 0 {
            parts.append(formatDuration(t))
        }
        if let r = current.CommunityRating {
            parts.append("★ \(String(format: "%.1f", r))")
        }
        if let q = qualityText {
            parts.append(q)
        }
        return parts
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

    private var playTarget: EmbyItem? {
        if isSeries {
            if episodes.isEmpty { return nil }
            if let r = episodes.first(where: { $0.resumeTicks > 0 }) { return r }
            if let u = episodes.first(where: { $0.UserData?.Played != true }) { return u }
            return episodes.first
        }
        return current
    }

    @ViewBuilder
    private var playBlock: some View {
        if let target = playTarget {
            HStack(spacing: 10) {
                Button {
                    playItem = target
                } label: {
                    Label(playLabel(target), systemImage: "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundColor(Color(UIColor.systemBackground))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color(UIColor.label))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                HStack(spacing: 2) {
                    favoriteIconButton
                    playedIconButton
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .glassEffect(.regular, in: Capsule())
                Menu {
                    if !localTrailers.isEmpty || !remoteTrailers.isEmpty || !tmdbTrailerList.isEmpty {
                        Button {
                            playFirstTrailer()
                        } label: {
                            Label("播放预告片", systemImage: "play.rectangle")
                        }
                    }
                    Button {
                        togglePlayed()
                    } label: {
                        Label(isPlayed ? "标记未看完" : "标记已看完", systemImage: isPlayed ? "eye.slash" : "checkmark.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Color(UIColor.label))
                        .frame(width: 44, height: 44)
                        .glassEffect(.regular, in: Circle())
                        .contentShape(Circle())
                }
            }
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

    private func togglePlayed() {
        let targetId = current.Id
        let newValue = !isPlayed
        isPlayed = newValue
        Task {
            do {
                try await client.setPlayed(itemId: targetId, played: newValue)
            } catch {
                isPlayed = !newValue
            }
        }
    }

    private func playFirstTrailer() {
        if let t = localTrailers.first {
            playItem = t
            return
        }
        if let t = remoteTrailers.first, let u = t.Url, let url = URL(string: u) {
            webTrailer = TrailerWebTarget(url: url)
            return
        }
        if let t = tmdbTrailerList.first, let url = URL(string: t.url) {
            webTrailer = TrailerWebTarget(url: url)
        }
    }

    private func toggleFavorite() {
        let targetId = current.Id
        let newValue = !isFavorite
        isFavorite = newValue
        Task {
            do {
                try await client.setFavorite(itemId: targetId, favorite: newValue)
            } catch {
                isFavorite = !newValue
            }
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

    // MARK: ratings row (multi-source; only sources with real data show)

    private var ratingsChips: [(String, String, Color)] {
        var out: [(String, String, Color)] = []
        if let v = tmdbVote, v > 0 {
            out.append(("TMDB", String(format: "%.1f", v), Color(red: 0.05, green: 0.72, blue: 0.85)))
        }
        if let v = current.CommunityRating, v > 0 {
            out.append(("Emby", String(format: "%.1f", v), Color(red: 0.20, green: 0.45, blue: 0.95)))
        }
        if let v = current.CriticRating, v > 0 {
            out.append(("烂番茄", "\(Int(v.rounded()))%", Color(red: 0.85, green: 0.20, blue: 0.15)))
        }
        return out
    }

    @ViewBuilder
    private var ratingsRow: some View {
        let chips = ratingsChips
        if !chips.isEmpty {
            HStack(spacing: 16) {
                ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in
                    HStack(spacing: 6) {
                        Text(chip.0)
                            .font(.caption2).bold()
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(chip.2)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                        Text(chip.1)
                            .font(.subheadline).bold()
                            .foregroundStyle(Color(UIColor.label))
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: overview

    private var overviewBlock: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("简介")
                .font(.headline)
                .foregroundStyle(Color(UIColor.label))
            if let ov = current.Overview, !ov.isEmpty {
                let collapsible = ov.count > 110
                ZStack(alignment: .bottom) {
                    Text(ov)
                        .font(.body)
                        .foregroundStyle(Color(UIColor.label).opacity(0.92))
                        .lineSpacing(4)
                        .lineLimit(overviewExpanded ? nil : 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if collapsible && !overviewExpanded {
                        LinearGradient(
                            colors: [Color(UIColor.systemBackground).opacity(0),
                                     Color(UIColor.systemBackground)],
                            startPoint: .top, endPoint: .bottom)
                            .frame(height: 26)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if collapsible {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            overviewExpanded.toggle()
                        }
                    }
                }
                if collapsible {
                    Button {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            overviewExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(overviewExpanded ? "收起" : "展开")
                            Image(systemName: overviewExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .font(.caption).bold()
                        .foregroundColor(Color(UIColor.label).opacity(0.75))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(UIColor.label).opacity(0.08))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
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
                            PersonCell(person: person)
                        }
                    }
                }
            }
        }
    }

    // MARK: episodes (series only)

    private func seasonChipText(_ s: Int) -> String {
        if let r = seasonRatings[s] {
            return "第\(s)季 · \(String(format: "%.1f", r))"
        }
        return "第\(s)季"
    }

    private var seasonNumbers: [Int] {
        Array(Set(episodes.compactMap { $0.ParentIndexNumber })).sorted()
    }

    private var shownEpisodes: [EmbyItem] {
        guard let s = selectedSeason else { return episodes }
        return episodes.filter { $0.ParentIndexNumber == s }
    }

    @ViewBuilder
    private var episodesBlock: some View {
        if !episodes.isEmpty {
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
                                    Text(seasonChipText(s))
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
                if seasonRatingsFromTMDB && !seasonRatings.isEmpty {
                    Text("季评分为 TMDB 各集评分均值")
                        .font(.caption)
                        .foregroundColor(Color(UIColor.label).opacity(0.45))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(shownEpisodes) { ep in
                            Button {
                                playItem = ep
                            } label: {
                                EpisodeCard(episode: ep)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: parents guide (official content ratings from TMDB)

    @ViewBuilder
    private var parentsGuideBlock: some View {
        if !contentRatings.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("家长指南")
                    .font(.headline)
                    .foregroundStyle(Color(UIColor.label))
                VStack(spacing: 0) {
                    ForEach(Array(contentRatings.enumerated()), id: \.offset) { i, entry in
                        HStack(alignment: .top, spacing: 12) {
                            Text(entry.code)
                                .font(.subheadline).bold()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Self.ratingColor(entry.code))
                                .clipShape(Capsule())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.region)
                                    .font(.subheadline)
                                    .foregroundStyle(Color(UIColor.label))
                                if let meaning = Self.ratingMeaning(entry.code) {
                                    Text(meaning)
                                        .font(.footnote)
                                        .foregroundColor(Color(UIColor.label).opacity(0.6))
                                }
                            }
                            Spacer()
                        }
                        .padding(.vertical, 10)
                        if i < contentRatings.count - 1 {
                            Divider()
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
                .glassCard(cornerRadius: 14)
                Text("分级数据来自 TMDB 官方分级")
                    .font(.caption)
                    .foregroundColor(Color(UIColor.label).opacity(0.45))
            }
        }
    }

    private static func ratingColor(_ code: String) -> Color {
        switch code {
        case "G", "TV-G", "TV-Y", "TV-Y7", "I", "普", "U":
            return .green
        case "R", "NC-17", "TV-MA", "III", "限", "18":
            return .red
        default:
            return .orange
        }
    }

    private static func ratingMeaning(_ code: String) -> String? {
        switch code {
        case "G", "TV-G", "I", "U": return "全年龄适宜"
        case "TV-Y": return "专为幼儿设计，全年龄可看"
        case "TV-Y7": return "适合 7 岁以上儿童"
        case "PG": return "建议家长指导，可能含轻微暴力或粗口"
        case "TV-PG": return "建议家长指导，可能含轻微暴力或粗口"
        case "PG-13": return "13 岁以下需家长陪同，可能含暴力、裸露或粗口"
        case "TV-14": return "14 岁以下不宜，可能含暴力、性暗示或粗口"
        case "R": return "17 岁以下需成人陪同，含暴力、性或粗口内容"
        case "NC-17": return "17 岁及以下不得观看，成人内容"
        case "TV-MA": return "17 岁以上成人节目，含明显暴力、性或粗口内容"
        case "IIA": return "儿童不宜，可能含轻微暴力或惊吓场面"
        case "IIB": return "青少年及儿童不宜，含暴力、粗口或性暗示"
        case "III": return "只准 18 岁以上人士观看"
        case "普": return "普遍级，全年龄适宜"
        case "护": return "保护级，6 岁以下不宜，6 至 12 岁需家长陪同"
        case "辅12": return "辅导级，12 岁以下不宜观看"
        case "辅15": return "辅导级，15 岁以下不宜观看"
        case "限": return "限制级，18 岁以下不得观看"
        case "12A", "12": return "12 岁以下需成人陪同"
        case "15": return "15 岁以下不宜观看"
        case "18": return "18 岁以下不得观看"
        case "NR": return "未分级"
        default: return nil
        }
    }

    // MARK: resource availability + media source details

    @ViewBuilder
    private var resourceBlock: some View {
        let sources = current.MediaSources ?? []
        if !sources.isEmpty || !isSeries {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("资源详情")
                        .font(.headline)
                        .foregroundStyle(Color(UIColor.label))
                    Spacer()
                    if sources.isEmpty {
                        Text("暂无资源")
                            .font(.caption).bold()
                            .foregroundColor(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.orange.opacity(0.15))
                            .clipShape(Capsule())
                    } else {
                        Text(sources.count > 1 ? "有资源 · \(sources.count) 个版本" : "有资源")
                            .font(.caption).bold()
                            .foregroundColor(.green)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.green.opacity(0.15))
                            .clipShape(Capsule())
                    }
                }
                if sources.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text("服务器上没有可用的媒体文件")
                            .font(.subheadline)
                            .foregroundStyle(Color(UIColor.label))
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(cornerRadius: 14)
                } else {
                    ForEach(Array(sources.enumerated()), id: \.offset) { _, src in
                        sourceCard(src)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func sourceCard(_ src: EmbyMediaSource) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: "film.stack")
                    .foregroundStyle(Color(UIColor.label).opacity(0.7))
                Text(src.Name ?? (src.Container?.uppercased() ?? "视频文件"))
                    .font(.subheadline).bold()
                    .foregroundStyle(Color(UIColor.label))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if let s = src.Size, s > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: s, countStyle: .file))
                        .font(.caption)
                        .foregroundColor(Color(UIColor.label).opacity(0.6))
                }
            }
            .padding(.bottom, 4)
            resourceGroup("视频", rows: videoRows(src))
            resourceGroup("音频", rows: audioRows(src))
            resourceGroup("字幕", rows: subtitleRows(src))
            resourceGroup("文件", rows: fileRows(src))
        }
        .padding(14)
        .glassCard(cornerRadius: 14)
    }

    @ViewBuilder
    private func resourceGroup(_ title: String, rows: [(String, String)]) -> some View {
        if !rows.isEmpty {
            Text(title)
                .font(.caption).bold()
                .foregroundColor(Color(UIColor.label).opacity(0.45))
                .padding(.top, 8)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                resourceRow(row.0, row.1)
            }
        }
    }

    private func resourceRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title)
                .foregroundColor(Color(UIColor.label).opacity(0.55))
            Spacer()
            Text(value)
                .foregroundStyle(Color(UIColor.label))
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .padding(.vertical, 6)
    }

    private func mbpsText(_ bps: Int) -> String {
        String(format: "%.1f Mbps", Double(bps) / 1_000_000)
    }

    private func fpsText(_ fps: Double) -> String {
        if abs(fps - fps.rounded()) < 0.01 { return "\(Int(fps.rounded())) fps" }
        return String(format: "%.2f fps", fps)
    }

    private func videoRows(_ src: EmbyMediaSource) -> [(String, String)] {
        guard let vs = src.MediaStreams?.first(where: { $0.type == "Video" }) else { return [] }
        var rows: [(String, String)] = []
        if let w = vs.Width, let h = vs.Height {
            var t = "\(w) × \(h)"
            if let ar = vs.AspectRatio, !ar.isEmpty { t += "（\(ar)）" }
            rows.append(("分辨率", t))
        }
        if let codec = vs.Codec, !codec.isEmpty {
            var t = codec.uppercased()
            if let p = vs.Profile, !p.isEmpty { t += " · " + p }
            if let l = vs.Level { t += " @ " + (l == l.rounded() ? String(Int(l)) : String(l)) }
            rows.append(("视频编码", t))
        }
        if let fps = vs.AverageFrameRate ?? vs.RealFrameRate, fps > 0 {
            rows.append(("帧率", fpsText(fps)))
        }
        if let br = vs.BitRate, br > 0 {
            rows.append(("视频比特率", mbpsText(br)))
        }
        if let vr = vs.VideoRange, !vr.isEmpty {
            rows.append(("动态范围", vr))
        }
        var colorParts: [String] = []
        if let cs = vs.ColorSpace, !cs.isEmpty { colorParts.append(cs) }
        if let ct = vs.ColorTransfer, !ct.isEmpty { colorParts.append(ct) }
        if let cp = vs.ColorPrimaries, !cp.isEmpty { colorParts.append(cp) }
        if !colorParts.isEmpty {
            rows.append(("色彩", colorParts.joined(separator: " · ")))
        }
        if let bd = vs.BitDepth {
            rows.append(("位深", "\(bd) bit"))
        }
        return rows
    }

    private func audioRows(_ src: EmbyMediaSource) -> [(String, String)] {
        let audios = (src.MediaStreams ?? []).filter { $0.type == "Audio" }
        return audios.enumerated().map { i, a in
            var label = "音轨 \(i + 1)"
            if let lang = a.Language, !lang.isEmpty { label += " · " + lang }
            if a.IsDefault == true { label += "（默认）" }
            var parts: [String] = []
            if let c = a.Codec, !c.isEmpty { parts.append(c.uppercased()) }
            if let ch = a.Channels { parts.append("\(ch) 声道") }
            if let sr = a.SampleRate, sr > 0 {
                parts.append(sr % 1000 == 0 ? "\(sr / 1000) kHz" : String(format: "%.1f kHz", Double(sr) / 1000))
            }
            if let br = a.BitRate, br > 0 { parts.append("\(br / 1000) kbps") }
            return (label, parts.joined(separator: " · "))
        }
    }

    private func subtitleRows(_ src: EmbyMediaSource) -> [(String, String)] {
        let subs = (src.MediaStreams ?? []).filter { $0.type == "Subtitle" }
        return subs.enumerated().map { i, s in
            var label = "字幕 \(i + 1)"
            if s.IsForced == true { label += " · 强制" }
            if s.IsDefault == true { label += "（默认）" }
            var parts: [String] = []
            if let lang = s.Language, !lang.isEmpty { parts.append(lang) }
            if let c = s.Codec, !c.isEmpty { parts.append(c.uppercased()) }
            if s.IsExternal == true { parts.append("外挂") }
            return (label, parts.joined(separator: " · "))
        }
    }

    private func fileRows(_ src: EmbyMediaSource) -> [(String, String)] {
        var rows: [(String, String)] = []
        if let c = src.Container, !c.isEmpty {
            rows.append(("格式", c.uppercased()))
        }
        if let b = src.Bitrate, b > 0 {
            rows.append(("总比特率", mbpsText(b)))
        }
        if let t = src.RunTimeTicks, t > 0 {
            rows.append(("时长", formatDuration(t)))
        }
        if let p = src.Path, !p.isEmpty {
            rows.append(("文件名", (p as NSString).lastPathComponent))
        }
        return rows
    }

    private func load() async {
        // Reset first: this view must never render a previous title's data.
        detail = nil
        rootItem = nil
        people = []
        episodes = []
        selectedSeason = nil
        overviewExpanded = false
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
        // Cast never comes from the Emby server (it returns no People data
        // at all); the app looks the credits up on TMDB itself.
        people = await TMDBClient.shared.fetchPeople(for: base)
        logoURL = client.logoURL(base)
        if logoURL == nil {
            logoURL = await TMDBClient.shared.fetchLogoURL(for: base)
        }
        isFavorite = current.UserData?.IsFavorite ?? false
        isPlayed = current.UserData?.Played ?? false
        localTrailers = (try? await client.fetchLocalTrailers(itemId: base.Id)) ?? []
        tmdbTrailers = await TMDBClient.shared.fetchTrailers(for: base)
        stills = await TMDBClient.shared.fetchStills(for: base)
        contentRatings = await TMDBClient.shared.fetchContentRatings(for: base)
        tmdbVote = await TMDBClient.shared.fetchVote(for: base)
        if base.type == "Series" {
            episodes = (try? await client.fetchEpisodes(seriesId: base.Id)) ?? []
            if selectedSeason == nil {
                if let r = episodes.first(where: { $0.resumeTicks > 0 }), let s = r.ParentIndexNumber {
                    selectedSeason = s
                } else {
                    selectedSeason = seasonNumbers.first
                }
            }
            let embySeasons = await client.fetchSeasonRatings(seriesId: base.Id)
            let tmdbSeasons = await TMDBClient.shared.fetchSeasonRatings(for: base, seasons: seasonNumbers)
            var merged = embySeasons
            for (k, v) in tmdbSeasons { merged[k] = v }
            seasonRatings = merged
            seasonRatingsFromTMDB = !tmdbSeasons.isEmpty
        }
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
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $page) {
                ForEach(Array(urls.enumerated()), id: \.offset) { idx, u in
                    AsyncImage(url: u) { phase in
                        switch phase {
                        case .success(let img):
                            img.resizable().scaledToFit()
                        default:
                            ProgressView().tint(.white)
                        }
                    }
                    .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            VStack {
                HStack {
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 34, height: 34)
                            .glassEffect(.regular, in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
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
        ZStack {
            Color.black.ignoresSafeArea()
            WatchWebView(url: target.url)
                .ignoresSafeArea()
        }
        .overlay(alignment: .topTrailing) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .glassEffect(.regular, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 16)
            .padding(.top, 8)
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
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let img):
                            img.resizable().scaledToFill()
                        default:
                            placeholder
                        }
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

struct EpisodeRow: View {
    @EnvironmentObject var client: EmbyClient
    let episode: EmbyItem

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let url = client.imageURL(episode, maxHeight: 200) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let img):
                            img.resizable().scaledToFill()
                        default:
                            Color(UIColor.label).opacity(0.12)
                        }
                    }
                } else {
                    Color(UIColor.label).opacity(0.12)
                        .overlay(Image(systemName: "play.rectangle").foregroundColor(Color(UIColor.label).opacity(0.6)))
                }
            }
            .frame(width: 128, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .bottomTrailing) {
                if let pct = episode.UserData?.PlayedPercentage, pct > 0, pct < 100 {
                    ZStack {
                        Circle()
                            .stroke(Color.white.opacity(0.22), lineWidth: 2.5)
                            .padding(2.5)
                        Circle()
                            .trim(from: 0, to: CGFloat(pct) / 100)
                            .stroke(AngularGradient(colors: [.red, .orange], center: .center, startAngle: .degrees(-90), endAngle: .degrees(270)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .padding(2.5)
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 20, height: 20)
                    .padding(5)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(Color(UIColor.label))
                    .lineLimit(2)
                HStack(spacing: 8) {
                    if let t = episode.RunTimeTicks, t > 0 {
                        Text(formatDuration(t))
                    }
                }
                .font(.caption)
                .foregroundColor(Color(UIColor.label).opacity(0.62))
            }
            Spacer()
            if episode.UserData?.Played == true {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(.green)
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

struct EpisodeCard: View {
    @EnvironmentObject var client: EmbyClient
    let episode: EmbyItem

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Group {
                if let url = client.imageURL(episode, maxHeight: 300) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let img):
                            img.resizable().scaledToFill()
                        default:
                            Color(UIColor.label).opacity(0.12)
                        }
                    }
                } else {
                    Color(UIColor.label).opacity(0.12)
                        .overlay(Image(systemName: "play.rectangle").foregroundColor(Color(UIColor.label).opacity(0.6)))
                }
            }
            .frame(width: 208, height: 117)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .topTrailing) {
                if episode.UserData?.Played == true {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let pct = episode.UserData?.PlayedPercentage, pct > 0, pct < 100 {
                    ZStack {
                        Circle()
                            .stroke(Color.white.opacity(0.22), lineWidth: 3)
                            .padding(3)
                        Circle()
                            .trim(from: 0, to: CGFloat(pct) / 100)
                            .stroke(AngularGradient(colors: [.red, .orange], center: .center, startAngle: .degrees(-90), endAngle: .degrees(270)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .padding(3)
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 24, height: 24)
                    .padding(8)
                }
            }
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Color(UIColor.label))
                .lineLimit(2)
                .frame(width: 208, alignment: .leading)
            HStack(spacing: 8) {
                if let t = episode.RunTimeTicks, t > 0 {
                    Text(formatDuration(t))
                }
            }
            .font(.caption)
            .foregroundColor(Color(UIColor.label).opacity(0.62))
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
    @State private var busy = false

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 12)]

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(results) { item in
                        NavigationLink(value: item) {
                            PosterCell(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
        }
        .navigationTitle("搜索")
        .searchable(text: $keyword, prompt: "输入片名")
        .onSubmit(of: .search) {
            Task { await doSearch() }
        }
        .overlay { if busy { ProgressView().tint(Color(UIColor.label)) } }
    }

    private func doSearch() async {
        busy = true
        do {
            results = try await client.fetchItems(parentId: "", types: "Movie,Series", recursive: true, search: keyword)
        } catch {
            results = []
        }
        busy = false
    }
}

// MARK: - 资源库 (tab): Emby login info

struct AccountView: View {
    @EnvironmentObject var client: EmbyClient
    @State private var counts: EmbyClient.ItemCounts?
    @State private var countsError: String?
    @State private var savedTip = false
    @State private var showEdit = false
    @AppStorage("emby_note") private var note = ""

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    statsCard
                    accountCard
                    if savedTip {
                        Text("已保存，登录信息已更新")
                            .font(.footnote)
                            .foregroundColor(.green)
                    }
                }
                .padding()
            }
        }
        .navigationTitle("资源库")
        .task { await loadCounts() }
        .sheet(isPresented: $showEdit) {
            AccountEditView {
                savedTip = true
                Task { await loadCounts() }
            }
        }
    }

    private func loadCounts() async {
        do {
            counts = try await client.fetchItemCounts()
            countsError = nil
        } catch {
            countsError = error.localizedDescription
        }
    }

    private var statsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "chart.bar.fill")
                    .font(.title3)
                Text("资源统计")
                    .font(.headline)
            }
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
            if counts == nil, let countsError {
                Text(countsError)
                    .font(.caption2)
                    .foregroundColor(.red.opacity(0.85))
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 16)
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

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.title3)
                Text("Emby 登录信息")
                    .font(.headline)
                Spacer()
                Button("编辑账号") { showEdit = true }
                    .font(.subheadline).bold()
            }
            VStack(spacing: 0) {
                acctRow(icon: "server.rack", value: client.server.isEmpty ? "—" : client.server)
                Divider().overlay(Color(UIColor.label).opacity(0.25))
                acctRow(icon: "person.fill", value: client.username.isEmpty ? "—" : client.username)
                Divider().overlay(Color(UIColor.label).opacity(0.25))
                acctRow(icon: "lock.fill", value: "••••••••")
                Divider().overlay(Color(UIColor.label).opacity(0.25))
                acctRow(icon: "note.text", value: note.isEmpty ? "无备注" : note, dim: note.isEmpty)
            }
            Text("登录信息只读展示；要改服务器、账号、密码或备注，点右上角「编辑账号」在单独页面里改。")
                .font(.caption)
                .foregroundColor(Color(UIColor.label).opacity(0.55))
        }
        .padding(16)
        .glassCard(cornerRadius: 16)
    }

    private func acctRow(icon: String, value: String, dim: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .frame(width: 22)
                .foregroundStyle(Color(UIColor.label).opacity(0.8))
            Text(value)
                .foregroundColor(Color(UIColor.label).opacity(dim ? 0.45 : 1))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 12)
    }
}

/// Account editing lives on its own page (his pick: login display and
/// editing separated). Credential drafts only reach the client when he
/// taps 保存并重新登录; the note binds straight to AppStorage, so it saves
/// as he types with no password involved.
struct AccountEditView: View {
    @EnvironmentObject var client: EmbyClient
    @Environment(\.dismiss) private var dismiss
    let onSaved: () -> Void
    @State private var server = ""
    @State private var user = ""
    @State private var pass = ""
    @State private var busy = false
    @State private var errorText = ""
    @AppStorage("emby_note") private var note = ""

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(spacing: 0) {
                            editRow(icon: "server.rack") {
                                TextField("", text: $server, prompt: Text("服务器地址，如 192.168.1.10:8096").foregroundColor(Color(UIColor.label).opacity(0.55)))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }
                            Divider().overlay(Color(UIColor.label).opacity(0.25))
                            editRow(icon: "person.fill") {
                                TextField("", text: $user, prompt: Text("用户名").foregroundColor(Color(UIColor.label).opacity(0.55)))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }
                            Divider().overlay(Color(UIColor.label).opacity(0.25))
                            editRow(icon: "lock.fill") {
                                SecureField("", text: $pass, prompt: Text("密码（保存时重新输入）").foregroundColor(Color(UIColor.label).opacity(0.55)))
                            }
                            Divider().overlay(Color(UIColor.label).opacity(0.25))
                            editRow(icon: "note.text") {
                                TextField("", text: $note, prompt: Text("备注，如：主账号 / 家里服务器").foregroundColor(Color(UIColor.label).opacity(0.55)))
                                    .textInputAutocapitalization(.never)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                        .glassCard(cornerRadius: 16)

                        Text("备注改完即存，不用输密码；服务器、用户名、密码要点下面的保存才生效。")
                            .font(.caption)
                            .foregroundColor(Color(UIColor.label).opacity(0.55))

                        if !errorText.isEmpty {
                            Text(errorText)
                                .font(.footnote)
                                .foregroundColor(.red)
                        }

                        Button {
                            Task { await save() }
                        } label: {
                            if busy {
                                ProgressView().tint(Color(UIColor.label))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            } else {
                                Text("保存并重新登录")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(busy || server.isEmpty || user.isEmpty || pass.isEmpty)
                    }
                    .padding()
                }
            }
            .navigationTitle("编辑账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                server = client.server
                user = client.username
            }
        }
    }

    private func editRow<Content: View>(icon: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .frame(width: 22)
                .foregroundStyle(Color(UIColor.label).opacity(0.8))
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 12)
    }

    private func save() async {
        busy = true
        errorText = ""
        do {
            try await client.login(server: server, username: user, password: pass)
            onSaved()
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
        busy = false
    }
}

// MARK: - Settings (tab)

struct SettingsView: View {
    @EnvironmentObject var client: EmbyClient
    @State private var confirmLogout = false
    @AppStorage("tmdb_api_key") private var tmdbKey = ""
    @AppStorage("appearance_mode") private var appearanceMode = 0
    @AppStorage("gesture_double_tap") private var gestureDoubleTap = true
    @AppStorage("gesture_swipe_seek") private var gestureSwipeSeek = true
    @AppStorage("gesture_side_adjust") private var gestureSideAdjust = true
    @State private var tmdbDraft = ""
    @State private var tmdbSaved = false
    @State private var tmdbShowKey = false
    @State private var tmdbTesting = false
    @State private var tmdbTestOK: Bool?
    @State private var logFileURL: URL?
    @State private var cacheSizeText: String = "计算中"
    @State private var cacheCleared = false

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    sectionHeader("外观")
                    VStack(spacing: 0) {
                        Picker("外观", selection: $appearanceMode) {
                            Text("跟随系统").tag(0)
                            Text("浅色").tag(1)
                            Text("暗色").tag(2)
                        }
                        .pickerStyle(.segmented)
                        .padding(14)
                    }
                    .glassCard(cornerRadius: 14)

                    sectionHeader("播放")
                    VStack(spacing: 0) {
                        settingRow(icon: "cpu", title: "播放内核", value: "KSPlayer · FFmpeg 直放")
                        toggleRow(icon: "hand.tap", title: "双击快进/快退", isOn: $gestureDoubleTap)
                        toggleRow(icon: "arrow.left.and.right", title: "滑动快进/快退", isOn: $gestureSwipeSeek)
                        toggleRow(icon: "sun.max", title: "两侧滑动调亮度/音量", isOn: $gestureSideAdjust)
                    }
                    .glassCard(cornerRadius: 14)

                    sectionHeader("演员数据")
                    tmdbCard

                    sectionHeader("关于")
                    VStack(spacing: 0) {
                        settingRow(icon: "info.circle", title: "版本", value: "2.32")
                    }
                    .glassCard(cornerRadius: 14)

                    sectionHeader("缓存")
                    VStack(spacing: 0) {
                        settingRow(icon: "internaldrive", title: "缓存大小", value: cacheSizeText)
                        Button {
                            clearCache()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "trash")
                                    .frame(width: 22)
                                    .foregroundStyle(Color(UIColor.label).opacity(0.8))
                                Text(cacheCleared ? "已清除" : "清除缓存")
                                    .foregroundStyle(Color(UIColor.label))
                                Spacer()
                            }
                            .padding(14)
                        }
                        .buttonStyle(.plain)
                    }
                    .glassCard(cornerRadius: 14)

                    sectionHeader("播放诊断")
                    VStack(spacing: 0) {
                        if let url = logFileURL {
                            ShareLink(item: url) {
                                HStack(spacing: 12) {
                                    Image(systemName: "doc.text")
                                        .frame(width: 22)
                                        .foregroundStyle(Color(UIColor.label).opacity(0.8))
                                    Text("导出播放日志")
                                        .foregroundStyle(Color(UIColor.label))
                                    Spacer()
                                    Image(systemName: "square.and.arrow.up")
                                        .foregroundColor(Color(UIColor.label).opacity(0.6))
                                }
                                .padding(14)
                            }
                            .buttonStyle(.plain)
                        }
                        Button {
                            PLog.clear()
                            refreshLogFile()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "trash")
                                    .frame(width: 22)
                                    .foregroundStyle(Color(UIColor.label).opacity(0.8))
                                Text("清空日志")
                                    .foregroundStyle(Color(UIColor.label))
                                Spacer()
                            }
                            .padding(14)
                        }
                        .buttonStyle(.plain)
                    }
                    .glassCard(cornerRadius: 14)

                    Button {
                        confirmLogout = true
                    } label: {
                        HStack {
                            Image(systemName: "rectangle.portrait.and.arrow.right")
                            Text("退出登录")
                                .font(.headline)
                        }
                        .foregroundColor(.red)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                    }
                    .glassCard(cornerRadius: 14)
                    .padding(.top, 4)
                }
                .padding()
            }
        }
        .navigationTitle("设置")
        .onAppear { refreshLogFile(); refreshCacheSize() }
        .confirmationDialog("确定要退出登录吗？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { client.logout() }
            Button("取消", role: .cancel) {}
        }
    }

    private func refreshCacheSize() {
        let bytes = Int64(URLCache.shared.currentDiskUsage + URLCache.shared.currentMemoryUsage)
        cacheSizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func clearCache() {
        URLCache.shared.removeAllCachedResponses()
        WKWebsiteDataStore.default().removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: Date(timeIntervalSince1970: 0)
        ) {}
        cacheCleared = true
        refreshCacheSize()
    }

    private func refreshLogFile() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("emby-player-log.txt")
        try? PLog.text().write(to: url, atomically: true, encoding: .utf8)
        logFileURL = url
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.subheadline).bold()
            .foregroundColor(Color(UIColor.label).opacity(0.55))
            .padding(.leading, 4)
    }

    private func toggleRow(icon: String, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .frame(width: 22)
                .foregroundStyle(Color(UIColor.label).opacity(0.8))
            Text(title)
                .foregroundStyle(Color(UIColor.label))
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
        }
        .padding(14)
    }

    private func settingRow(icon: String, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .frame(width: 22)
                .foregroundStyle(Color(UIColor.label).opacity(0.8))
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

    private var tmdbCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "person.2.fill")
                    .frame(width: 22)
                    .foregroundStyle(Color(UIColor.label).opacity(0.8))
                Text("TMDB 演员数据")
                    .foregroundStyle(Color(UIColor.label))
                Spacer()
                Text(tmdbKey.isEmpty ? "未填密钥" : "已启用")
                    .font(.caption).bold()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(tmdbKey.isEmpty ? Color(UIColor.label).opacity(0.12) : Color.green.opacity(0.25))
                    .clipShape(Capsule())
            }
            HStack(spacing: 8) {
                Group {
                    if tmdbShowKey {
                        TextField("粘贴 TMDB API 密钥 (v3)", text: $tmdbDraft)
                    } else {
                        SecureField("粘贴 TMDB API 密钥 (v3)", text: $tmdbDraft)
                    }
                }
                .font(.system(.subheadline, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                Button {
                    tmdbShowKey.toggle()
                } label: {
                    Image(systemName: tmdbShowKey ? "eye.slash" : "eye")
                        .foregroundColor(Color(UIColor.label).opacity(0.6))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(Color(UIColor.label).opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 14) {
                if tmdbTesting {
                    Text("验证中…")
                        .font(.subheadline)
                        .foregroundColor(Color(UIColor.label).opacity(0.55))
                } else if let ok = tmdbTestOK {
                    Text(ok ? "密钥有效" : "密钥无效或网络不通")
                        .font(.subheadline)
                        .foregroundColor(ok ? .green : .red)
                } else if tmdbSaved {
                    Text("已保存")
                        .font(.subheadline)
                        .foregroundColor(.green)
                }
                Spacer()
                if !tmdbKey.isEmpty || !tmdbDraft.isEmpty {
                    Button("清除") {
                        tmdbDraft = ""
                        tmdbKey = ""
                        tmdbSaved = false
                        tmdbTestOK = nil
                    }
                    .font(.subheadline)
                    .foregroundColor(.red)
                }
                Button("验证") {
                    let draft = tmdbDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    tmdbTesting = true
                    tmdbTestOK = nil
                    tmdbSaved = false
                    Task {
                        tmdbTestOK = await TMDBClient.shared.verify(key: draft)
                        tmdbTesting = false
                    }
                }
                .font(.subheadline).bold()
                .disabled(tmdbTesting || tmdbDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("保存") {
                    tmdbKey = tmdbDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    tmdbSaved = true
                    tmdbTestOK = nil
                }
                .font(.subheadline).bold()
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 14)
        .onAppear { tmdbDraft = tmdbKey }
    }
}

