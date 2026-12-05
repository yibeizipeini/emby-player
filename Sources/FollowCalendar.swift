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
    @State private var historyPeriod = 2
    @State private var weekSelDay: Date?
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
        // 日 / 周 / 月三档统计（他 2026-12-05 定的口径）：
        // 当天记当天的观看时间、周记本周的、月记本月的
        let now = Date()
        let periodEntries: [PlayHistoryEntry]
        switch historyPeriod {
        case 0:
            periodEntries = history.filter { cal.isDateInToday(Date(timeIntervalSince1970: $0.playedAt)) }
        case 1:
            periodEntries = history.filter { e in
                currentWeekDates.contains { cal.isDate(Date(timeIntervalSince1970: e.playedAt), inSameDayAs: $0) }
            }
        default:
            periodEntries = history.filter { cal.isDate(Date(timeIntervalSince1970: $0.playedAt), equalTo: now, toGranularity: .month) }
        }
        let periodTotal = periodEntries.reduce(0.0) { $0 + $1.durationSec }
        let periodMovies = periodEntries.filter { $0.isMovie }.count
        let periodName = historyPeriod == 0 ? "今日" : (historyPeriod == 1 ? "本周" : "本月")
        let listSource: [PlayHistoryEntry]
        if historyPeriod == 2, let d = chartDay {
            listSource = periodEntries.filter { cal.component(.day, from: Date(timeIntervalSince1970: $0.playedAt)) == d }
        } else if historyPeriod == 1, let sel = weekSelDay {
            listSource = periodEntries.filter { cal.isDate(Date(timeIntervalSince1970: $0.playedAt), inSameDayAs: sel) }
        } else {
            listSource = periodEntries
        }
        let shownEntries = historyPeriod == 2 && chartDay == nil
            ? Array(deduped(listSource).prefix(8))
            : deduped(listSource)
        let month = PlayHistoryStore.thisMonthDailySeconds()
        let todayD = cal.component(.day, from: now)
        let monthMax = max(month.values.max() ?? 0, 1)
        let weekDaily = currentWeekDates.map { dailySeconds(on: $0) }
        let weekMax = max(weekDaily.max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("观看历史")
                    .font(.headline)
                Spacer()
                if periodTotal >= 60 {
                    Text("\(periodName) \(fmtDuration(periodTotal))")
                        .font(.caption)
                        .foregroundColor(Color(UIColor.label).opacity(0.55))
                }
                if !history.isEmpty {
                    Button("清空") { confirmClearHistory = true }
                        .font(.caption)
                        .foregroundColor(Color(UIColor.label).opacity(0.55))
                }
            }
            Picker("", selection: $historyPeriod) {
                Text("日").tag(0)
                Text("周").tag(1)
                Text("月").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if !periodEntries.isEmpty {
                Text("\(periodName) \(periodMovies) 部电影 · \(periodEntries.count - periodMovies) 集剧集")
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
                if historyPeriod == 1 {
                    // 本周七天格：深浅 = 那天观看时长，点一天只列那天
                    VStack(spacing: 5) {
                        HStack(spacing: 5) {
                            ForEach(Array(weekdayNames.enumerated()), id: \.offset) { _, w in
                                Text(w)
                                    .font(.system(size: 9))
                                    .foregroundColor(Color(UIColor.label).opacity(0.45))
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        HStack(spacing: 5) {
                            ForEach(Array(currentWeekDates.enumerated()), id: \.offset) { idx, date in
                                let sec = weekDaily[idx]
                                let future = date > now
                                ZStack {
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(heatColor(sec: sec, maxSec: weekMax, future: future))
                                    Text("\(cal.component(.day, from: date))")
                                        .font(.system(size: 10, weight: sec > 0 ? .bold : .regular))
                                        .foregroundColor(heatTextColor(sec: sec, maxSec: weekMax, future: future))
                                }
                                .aspectRatio(1, contentMode: .fit)
                                .overlay {
                                    if let sel = weekSelDay, cal.isDate(sel, inSameDayAs: date) {
                                        RoundedRectangle(cornerRadius: 5)
                                            .stroke(Color.accentColor, lineWidth: 1.6)
                                    }
                                }
                                .onTapGesture {
                                    if let sel = weekSelDay, cal.isDate(sel, inSameDayAs: date) {
                                        weekSelDay = nil
                                    } else {
                                        weekSelDay = date
                                    }
                                }
                            }
                        }
                    }
                    if let sel = weekSelDay {
                        HStack(spacing: 8) {
                            Text("\(cal.component(.month, from: sel))月\(cal.component(.day, from: sel))日 · 观看 \(fmtDuration(dailySeconds(on: sel))) · 共\(shownEntries.count)条")
                                .font(.caption).bold()
                                .foregroundColor(Color.accentColor)
                            Spacer()
                            Button("看全部") { weekSelDay = nil }
                                .font(.caption)
                                .foregroundColor(Color(UIColor.label).opacity(0.55))
                        }
                    }
                }
                if historyPeriod == 2 {
                    // 本月热力格（他说不要柱子）：按真实星期对齐、
                    // 格内带日期数字，点一天只列那天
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
                                let future = d > todayD
                                ZStack {
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(heatColor(sec: sec, maxSec: monthMax, future: future))
                                    Text("\(d)")
                                        .font(.system(size: 10, weight: sec > 0 ? .bold : .regular))
                                        .foregroundColor(heatTextColor(sec: sec, maxSec: monthMax, future: future))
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
                            Text("\(cal.component(.month, from: now))月\(d)日 · 观看 \(fmtDuration(month[d] ?? 0)) · 共\(shownEntries.count)条")
                                .font(.caption).bold()
                                .foregroundColor(Color.accentColor)
                            Spacer()
                            Button("看全部") { chartDay = nil }
                                .font(.caption)
                                .foregroundColor(Color(UIColor.label).opacity(0.55))
                        }
                    }
                }
                if shownEntries.isEmpty {
                    Text((chartDay != nil || weekSelDay != nil) ? "这天没有观看记录" : "\(periodName)没有观看记录")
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
        .onChange(of: historyPeriod) { _, _ in
            chartDay = nil
            weekSelDay = nil
        }
    }

    /// This week's dates, Sunday first (matches the calendar strip).
    private var currentWeekDates: [Date] {
        let now = Date()
        let wd = cal.component(.weekday, from: now)
        guard let sunday = cal.date(byAdding: .day, value: -(wd - 1), to: cal.startOfDay(for: now)) else { return [] }
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: sunday) }
    }

    private func dailySeconds(on date: Date) -> Double {
        history.filter { cal.isDate(Date(timeIntervalSince1970: $0.playedAt), inSameDayAs: date) }
            .reduce(0) { $0 + $1.durationSec }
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

    private func durationText(_ sec: Double) -> String {
        if sec < 60 { return "\(Int(sec.rounded()))秒" }
        return fmtDuration(sec)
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
                // 左边该集海报（他 2026-12-05 定的）；角标他点选
                // 去掉（「海报去掉」那条是他回复错了，不管）；
                // 没图时回退到彩色图标块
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
                    // 右边主位给统计出来的观看时长（他 2026-12-05
                    // 定的），播放时刻退成下面的小字；短于 1 分钟
                    // 的按秒显示，不再藏掉
                    if e.durationSec >= 1 {
                        Text(durationText(e.durationSec))
                            .font(.subheadline).bold()
                            .foregroundColor(Color(UIColor.label).opacity(0.85))
                    }
                    Text(historyTimeText(e.playedAt))
                        .font(.caption2)
                        .foregroundColor(Color(UIColor.label).opacity(0.55))
                    // 电影/剧集分类放时间这列（他 2026-12-05 定的）
                    Text(e.isMovie ? "电影" : "剧集")
                        .font(.caption2).bold()
                        .foregroundColor(Color(UIColor.label).opacity(0.7))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(UIColor.label).opacity(0.13), in: Capsule())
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
