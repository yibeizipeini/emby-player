import SwiftUI

// MARK: - 追剧日历 (follow calendar, his 2026-12-05 feature)
//
// He adds a series from its detail page (calendar button beside
// the favourite heart); the followed list lives on this device.
// The 日历 tab renders a month grid: days with a broadcast get a
// marker naming the episode; tapping a day lists that day's
// episodes below. Air dates come from TMDB (seasons/episodes),
// cached on device for 12 h per series.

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
                            monthGrid
                        }
                        .padding(12)
                        .glassCard(cornerRadius: 20)
                        dayList
                    }
                }
                .padding()
            }
        }
        .navigationTitle("追剧日历")
        .task { await load() }
    }

    // MARK: header / grid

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

    private var monthGrid: some View {
        LazyVGrid(columns: columns, spacing: 2) {
            ForEach(Array(monthCells.enumerated()), id: \.offset) { _, cell in
                if let date = cell {
                    dayCell(date)
                } else {
                    Color.clear.frame(height: 56)
                }
            }
        }
    }

    /// Stable per-series colour so different shows read apart
    /// on the grid (dot + episode capsule share the tint).
    private func seriesColor(_ title: String) -> Color {
        var h = 0
        for u in title.unicodeScalars { h = (h &* 31 &+ Int(u.value)) & 0xFFFFFF }
        return Color(hue: Double(h % 360) / 360.0, saturation: 0.55, brightness: 0.75)
    }

    private func dayCell(_ date: Date) -> some View {
        let key = dayKey(date)
        let eps = dayMap[key] ?? []
        let isToday = cal.isDateInToday(date)
        let selected = key == selectedKey
        let shows = Array(Set(eps.map { $0.seriesTitle })).sorted()
        return Button {
            selectedKey = key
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
                if let first = eps.first {
                    Text("第\(first.episode)集")
                        .font(.system(size: 8, weight: .bold))
                        .lineLimit(1)
                        .foregroundColor(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(seriesColor(first.seriesTitle), in: Capsule())
                    HStack(spacing: 3) {
                        ForEach(shows.prefix(3), id: \.self) { s in
                            Circle()
                                .fill(seriesColor(s))
                                .frame(width: 4, height: 4)
                        }
                    }
                    .frame(height: 4)
                    .opacity(shows.count > 1 ? 1 : 0)
                } else {
                    Spacer().frame(height: 12)
                }
            }
            .frame(height: 58)
            .frame(maxWidth: .infinity)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.accentColor.opacity(0.22))
                } else if !eps.isEmpty {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color(UIColor.label).opacity(0.045))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: selected day list

    private var dayList: some View {
        let eps = dayMap[selectedKey] ?? []
        return VStack(alignment: .leading, spacing: 10) {
            Text(selectedTitle)
                .font(.subheadline).bold()
                .foregroundColor(Color(UIColor.label).opacity(0.55))
                .padding(.leading, 4)
            if eps.isEmpty {
                Text("无更新")
                    .font(.subheadline)
                    .foregroundColor(Color(UIColor.label).opacity(0.55))
                    .padding(.leading, 4)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(eps.enumerated()), id: \.element.id) { idx, ep in
                        if idx > 0 { Divider().padding(.leading, 76) }
                        dayRow(ep)
                    }
                }
                .glassCard(cornerRadius: 16)
            }
        }
    }

    private func dayRow(_ ep: CalEpisode) -> some View {
        let entry = entries.first { $0.tmdbId == ep.tmdbId }
        let aired = ep.airDate <= todayKey
        let content = HStack(spacing: 12) {
            CachedAsyncImage(url: entry?.poster.flatMap { URL(string: $0) }) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                Color(UIColor.label).opacity(0.08)
            }
            .frame(width: 52, height: 74)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(ep.seriesTitle)
                    .font(.subheadline).bold()
                    .lineLimit(1)
                Text("第\(ep.season)季第\(ep.episode)集" + (ep.name.map { " · \($0)" } ?? ""))
                    .font(.caption)
                    .foregroundColor(Color(UIColor.label).opacity(0.6))
                    .lineLimit(1)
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
        .padding(12)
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

    private var monthTitle: String {
        let f = DateFormatter()
        f.calendar = cal
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月"
        return f.string(from: monthCursor)
    }

    private var selectedTitle: String {
        let f = DateFormatter()
        f.calendar = cal
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: selectedKey) else { return selectedKey }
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
