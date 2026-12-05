import Foundation

// MARK: - 播放历史 (his 2026-12-05 feature)
//
// Every real playback start in PlayerScreen is recorded on
// device (title, episode line, type, poster, time). Shown as a
// card on the 追剧日历 page: a 14-day bar chart plus the recent
// entries, movies and episodes told apart by icon colour.
// Capped at 300 entries; nothing leaves the device.

struct PlayHistoryEntry: Codable, Identifiable {
    var itemId: String
    var kind: String  // "movie" or "episode"
    var title: String
    var subtitle: String?
    var poster: String?
    var playedAt: Double  // epoch seconds
    /// Actual playing time (seconds, pauses excluded), filled
    /// in by PlayerScreen as playback progresses.
    var durationSec: Double = 0

    var id: String { "\(itemId)-\(playedAt)" }
    var isMovie: Bool { kind == "movie" }
}

enum PlayHistoryStore {
    private static let key = "play_history_v1"
    private static let cap = 300

    static func all() -> [PlayHistoryEntry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([PlayHistoryEntry].self, from: data)
        else { return [] }
        return list
    }

    private static func save(_ list: [PlayHistoryEntry]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// Record a playback start. Consecutive starts of the same
    /// item within 60 s (player task restarts, quick re-entry)
    /// collapse into one entry. Main-actor because it reads the
    /// client's base/token and image URL builder.
    @MainActor
    static func record(item: EmbyItem, client: EmbyClient) {
        let now = Date().timeIntervalSince1970
        var list = all()
        if let last = list.first, last.itemId == item.Id, now - last.playedAt < 60 {
            return
        }
        let isEpisode = item.type == "Episode"
        let title: String
        let subtitle: String?
        let poster: String?
        if isEpisode {
            title = item.SeriesName ?? item.Name
            if let s = item.ParentIndexNumber, let e = item.IndexNumber {
                subtitle = "第\(s)季第\(e)集 · \(item.Name)"
            } else {
                subtitle = item.Name
            }
            if let sid = item.SeriesId {
                poster = "\(client.base)/Items/\(sid)/Images/Primary?maxHeight=300&api_key=\(client.token)"
            } else {
                poster = client.imageURL(item)?.absoluteString
            }
        } else {
            title = item.Name
            subtitle = item.ProductionYear.map { "\($0)年" }
            poster = client.imageURL(item)?.absoluteString
        }
        list.insert(PlayHistoryEntry(itemId: item.Id,
                                     kind: isEpisode ? "episode" : "movie",
                                     title: title,
                                     subtitle: subtitle,
                                     poster: poster,
                                     playedAt: now), at: 0)
        if list.count > cap { list = Array(list.prefix(cap)) }
        save(list)
        NotificationCenter.default.post(name: .userDataDidChange, object: nil)
    }

    /// Add watched seconds to the most recent entry for an item
    /// (PlayerScreen flushes its per-item accumulator on episode
    /// change and on exit).
    static func addDuration(itemId: String, seconds: Double) {
        guard seconds > 0 else { return }
        var list = all()
        guard let i = list.firstIndex(where: { $0.itemId == itemId }) else { return }
        list[i].durationSec += seconds
        save(list)
    }

    /// This month's watched seconds per day (day-of-month → sec),
    /// for the history chart.
    static func thisMonthDailySeconds() -> [Int: Double] {
        let cal = Calendar(identifier: .gregorian)
        let now = Date()
        let ym = cal.dateComponents([.year, .month], from: now)
        var out: [Int: Double] = [:]
        for e in all() where e.durationSec > 0 {
            let d = Date(timeIntervalSince1970: e.playedAt)
            let c = cal.dateComponents([.year, .month, .day], from: d)
            if c.year == ym.year, c.month == ym.month, let day = c.day {
                out[day, default: 0] += e.durationSec
            }
        }
        return out
    }

    /// Plays per day for the last `days` days (oldest first).
    static func dailyCounts(days: Int) -> [(day: Date, count: Int)] {
        let cal = Calendar(identifier: .gregorian)
        let today = cal.startOfDay(for: Date())
        var buckets: [Date: Int] = [:]
        for e in all() {
            let d = cal.startOfDay(for: Date(timeIntervalSince1970: e.playedAt))
            buckets[d, default: 0] += 1
        }
        return (0..<days).reversed().map { back in
            let d = cal.date(byAdding: .day, value: -back, to: today) ?? today
            return (day: d, count: buckets[d] ?? 0)
        }
    }
}
