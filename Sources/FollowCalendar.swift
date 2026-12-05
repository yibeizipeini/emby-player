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
    // Backdrop for the detail page header; entries saved before
    // this field existed decode as nil and the detail page
    // backfills from TMDB meta instead.
    var backdrop: String? = nil

    var id: Int { tmdbId }

    var work: TMDBWork {
        var w = TMDBWork(tmdbId: tmdbId, mediaType: "tv", title: title,
                         date: year.map { String($0) },
                         posterURL: poster.flatMap { URL(string: $0) },
                         character: nil, popularity: 0, overview: nil)
        w.backdropURL = backdrop.flatMap { URL(string: $0) }
        return w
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
    // 观看历史卡（他 2026-12-05 定的：就放追剧日历页里，一张卡
    // 带本月时长图表，电影/剧集用不同颜色的图标区分）
    @State private var history: [PlayHistoryEntry] = []
    @State private var historyPlayItem: EmbyItem?
    @State private var chartDay: Int?
    @State private var confirmClearHistory = false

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
                    historyCard
                }
                .padding()
            }
        }
        .navigationTitle("追剧日历")
        .fullScreenCover(item: $historyPlayItem) { p in
            PlayerScreen(item: p)
        }
        .confirmationDialog("清空观看历史？", isPresented: $confirmClearHistory, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                PlayHistoryStore.clear()
                history = []
                chartDay = nil
            }
            Button("取消", role: .cancel) {}
        }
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

    private struct DayGroup {
        var entry: FollowEntry?
        var title: String
        var eps: [CalEpisode]
    }

    /// Episodes grouped by series (his 2026-12-05 screenshot: a
    /// full-season drop day repeated the same poster + title on
    /// every row — group them under one series header instead).
    private var dayGroups: [DayGroup] {
        let eps = dayMap[selectedKey] ?? []
        var order: [Int] = []
        var byId: [Int: [CalEpisode]] = [:]
        for ep in eps {
            if byId[ep.tmdbId] == nil { order.append(ep.tmdbId) }
            byId[ep.tmdbId, default: []].append(ep)
        }
        return order.map { tid in
            let list = (byId[tid] ?? []).sorted {
                ($0.season, $0.episode) < ($1.season, $1.episode)
            }
            return DayGroup(entry: entries.first { $0.tmdbId == tid },
                            title: list.first?.seriesTitle ?? "",
                            eps: list)
        }
        .sorted { $0.title < $1.title }
    }

    private var dayCard: some View {
        let groups = dayGroups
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
            if groups.isEmpty {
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
                    ForEach(Array(groups.enumerated()), id: \.offset) { idx, g in
                        if idx > 0 { Divider().padding(.vertical, 4) }
                        dayGroupView(g)
                    }
                }
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 20)
    }

    private func dayGroupView(_ g: DayGroup) -> some View {
        let multiSeason = Set(g.eps.map { $0.season }).count > 1
        // 全组同一状态时状态胶囊只在组头出一次（他 2026-12-05
        // 截图：7 集全是「已更新」，每行重复一遍太吵）；混合
        // 状态才逐行标。
        let uniformAired: Bool? = {
            let states = Set(g.eps.map { $0.airDate <= todayKey })
            return states.count == 1 ? states.first : nil
        }()
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 12) {
                CachedAsyncImage(url: g.entry?.poster.flatMap { URL(string: $0) }) { img in
                    img.resizable().scaledToFill()
                } placeholder: {
                    Color(UIColor.label).opacity(0.08)
                }
                .frame(width: 44, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                Text(g.title)
                    .font(.subheadline).bold()
                    .lineLimit(1)
                if g.eps.count > 1 {
                    Text("共\(g.eps.count)集")
                        .font(.caption2).bold()
                        .foregroundColor(Color(UIColor.label).opacity(0.75))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color(UIColor.label).opacity(0.14), in: Capsule())
                }
                if let uniformAired {
                    // 胶囊保留（他 2026-12-05 定的），但不用实心
                    // 亮绿（他说一排实心胶囊「胀眼睛」）：淡色底
                    // ＋同色字
                    Text(uniformAired ? "已更新" : "待更新")
                        .font(.caption2).bold()
                        .foregroundColor(uniformAired ? Color.green : Color.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background((uniformAired ? Color.green : Color.orange).opacity(0.16), in: Capsule())
                }
                Spacer()
            }
            .padding(.vertical, 6)
            ForEach(g.eps) { ep in
                dayEpisodeLine(ep, entry: g.entry, multiSeason: multiSeason,
                               showStatus: uniformAired == nil)
            }
        }
    }

    private func dayEpisodeLine(_ ep: CalEpisode, entry: FollowEntry?, multiSeason: Bool, showStatus: Bool) -> some View {
        let aired = ep.airDate <= todayKey
        let content = HStack(spacing: 8) {
            Text(multiSeason ? "第\(ep.season)季第\(ep.episode)集" : "第\(ep.episode)集")
                .font(.caption).bold()
                .foregroundColor(Color(UIColor.label).opacity(0.85))
            if let name = ep.name, !name.isEmpty {
                Text(name)
                    .font(.caption)
                    .foregroundColor(Color(UIColor.label).opacity(0.55))
                    .lineLimit(1)
            }
            Spacer()
            if showStatus {
                Text(aired ? "已更新" : "待更新")
                    .font(.caption2).bold()
                    .foregroundColor(aired ? Color.green : Color.orange)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background((aired ? Color.green : Color.orange).opacity(0.16), in: Capsule())
            }
            Image(systemName: "chevron.right")
                .font(.caption2).bold()
                .foregroundColor(Color(UIColor.label).opacity(0.35))
        }
        .padding(.leading, 56)
        .padding(.vertical, 3.5)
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

    // MARK: history card

    private var historyCard: some View {
        let month = PlayHistoryStore.thisMonthDailySeconds()
        let today = cal.component(.day, from: Date())
        let maxSec = max(month.values.max() ?? 0, 1)
        let totalSec = month.values.reduce(0, +)
        let monthEntries = history.filter {
            cal.isDate(Date(timeIntervalSince1970: $0.playedAt), equalTo: Date(), toGranularity: .month)
        }
        let movieCount = monthEntries.filter { $0.isMovie }.count
        let epCount = monthEntries.count - movieCount
        let dayEntries: [PlayHistoryEntry] = chartDay.map { d in
            monthEntries.filter { cal.component(.day, from: Date(timeIntervalSince1970: $0.playedAt)) == d }
        } ?? []
        let shownEntries = chartDay != nil ? deduped(dayEntries) : Array(deduped(history).prefix(8))
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("观看历史")
                    .font(.headline)
                Spacer()
                if totalSec >= 60 {
                    Text("本月 \(fmtDuration(totalSec))")
                        .font(.caption)
                        .foregroundColor(Color(UIColor.label).opacity(0.55))
                }
                if !history.isEmpty {
                    Button("清空") { confirmClearHistory = true }
                        .font(.caption)
                        .foregroundColor(Color(UIColor.label).opacity(0.55))
                }
            }
            if !monthEntries.isEmpty {
                Text("本月 \(movieCount) 部电影 · \(epCount) 集剧集")
                    .font(.caption)
                    .foregroundColor(Color(UIColor.label).opacity(0.55))
            }
            if history.isEmpty {
                Text("暂无观看记录")
                    .font(.subheadline)
                    .foregroundColor(Color(UIColor.label).opacity(0.55))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            } else {
                // 本月热力格（他 2026-12-05 说不要柱子）：按真实
                // 星期对齐（第一天前补空位），格子里带日期数字，
                // 颜色深浅 = 那天播放时长；点一天，下面的列表
                // 只列那天的记录，再点同一天恢复
                VStack(spacing: 5) {
                    HStack(spacing: 5) {
                        ForEach(Array(weekdayNames.enumerated()), id: \.offset) { _, w in
                            Text(w)
                                .font(.system(size: 9))
                                .foregroundColor(Color(UIColor.label).opacity(0.45))
                                .frame(maxWidth: .infinity)
                        }
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 5) {
                        ForEach(0..<firstDayOffset, id: \.self) { _ in
                            Color.clear.aspectRatio(1, contentMode: .fit)
                        }
                        ForEach(1...daysInThisMonth, id: \.self) { d in
                            let sec = month[d] ?? 0
                            let future = d > today
                            ZStack {
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(heatColor(sec: sec, maxSec: maxSec, future: future))
                                Text("\(d)")
                                    .font(.system(size: 10, weight: sec > 0 ? .bold : .regular))
                                    .foregroundColor(heatTextColor(sec: sec, maxSec: maxSec, future: future))
                            }
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                if chartDay == d {
                                    RoundedRectangle(cornerRadius: 5)
                                        .stroke(Color.accentColor, lineWidth: 1.6)
                                }
                            }
                            .onTapGesture { chartDay = (chartDay == d) ? nil : d }
                        }
                    }
                }
                if let d = chartDay {
                    HStack(spacing: 8) {
                        Text("\(cal.component(.month, from: Date()))月\(d)日 · 观看 \(fmtDuration(month[d] ?? 0)) · 共\(shownEntries.count)条")
                            .font(.caption).bold()
                            .foregroundColor(Color.accentColor)
                        Spacer()
                        Button("看全部") { chartDay = nil }
                            .font(.caption)
                            .foregroundColor(Color(UIColor.label).opacity(0.55))
                    }
                }
                if shownEntries.isEmpty {
                    Text("这天没有观看记录")
                        .font(.caption)
                        .foregroundColor(Color(UIColor.label).opacity(0.55))
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(shownEntries.enumerated()), id: \.element.id) { idx, e in
                            if idx > 0 { Divider().padding(.leading, 56) }
                            historyRow(e)
                        }
                    }
                }
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 20)
    }

    /// Same item played several times shows once (his
    /// 2026-12-05 call): newest play wins the row, durations
    /// are summed. Display-only — the store keeps every play
    /// so the heat grid still credits each day correctly.
    private func deduped(_ list: [PlayHistoryEntry]) -> [PlayHistoryEntry] {
        var seen = Set<String>()
        var out: [PlayHistoryEntry] = []
        for e in list {
            if seen.contains(e.itemId) {
                if let i = out.firstIndex(where: { $0.itemId == e.itemId }) {
                    out[i].durationSec += e.durationSec
                }
                continue
            }
            seen.insert(e.itemId)
            out.append(e)
        }
        return out
    }

    /// Weekday offset of the 1st of this month (Sunday = 0).
    private var firstDayOffset: Int {
        let comps = cal.dateComponents([.year, .month], from: Date())
        guard let first = cal.date(from: comps) else { return 0 }
        return cal.component(.weekday, from: first) - 1
    }

    private func heatTextColor(sec: Double, maxSec: Double, future: Bool) -> Color {
        if future { return Color(UIColor.label).opacity(0.25) }
        if sec <= 0 { return Color(UIColor.label).opacity(0.4) }
        return sec / maxSec > 0.55 ? .white : Color(UIColor.label)
    }

    private var daysInThisMonth: Int {
        cal.range(of: .day, in: .month, for: Date())?.count ?? 30
    }

    private func heatColor(sec: Double, maxSec: Double, future: Bool) -> Color {
        if future { return Color(UIColor.label).opacity(0.04) }
        if sec <= 0 { return Color(UIColor.label).opacity(0.09) }
        return Color.accentColor.opacity(0.25 + 0.75 * (sec / maxSec))
    }

    private func historyRow(_ e: PlayHistoryEntry) -> some View {
        Button {
            Task {
                if let item = try? await client.fetchItemDetail(id: e.itemId) {
                    historyPlayItem = item
                }
            }
        } label: {
            HStack(spacing: 10) {
                // 左边该集海报（他 2026-12-05 定的）；电影/剧集的
                // 颜色区分收成海报左下角的小徽标，没图时回退到
                // 原来的彩色图标块
                CachedAsyncImage(url: e.poster.flatMap { URL(string: $0) }) { img in
                    img.resizable().scaledToFill()
                } placeholder: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(e.isMovie ? Color.orange : Color.blue)
                        Image(systemName: e.isMovie ? "film" : "tv")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                    }
                }
                .frame(width: 46, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .bottomLeading) {
                    Image(systemName: e.isMovie ? "film" : "tv")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 16, height: 16)
                        .background(e.isMovie ? Color.orange : Color.blue, in: RoundedRectangle(cornerRadius: 4))
                        .padding(3)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.title)
                        .font(.subheadline).bold()
                        .lineLimit(1)
                    if let s = e.subtitle {
                        Text(s)
                            .font(.caption)
                            .foregroundColor(Color(UIColor.label).opacity(0.55))
                            .lineLimit(1)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(historyTimeText(e.playedAt))
                        .font(.caption2)
                        .foregroundColor(Color(UIColor.label).opacity(0.55))
                    if e.durationSec >= 60 {
                        Text(fmtDuration(e.durationSec))
                            .font(.caption2)
                            .foregroundColor(Color(UIColor.label).opacity(0.55))
                    }
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func historyTimeText(_ epoch: Double) -> String {
        let d = Date(timeIntervalSince1970: epoch)
        let f = DateFormatter()
        f.calendar = cal
        f.locale = Locale(identifier: "zh_CN")
        if cal.isDateInToday(d) {
            f.dateFormat = "HH:mm"
            return f.string(from: d)
        }
        if cal.isDateInYesterday(d) {
            f.dateFormat = "HH:mm"
            return "昨天 " + f.string(from: d)
        }
        f.dateFormat = "M/d HH:mm"
        return f.string(from: d)
    }

    private func fmtDuration(_ sec: Double) -> String {
        let m = Int(sec / 60)
        if m < 1 { return "不足1分钟" }
        if m < 60 { return "\(m)分钟" }
        let h = m / 60, r = m % 60
        return r > 0 ? "\(h)小时\(r)分" : "\(h)小时"
    }

    // MARK: data

    private func load() async {
        history = PlayHistoryStore.all()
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
