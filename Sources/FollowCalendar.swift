import SwiftUI

// MARK: - 追剧日历 (follow calendar, his 2026-12-05 feature)
//
// He adds a series from its detail page (calendar button beside
// the favourite heart); the followed list lives on this device.
// Layout (his 2026-12-05 pick, direction 3): a slim month grid
// on top for orientation/jumping, and the real content below —
// a feed of big cards grouped by day, upcoming days first
// (nearest first), then past days (most recent first). Air
// dates come from TMDB (seasons/episodes), cached on device
// for 12 h per series.

struct FollowEntry: Codable, Hashable, Identifiable {
    var tmdbId: Int
    var embyId: String?
    var title: String
    var poster: String?
    var year: Int?

    var id: Int { tmdbId }

    var work: TMDBWork {
        TMDBWork(tmdbId: tmdbId, mediaType: "tv", title: title,
                 date: year.map { String($0) },
                 posterURL: poster.flatMap { URL(string: $0) },
                 character: nil, popularity: 0, overview: nil)
    }
}

enum FollowStore {
    private static let key = "follow_calendar_v1"

    static func all() -> [FollowEntry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([FollowEntry].self, from: data)
        else { return [] }
        return list
    }

    private static func save(_ list: [FollowEntry]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func contains(tmdbId: Int) -> Bool {
        all().contains { $0.tmdbId == tmdbId }
    }

    /// Returns the new followed state.
    @discardableResult
    static func toggle(_ entry: FollowEntry) -> Bool {
        var list = all()
        if let i = list.firstIndex(where: { $0.tmdbId == entry.tmdbId }) {
            list.remove(at: i)
            save(list)
            return false
        }
        list.append(entry)
        save(list)
        return true
    }
}

/// One scheduled episode on the calendar.
struct CalEpisode: Codable, Hashable, Identifiable {
    var tmdbId: Int
    var seriesTitle: String
    var season: Int
    var episode: Int
    var name: String?
    var airDate: String  // "yyyy-MM-dd"
    var id: String { "\(tmdbId)-\(season)-\(episode)" }
}

private struct AirCacheEntry: Codable {
    var fetchedAt: Double
    var episodes: [CalEpisode]
}

private enum FollowAirCache {
    private static let key = "follow_air_cache_v1"
    private static let ttl: Double = 12 * 3600

    static func episodes(tmdbId: Int) -> [CalEpisode]? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let map = try? JSONDecoder().decode([String: AirCacheEntry].self, from: data),
              let hit = map[String(tmdbId)],
              Date().timeIntervalSince1970 - hit.fetchedAt < ttl
        else { return nil }
        return hit.episodes
    }

