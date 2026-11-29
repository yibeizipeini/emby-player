import SwiftUI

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
                            .foregroundStyle(.white)
                        Text("Emby 播放器")
                            .font(.largeTitle.bold())
                            .foregroundStyle(.white)
                    }
                    .padding(.top, 48)

                    VStack(spacing: 0) {
                        fieldRow(icon: "server.rack", placeholder: "服务器地址，如 192.168.1.10:8096") {
                            TextField("", text: $server, prompt: Text("服务器地址，如 192.168.1.10:8096").foregroundColor(.white.opacity(0.55)))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        Divider().overlay(Color.white.opacity(0.25))
                        fieldRow(icon: "person.fill", placeholder: "用户名") {
                            TextField("", text: $user, prompt: Text("用户名").foregroundColor(.white.opacity(0.55)))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        Divider().overlay(Color.white.opacity(0.25))
                        fieldRow(icon: "lock.fill", placeholder: "密码") {
                            SecureField("", text: $pass, prompt: Text("密码").foregroundColor(.white.opacity(0.55)))
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .glassCard()

                    if !errorText.isEmpty {
                        Text(errorText)
                            .foregroundColor(.white)
                            .font(.footnote)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .glassChip()
                    }

                    Button {
                        Task { await doLogin() }
                    } label: {
                        if busy {
                            ProgressView().tint(.white)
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
                .foregroundStyle(.white.opacity(0.8))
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

// MARK: - Home (media libraries)

struct HomeView: View {
    @EnvironmentObject var client: EmbyClient
    @State private var views: [EmbyItem] = []
    @State private var errorText = ""

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                List {
                    if !errorText.isEmpty {
                        Text(errorText).foregroundColor(.red).font(.footnote)
                    }
                    ForEach(views) { v in
                        NavigationLink {
                            LibraryView(folder: v)
                        } label: {
                            Label(v.Name, systemImage: "folder.fill")
                        }
                    }
                    Section {
                        NavigationLink {
                            SearchView()
                        } label: {
                            Label("搜索影片", systemImage: "magnifyingglass")
                        }
                    }
                    Section {
                        Button(role: .destructive) {
                            client.logout()
                        } label: {
                            Text("退出登录（\(client.username)）")
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("媒体库")
            .task { await load() }
            .refreshable { await load() }
        }
    }

    private func load() async {
        do {
            views = try await client.fetchViews()
            errorText = ""
        } catch {
            errorText = "加载失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - Library grid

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
                        NavigationLink {
                            if item.type == "Series" {
                                SeriesView(series: item)
                            } else {
                                DetailView(item: item)
                            }
                        } label: {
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
                            Color.white.opacity(0.12)
                        }
                    }
                    .frame(width: 110, height: 165)
                    .clipped()
                } else {
                    Color.white.opacity(0.12)
                        .frame(width: 110, height: 165)
                        .overlay(Image(systemName: "film").foregroundColor(.white.opacity(0.6)))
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
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 12))
            Text(item.Name)
                .font(.caption)
                .foregroundStyle(.white)
                .lineLimit(2)
                .frame(width: 110, alignment: .leading)
            if let y = item.ProductionYear {
                Text(String(y)).font(.caption2).foregroundColor(.white.opacity(0.65))
            }
        }
    }
}

// MARK: - Series episodes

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
                    NavigationLink {
                        DetailView(item: ep)
                    } label: {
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

// MARK: - Detail + play

struct DetailView: View {
    @EnvironmentObject var client: EmbyClient
    let item: EmbyItem
    @State private var showPlayer = false

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let url = client.imageURL(item, maxHeight: 900) {
                        AsyncImage(url: url) { img in
                            img.resizable().scaledToFit()
                        } placeholder: {
                            Color.white.opacity(0.12).frame(height: 300)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    Text(item.Name).font(.title2).bold().foregroundStyle(.white)
                    HStack(spacing: 12) {
                        if let y = item.ProductionYear { Text(String(y)) }
                        if let t = item.RunTimeTicks {
                            Text(durationText(t))
                        }
                        if item.resumeTicks > 0 {
                            Text("续播 \(durationText(item.resumeTicks))").foregroundColor(.orange)
                        }
                    }
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.7))
                    if let ov = item.Overview, !ov.isEmpty {
                        Text(ov)
                            .font(.body)
                            .foregroundStyle(.white)
                            .padding(14)
                            .glassCard(cornerRadius: 16)
                    }
                    Button {
                        showPlayer = true
                    } label: {
                        Label(item.resumeTicks > 0 ? "继续播放" : "播放", systemImage: "play.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.glassProminent)
                }
                .padding()
            }
        }
        .navigationTitle(item.SeriesName ?? item.Name)
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showPlayer) {
            PlayerScreen(item: item)
        }
    }

    private func durationText(_ ticks: Int64) -> String {
        let totalMinutes = Int(ticks / 10_000_000 / 60)
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        return h > 0 ? "\(h)小时\(m)分" : "\(m)分钟"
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
                        NavigationLink {
                            if item.type == "Series" {
                                SeriesView(series: item)
                            } else {
                                DetailView(item: item)
                            }
                        } label: {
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
        .overlay { if busy { ProgressView().tint(.white) } }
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
