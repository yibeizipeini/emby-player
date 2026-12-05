import SwiftUI

// MARK: - 追剧日历 (follow calendar, his 2026-12-05 feature)
//
// He adds a series from its detail page (calendar button beside
// the favourite heart); the followed list lives on this device.
// Layout (his 2026-12-05 direction, modelled on a reference app
// he sent, restyled to Neo's own glass look): a WEEK strip on
// top (swipe to change weeks, today in accent colour) and one
// card below listing the selected day's episodes. No month
// grid, no long feed — simplified on purpose. Air dates come
// from TMDB (seasons/episodes), cached on device for 12 h.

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
    /// Sunday of the week currently shown in the strip.
    @State private var weekStart = FollowCalendarView.sundayOf(Date())
    @State private var selectedKey: String = ""
    @State private var loading = false
    @State private var itemsById: [String: EmbyItem] = [:]

    private let cal = Calendar(identifier: .gregorian)
    private let weekdayNames = ["日", "一", "二", "三", "四", "五", "六"]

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
                        weekCard
                        dayCard
                    }
                }
                .padding()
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

    // MARK: week strip

    private static func sundayOf(_ date: Date) -> Date {
        // weekday is locale-independent (1 = Sunday); weekOfYear
        // components would follow the device locale's first
        // weekday (Monday in zh_CN) and misalign the strip.
        let c = Calendar(identifier: .gregorian)
        let wd = c.component(.weekday, from: date)
        return c.date(byAdding: .day, value: -(wd - 1), to: c.startOfDay(for: date)) ?? date
    }

    private var weekDates: [Date] {
        (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: weekStart) }
    }

    private var weekCard: some View {
        VStack(spacing: 10) {
            HStack {
                Text(weekRangeTitle)
                    .font(.subheadline).bold()
                    .foregroundColor(Color(UIColor.label).opacity(0.7))
                Spacer()
                if dayKey(weekStart) != dayKey(Self.sundayOf(Date())) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            weekStart = Self.sundayOf(Date())
                            selectedKey = todayKey
                        }
                    } label: {
                        Text("回到今天")
                            .font(.caption).bold()
                            .foregroundColor(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 2) {
                ForEach(Array(weekDates.enumerated()), id: \.offset) { idx, date in
                    weekDayCell(idx: idx, date: date)
                }
            }
        }
        .padding(12)
        .glassCard(cornerRadius: 20)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { v in
                    if v.translation.width < -40 { shiftWeek(1) }
                    else if v.translation.width > 40 { shiftWeek(-1) }
                }
        )
    }

    private func weekDayCell(idx: Int, date: Date) -> some View {
        let key = dayKey(date)
        let has = !(dayMap[key] ?? []).isEmpty
        let isToday = cal.isDateInToday(date)
        let selected = key == selectedKey
        return Button {
            selectedKey = key
        } label: {
            VStack(spacing: 4) {
                Text("周\(weekdayNames[idx])")
                    .font(.caption2)
                    .foregroundColor(isToday ? Color.accentColor : Color(UIColor.label).opacity(0.5))
                Text("\(cal.component(.day, from: date))")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(selected ? .white : (isToday ? Color.accentColor : Color(UIColor.label)))
                    .frame(width: 34, height: 34)
                    .background {
                        if selected { Circle().fill(Color.accentColor) }
                    }
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 4, height: 4)
                    .opacity(has ? 1 : 0)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var weekRangeTitle: String {
        guard let first = weekDates.first, let last = weekDates.last else { return "" }
        let f = DateFormatter()
        f.calendar = cal
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return "\(f.string(from: first)) – \(f.string(from: last))"
    }

    private func shiftWeek(_ delta: Int) {
        guard let d = cal.date(byAdding: .day, value: delta * 7, to: weekStart) else { return }
        // Keep the same weekday selected in the new week.
        let oldIdx = weekDates.firstIndex { dayKey($0) == selectedKey } ?? 0
        withAnimation(.easeInOut(duration: 0.2)) {
            weekStart = d
            if let nd = cal.date(byAdding: .day, value: oldIdx, to: d) {
                selectedKey = dayKey(nd)
            }
        }
    }

    // MARK: selected day card

    private var dayCard: some View {
        let eps = (dayMap[selectedKey] ?? []).sorted { $0.seriesTitle < $1.seriesTitle }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(dayTitle(selectedKey))
                    .font(.headline)
                if selectedKey == todayKey {
                    Text("今天")
                        .font(.caption2).bold()
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color.accentColor, in: Capsule())
                }
            }
            if eps.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tv")
                        .font(.system(size: 30))
                        .foregroundColor(Color(UIColor.label).opacity(0.3))
                    Text("这天没有播出的剧")
                        .font(.subheadline)
                        .foregroundColor(Color(UIColor.label).opacity(0.55))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(eps.enumerated()), id: \.element.id) { idx, ep in
                        if idx > 0 { Divider().padding(.leading, 76) }
                        dayRow(ep)
                    }
                }
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 20)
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
            .frame(width: 52, height: 78)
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
        .padding(.vertical, 8)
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

    private func parseDay(_ key: String) -> Date? {
        let f = DateFormatter()
        f.calendar = cal
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: key)
    }

    private func dayTitle(_ key: String) -> String {
        guard let d = parseDay(key) else { return key }
        let out = DateFormatter()
        out.calendar = cal
        out.locale = Locale(identifier: "zh_CN")
        out.dateFormat = "M月d日 EEEE"
        return out.string(from: d)
    }
}