    static func store(tmdbId: Int, episodes: [CalEpisode]) {
        var map: [String: AirCacheEntry] = [:]
        if let data = UserDefaults.standard.data(forKey: key),
           let old = try? JSONDecoder().decode([String: AirCacheEntry].self, from: data) {
            map = old
        }
        map[String(tmdbId)] = AirCacheEntry(fetchedAt: Date().timeIntervalSince1970, episodes: episodes)
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

struct FollowCalendarView: View {
    @EnvironmentObject var client: EmbyClient
    @State private var entries: [FollowEntry] = []
    @State private var dayMap: [String: [CalEpisode]] = [:]
    @State private var monthCursor = Date()
    @State private var selectedKey: String = ""
    @State private var loading = false
    @State private var itemsById: [String: EmbyItem] = [:]

    private let cal = Calendar(identifier: .gregorian)
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 7)

    var body: some View {
        ZStack {
            AppBackground()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if entries.isEmpty && !loading {
                            Text("暂无追剧")
                                .font(.subheadline)
                                .foregroundColor(Color(UIColor.label).opacity(0.55))
                                .frame(maxWidth: .infinity)
                                .padding(.top, 60)
                        } else {
                            VStack(spacing: 10) {
                                monthHeader
                                weekdayHeader
                                monthGrid { key in
                                    withAnimation(.easeInOut(duration: 0.25)) {
                                        proxy.scrollTo(key, anchor: .top)
                                    }
                                }
                            }
                            .padding(12)
                            .glassCard(cornerRadius: 20)
                            feedList
                        }
                    }
                    .padding()
                }
            }
        }
        .navigationTitle("追剧日历")
        .task { await load() }
        // The tab bar keeps visited tabs alive (opacity), so
        // .task/.onAppear don't refire on tab switches; the
        // detail page's follow toggle posts .userDataDidChange,
        // which is the reliable "list changed" signal here.
        .onReceive(NotificationCenter.default.publisher(for: .userDataDidChange)) { _ in
            Task { await load() }
        }
    }

    // MARK: slim month grid

    private var monthHeader: some View {
        HStack {
            Button { shiftMonth(-1) } label: {
                Image(systemName: "chevron.left").font(.body.bold())
                    .frame(width: 36, height: 36)
                    .glassEffect(.regular, in: Circle())
            }
            .buttonStyle(.plain)
            Spacer()
            Text(monthTitle)
                .font(.title3).bold()
            Spacer()
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    monthCursor = Date()
                    selectedKey = todayKey
                }
            } label: {
                Text("今天")
                    .font(.subheadline).bold()
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .glassEffect(.regular, in: Capsule())
            }
            .buttonStyle(.plain)
            Button { shiftMonth(1) } label: {
                Image(systemName: "chevron.right").font(.body.bold())
                    .frame(width: 36, height: 36)
                    .glassEffect(.regular, in: Circle())
            }
            .buttonStyle(.plain)
        }
        .foregroundColor(Color(UIColor.label))
    }

    private var weekdayHeader: some View {
        HStack(spacing: 2) {
            ForEach(Array(["一", "二", "三", "四", "五", "六", "日"].enumerated()), id: \.offset) { idx, d in
                Text(d)
                    .font(.caption).bold()
                    .foregroundColor(idx >= 5 ? Color.orange.opacity(0.9) : Color(UIColor.label).opacity(0.5))
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func monthGrid(onDayTap: @escaping (String) -> Void) -> some View {
        LazyVGrid(columns: columns, spacing: 2) {
            ForEach(Array(monthCells.enumerated()), id: \.offset) { _, cell in
                if let date = cell {
                    dayCell(date, onDayTap: onDayTap)
                } else {
                    Color.clear.frame(height: 44)
                }
            }
        }
    }

    /// Stable per-series colour for the day dots.
    private func seriesColor(_ title: String) -> Color {
        var h = 0
        for u in title.unicodeScalars { h = (h &* 31 &+ Int(u.value)) & 0xFFFFFF }
        return Color(hue: Double(h % 360) / 360.0, saturation: 0.55, brightness: 0.75)
    }

    private func dayCell(_ date: Date, onDayTap: @escaping (String) -> Void) -> some View {
        let key = dayKey(date)
        let eps = dayMap[key] ?? []
        let isToday = cal.isDateInToday(date)
        let selected = key == selectedKey
        let shows = Array(Set(eps.map { $0.seriesTitle })).sorted()
        return Button {
            selectedKey = key
            if !eps.isEmpty { onDayTap(key) }
        } label: {
            VStack(spacing: 3) {
                Text("\(cal.component(.day, from: date))")
                    .font(.subheadline).bold()
                    .foregroundColor(selected ? .white : Color(UIColor.label))
                    .frame(width: 26, height: 26)
                    .background {
                        if selected {
                            Circle().fill(Color.accentColor)
                        } else if isToday {
                            Circle().stroke(Color.accentColor, lineWidth: 1.5)
                        }
                    }
                HStack(spacing: 3) {
                    ForEach(shows.prefix(3), id: \.self) { s in
                        Circle()
                            .fill(seriesColor(s))
                            .frame(width: 4, height: 4)
                    }
                }
                .frame(height: 4)
                .opacity(shows.isEmpty ? 0 : 1)
            }
            .frame(height: 44)
            .frame(maxWidth: .infinity)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(Color.accentColor.opacity(0.22))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: feed

    /// Day groups in feed order: upcoming (nearest first), then
    /// past (most recent first).
    private var feedGroups: [(key: String, eps: [CalEpisode])] {
        let upcoming = dayMap.keys.filter { $0 >= todayKey }.sorted()
        let past = dayMap.keys.filter { $0 < todayKey }.sorted(by: >)
        return (upcoming + past).map { k in
            (key: k, eps: (dayMap[k] ?? []).sorted { $0.seriesTitle < $1.seriesTitle })
        }
    }

    private var feedList: some View {
        VStack(alignment: .leading, spacing: 18) {
            if feedGroups.isEmpty && !loading {
                Text("暂无排期")
                    .font(.subheadline)
                    .foregroundColor(Color(UIColor.label).opacity(0.55))
                    .padding(.leading, 4)
            }
            ForEach(feedGroups, id: \.key) { group in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text(dayTitle(group.key))
                            .font(.headline)
                        if group.key == todayKey {
                            Text("今天")
                                .font(.caption2).bold()
                                .foregroundColor(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.accentColor, in: Capsule())
                        }
                    }
                    .padding(.leading, 4)
                    VStack(spacing: 10) {
                        ForEach(group.eps) { ep in
                            feedCard(ep)
                        }
                    }
                }
                .id(group.key)
            }
        }
    }

    private func feedCard(_ ep: CalEpisode) -> some View {
        let entry = entries.first { $0.tmdbId == ep.tmdbId }
        let aired = ep.airDate <= todayKey
        let content = HStack(spacing: 12) {
            CachedAsyncImage(url: entry?.poster.flatMap { URL(string: $0) }) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                Color(UIColor.label).opacity(0.08)
            }
            .frame(width: 64, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 5) {
                Text(ep.seriesTitle)
                    .font(.headline)
                    .lineLimit(1)
                Text("第\(ep.season)季第\(ep.episode)集")
                    .font(.subheadline).bold()
                    .foregroundColor(Color(UIColor.label).opacity(0.8))
                if let name = ep.name, !name.isEmpty {
                    Text(name)
                        .font(.caption)
                        .foregroundColor(Color(UIColor.label).opacity(0.55))
                        .lineLimit(1)
                }
                Text(aired ? "已更新" : "待更新")
                    .font(.caption2).bold()
                    .foregroundColor(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(aired ? Color.green : Color.orange, in: Capsule())
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote).bold()
                .foregroundColor(Color(UIColor.label).opacity(0.35))
        }
        .padding(10)
        .contentShape(Rectangle())
        return Group {
            if let entry, let embyId = entry.embyId, let item = itemsById[embyId] {
                NavigationLink(value: item) { content }
                    .buttonStyle(.plain)
            } else if let entry {
                NavigationLink(value: entry.work) { content }
                    .buttonStyle(.plain)
            } else {
                content
            }
        }
        .glassCard(cornerRadius: 16)
    }

    // MARK: data

    private func load() async {
        entries = FollowStore.all()
        if selectedKey.isEmpty { selectedKey = todayKey }
        // Library items for row navigation (best effort).
        for e in entries {
            if let embyId = e.embyId, itemsById[embyId] == nil,
               let item = try? await client.fetchItemDetail(id: embyId) {
                itemsById[embyId] = item
            }
        }
        loading = true
        var map: [String: [CalEpisode]] = [:]
        for e in entries {
            let eps: [CalEpisode]
            if let cached = FollowAirCache.episodes(tmdbId: e.tmdbId) {
                eps = cached
            } else {
                eps = await fetchSchedule(e)
                FollowAirCache.store(tmdbId: e.tmdbId, episodes: eps)
            }
            for ep in eps { map[ep.airDate, default: []].append(ep) }
        }
        dayMap = map
        loading = false
        // If this month has no episode at all (e.g. the followed
        // show already finished, or starts later), jump the grid
        // to the most relevant month instead of a blank one: the
        // next upcoming episode's month, else the latest
        // episode's month.
        let monthPrefix = String(todayKey.prefix(7))
        if !map.keys.contains(where: { $0.hasPrefix(monthPrefix) }) {
            let keys = map.keys.sorted()
            let target = keys.first(where: { $0 >= todayKey }) ?? keys.last
            if let target, let d = parseDay(target) {
                monthCursor = d
            }
        }
    }

    private func fetchSchedule(_ entry: FollowEntry) async -> [CalEpisode] {
        let tmdb = TMDBClient.shared
        var out: [CalEpisode] = []
        for season in await tmdb.fetchSeasons(tmdbId: entry.tmdbId) {
            for ep in await tmdb.fetchEpisodes(tmdbId: entry.tmdbId, season: season.number) {
                guard let air = ep.airDate, air.count >= 10 else { continue }
                out.append(CalEpisode(tmdbId: entry.tmdbId,
                                      seriesTitle: entry.title,
                                      season: season.number,
                                      episode: ep.number,
                                      name: ep.name,
                                      airDate: String(air.prefix(10))))
            }
        }
        return out
    }

    // MARK: date helpers

    private var todayKey: String { dayKey(Date()) }

    private func dayKey(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = cal
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    private func parseDay(_ key: String) -> Date? {
        let f = DateFormatter()
        f.calendar = cal
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: key)
    }

    private var monthTitle: String {
        let f = DateFormatter()
        f.calendar = cal
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月"
        return f.string(from: monthCursor)
    }

    private func dayTitle(_ key: String) -> String {
        guard let d = parseDay(key) else { return key }
        let out = DateFormatter()
        out.calendar = cal
        out.locale = Locale(identifier: "zh_CN")
        out.dateFormat = "M月d日 EEEE"
        return out.string(from: d)
    }

    /// Month cells with Monday-first leading blanks (nil = blank).
    private var monthCells: [Date?] {
        let comps = cal.dateComponents([.year, .month], from: monthCursor)
        guard let first = cal.date(from: comps),
              let range = cal.range(of: .day, in: .month, for: first) else { return [] }
        // Calendar.weekday: 1 = Sunday. Monday-first offset:
        let weekday = cal.component(.weekday, from: first)
        let blanks = (weekday + 5) % 7
        var cells: [Date?] = Array(repeating: nil, count: blanks)
        for day in range {
            if let d = cal.date(byAdding: .day, value: day - 1, to: first) {
                cells.append(d)
            }
        }
        return cells
    }

    private func shiftMonth(_ delta: Int) {
        if let d = cal.date(byAdding: .month, value: delta, to: monthCursor) {
            withAnimation(.easeInOut(duration: 0.2)) { monthCursor = d }
        }
    }
}
