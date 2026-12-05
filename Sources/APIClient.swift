import Foundation

struct AuthResult: Decodable {
    let AccessToken: String
    let User: EmbyUser
}

struct EmbyUser: Decodable {
    let Id: String
    let Name: String
}

struct ItemsResult: Decodable {
    let Items: [EmbyItem]
    let TotalRecordCount: Int?
}

struct EmbyPerson: Decodable, Identifiable, Hashable {
    let Id: String?
    let Name: String?
    let Role: String?
    let type: String?
    let PrimaryImageTag: String?
    /// Absolute photo URL when this entry came from TMDB instead of the server.
    var remoteImageURL: String? = nil
    /// TMDB person id when this entry came from TMDB credits; the person
    /// page pulls its detail + filmography from TMDB by this id.
    var tmdbId: Int? = nil

    var id: String { Id ?? Name ?? "" }

    enum CodingKeys: String, CodingKey {
        case Id, Name, Role, PrimaryImageTag
        case type = "Type"
    }

    init(id: String?, name: String?, role: String?, type: String?, primaryImageTag: String?) {
        Id = id
        Name = name
        Role = role
        self.type = type
        PrimaryImageTag = primaryImageTag
    }
}

struct EmbyItem: Decodable, Identifiable, Hashable {
    let Id: String
    let Name: String
    let type: String

    var id: String { Id }

    enum CodingKeys: String, CodingKey {
        case Id, Name, Overview, RunTimeTicks, SeriesName, SeasonName, SeriesId
        case IndexNumber, ParentIndexNumber, ProductionYear, ImageTags, UserData
        case People, Genres, CommunityRating, DateCreated, BackdropImageTags
        case PremiereDate, ProductionLocations, CriticRating
        case RemoteTrailers
        case CollectionType
        case MediaSources
        case Width, Height
        case type = "Type"
    }
    let Overview: String?
    let RunTimeTicks: Int64?
    let SeriesName: String?
    let SeasonName: String?
    let SeriesId: String?
    let IndexNumber: Int?
    let ParentIndexNumber: Int?
    let ProductionYear: Int?
    let ImageTags: [String: String]?
    // var (not let): the mark menu patches the local copy first so
    // the UI reacts instantly, then syncs (see ItemUserDataMenu).
    var UserData: ItemUserData?
    let People: [EmbyPerson]?
    let Genres: [String]?
    let CollectionType: String?
    let CommunityRating: Double?
    let CriticRating: Double?
    let PremiereDate: String?
    let ProductionLocations: [String]?
    let DateCreated: String?
    let BackdropImageTags: [String]?
    let Width: Int?
    let Height: Int?
    let MediaSources: [EmbyMediaSource]?
    let RemoteTrailers: [RemoteTrailer]?

    struct RemoteTrailer: Decodable, Hashable {
        let Name: String?
        let Url: String?
    }

    struct ItemUserData: Decodable, Hashable {
        var PlaybackPositionTicks: Int64?
        var Played: Bool?
        var PlayedPercentage: Double?
        let IsFavorite: Bool?
        let PlayCount: Int?
        let LastPlayedDate: String?
    }

    /// 续播位置。磊哥 2026-12-03 22:13 的一句话定死：已观看
    /// 状态就一定没播放进度——服务器偶尔会同时存着已看标记和
    /// 残留进度（《Doctor X》第 8 集 Played=true 又挂 35%），
    /// App 一律以已观看为准、进度按 0 算，各处显示与续播都
    /// 走这个口径，不再两边打架。
    var resumeTicks: Int64 {
        if UserData?.Played == true { return 0 }
        return UserData?.PlaybackPositionTicks ?? 0
    }
}

struct EmbyMediaStream: Decodable, Hashable {
    let Codec: String?
    let Width: Int?
    let Height: Int?
    let Channels: Int?
    let Language: String?
    let DisplayTitle: String?
    let BitRate: Int?
    let AverageFrameRate: Double?
    let RealFrameRate: Double?
    let Profile: String?
    let Level: Double?
    let AspectRatio: String?
    let VideoRange: String?
    let VideoRangeType: String?
    let ColorSpace: String?
    let ColorTransfer: String?
    let ColorPrimaries: String?
    let BitDepth: Int?
    let SampleRate: Int?
    let IsDefault: Bool?
    let IsForced: Bool?
    let IsExternal: Bool?
    let type: String?

    enum CodingKeys: String, CodingKey {
        case Codec, Width, Height, Channels, Language, DisplayTitle
        case BitRate, AverageFrameRate, RealFrameRate, Profile, Level
        case AspectRatio, VideoRange, VideoRangeType, ColorSpace, ColorTransfer, ColorPrimaries
        case BitDepth, SampleRate, IsDefault, IsForced, IsExternal
        case type = "Type"
    }
}

struct EmbyMediaSource: Decodable, Hashable {
    let Id: String?
    let Name: String?
    let Size: Int64?
    let Container: String?
    let Bitrate: Int?
    let Path: String?
    let RunTimeTicks: Int64?
    let MediaStreams: [EmbyMediaStream]?
}

/// One saved Emby server login, kept so the resource tab can hold
/// several servers and switch between them without a password.
struct SavedServer: Codable, Identifiable, Equatable {
    var id: String
    var server: String
    var base: String
    var username: String
    var userId: String
    var token: String
    /// Per-server note (his fix, 2026-12-03): each saved server
    /// carries its OWN note; the old single global note made a
    /// newly added server appear to inherit the active one's note.
    var note: String = ""
    /// The login password, stored per entry at HIS explicit word
    /// (2026-12-03 「不怕」): he wants the edit page pre-filled and
    /// re-login to just work, and accepts it living on-device.
    var password: String = ""

    private enum CodingKeys: String, CodingKey {
        case id, server, base, username, userId, token, note, password
    }

    init(id: String, server: String, base: String, username: String, userId: String, token: String, note: String = "", password: String = "") {
        self.id = id
        self.server = server
        self.base = base
        self.username = username
        self.userId = userId
        self.token = token
        self.note = note
        self.password = password
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        server = try c.decode(String.self, forKey: .server)
        base = try c.decode(String.self, forKey: .base)
        username = try c.decode(String.self, forKey: .username)
        userId = try c.decode(String.self, forKey: .userId)
        token = try c.decode(String.self, forKey: .token)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
    }
}

/// 预解析缓存（磊哥 2026-12-04 选的起播小优化）：详情页预热时
/// 把 /d/ 链 302 跳转后的最终 CDN 地址存下来，点播时直接给
/// 播放器，省一次跳转往返。按源链做键，10 分钟过期（签名链
/// 活不久）；缓存的地址失效时播放器有两级回退（源链→转发），
/// 不会因为用了缓存就播不了。
nonisolated enum ResolvedStreamCache {
    private static let lock = NSLock()
    private static var entries: [String: (url: URL, at: Date)] = [:]

    static func store(source: URL, final: URL) {
        lock.lock(); defer { lock.unlock() }
        entries[source.absoluteString] = (final, Date())
    }

    static func fetch(source: URL) -> URL? {
        lock.lock(); defer { lock.unlock() }
        guard let e = entries[source.absoluteString] else { return nil }
        if Date().timeIntervalSince(e.at) > 600 {
            entries[source.absoluteString] = nil
            return nil
        }
        return e.url
    }

    static func invalidate(source: URL) {
        lock.lock(); defer { lock.unlock() }
        entries[source.absoluteString] = nil
    }
}

/// On-device copy of playback positions (his ask 2026-12-04
/// 23:30, after a flaky-network night lost a session's
/// progress server-side: the 23:20 Playing report took a 400
/// and the 23:24 session's reports never landed at all).
/// The player writes its position here on every progress tick
/// and on stop — INDEPENDENT of whether the server report
/// succeeds — and the fetch paths patch any item whose server
/// position is BEHIND the local one, so a lost report costs
/// nothing: display, resume rows and the next start position
/// all use the furthest position this phone has actually
/// reached. Rules: never patch a Played item (已观看⇒没进度),
/// never move a position backwards, and intentional wipes
/// (mark played / clear progress / remove from resume) clear
/// the local entry too, so nothing resurrects.
nonisolated enum LocalProgressStore {
    private static let key = "local_progress_v1"
    private static let lock = NSLock()
    /// In-memory mirror of the persisted dictionary: list
    /// fetches patch dozens of items per call, and re-reading
    /// UserDefaults for every row would be wasteful. Every
    /// mutation goes through save/clear, which keep the mirror
    /// and the persisted copy in sync under the same lock.
    private static var cache: [String: [Int64]]?

    private static func loadLocked() -> [String: [Int64]] {
        if let cache { return cache }
        let loaded = (UserDefaults.standard.dictionary(forKey: key) as? [String: [Int64]]) ?? [:]
        cache = loaded
        return loaded
    }

    private static func storeKey(base: String, userId: String, itemId: String) -> String {
        "\(base)|\(userId)|\(itemId)"
    }

    static func save(base: String, userId: String, itemId: String, ticks: Int64) {
        guard ticks > 0, !base.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var all = loadLocked()
        all[storeKey(base: base, userId: userId, itemId: itemId)] =
            [ticks, Int64(Date().timeIntervalSince1970 * 1000)]
        // Keep the store bounded: newest 300 entries win.
        if all.count > 300 {
            let sorted = all.sorted { ($0.value.last ?? 0) > ($1.value.last ?? 0) }
            all = Dictionary(uniqueKeysWithValues: sorted.prefix(300).map { ($0.key, $0.value) })
        }
        cache = all
        UserDefaults.standard.set(all, forKey: key)
    }

    static func ticks(base: String, userId: String, itemId: String) -> Int64? {
        lock.lock(); defer { lock.unlock() }
        return loadLocked()[storeKey(base: base, userId: userId, itemId: itemId)]?.first
    }

    static func clear(base: String, userId: String, itemId: String) {
        lock.lock(); defer { lock.unlock() }
        var all = loadLocked()
        all[storeKey(base: base, userId: userId, itemId: itemId)] = nil
        cache = all
        UserDefaults.standard.set(all, forKey: key)
    }
}

@MainActor
final class EmbyClient: ObservableObject {
    @Published var server: String = UserDefaults.standard.string(forKey: "emby_server") ?? ""
    @Published var token: String = UserDefaults.standard.string(forKey: "emby_token") ?? ""
    @Published var userId: String = UserDefaults.standard.string(forKey: "emby_userid") ?? ""
    @Published var username: String = UserDefaults.standard.string(forKey: "emby_username") ?? ""

    /// API base actually in use (server + optional "/emby"), decided at login.
    private(set) var base: String = UserDefaults.standard.string(forKey: "emby_base") ?? ""

    @Published var savedServers: [SavedServer] = []

    init() {
        var list = Self.loadServerList()
        if list.isEmpty, isLoggedIn {
            list = [SavedServer(id: base + "|" + userId, server: server, base: base,
                                username: username, userId: userId, token: token)]
            Self.storeServerList(list)
        }
        // Migrate the old single global note onto the active entry,
        // then drop the global key so it stops leaking onto others.
        let legacyNote = UserDefaults.standard.string(forKey: "emby_note") ?? ""
        if !legacyNote.isEmpty {
            let activeId = base + "|" + userId
            if let i = list.firstIndex(where: { $0.id == activeId }), list[i].note.isEmpty {
                list[i].note = legacyNote
                Self.storeServerList(list)
            }
            UserDefaults.standard.removeObject(forKey: "emby_note")
        }
        savedServers = list
    }

    /// Set one saved entry's own note, in place.
    func setNote(_ note: String, forId id: String) {
        var list = savedServers
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        list[i].note = note
        savedServers = list
        Self.storeServerList(list)
    }

    private static func loadServerList() -> [SavedServer] {
        guard let data = UserDefaults.standard.data(forKey: "emby_servers"),
              let list = try? JSONDecoder().decode([SavedServer].self, from: data) else { return [] }
        return list
    }

    private static func storeServerList(_ list: [SavedServer]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: "emby_servers")
        }
    }

    private func upsertCurrentServer(password newPassword: String? = nil) {
        var list = savedServers
        let existing = list.first(where: { $0.id == base + "|" + userId })
        let entry = SavedServer(id: base + "|" + userId, server: server, base: base,
                                username: username, userId: userId, token: token,
                                note: existing?.note ?? "",
                                password: newPassword ?? existing?.password ?? "")
        if let i = list.firstIndex(where: { $0.id == entry.id }) {
            list[i] = entry
        } else {
            list.append(entry)
        }
        savedServers = list
        Self.storeServerList(list)
    }

    var activeServerId: String { base + "|" + userId }

    func switchServer(_ s: SavedServer) {
        server = s.server
        base = s.base
        token = s.token
        userId = s.userId
        username = s.username
        let d = UserDefaults.standard
        d.set(s.server, forKey: "emby_server")
        d.set(s.base, forKey: "emby_base")
        d.set(s.token, forKey: "emby_token")
        d.set(s.userId, forKey: "emby_userid")
        d.set(s.username, forKey: "emby_username")
    }

    func removeServer(_ s: SavedServer) {
        let wasActive = s.id == activeServerId
        let list = savedServers.filter { $0.id != s.id }
        savedServers = list
        Self.storeServerList(list)
        if wasActive {
            if let next = list.first {
                switchServer(next)
            } else {
                logout()
            }
        }
    }

    var isLoggedIn: Bool { !token.isEmpty && !base.isEmpty }
    let deviceId = "xiaolei-iphone-embyplayer"

    private func authHeaderValue() -> String {
        "MediaBrowser Client=\"EmbyPlayer\", Device=\"iPhone\", DeviceId=\"\(deviceId)\", Version=\"1.0.0\""
    }

    private func makeRequest(path: String, method: String = "GET", body: Data? = nil) -> URLRequest {
        var req = URLRequest(url: URL(string: base + path)!)
        req.httpMethod = method
        req.setValue(authHeaderValue(), forHTTPHeaderField: "X-Emby-Authorization")
        if !token.isEmpty {
            req.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        }
        if body != nil {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        return req
    }

    // MARK: - Login

    func login(server rawServer: String, username: String, password: String) async throws {
        var srv = rawServer.trimmingCharacters(in: .whitespacesAndNewlines)
        while srv.hasSuffix("/") { srv.removeLast() }
        if !srv.hasPrefix("http://") && !srv.hasPrefix("https://") {
            srv = "http://" + srv
        }
        let candidates = [srv + "/emby", srv]
        var lastError: Error?
        for cand in candidates {
            do {
                let result = try await authenticate(base: cand, username: username, password: password)
                self.server = srv
                self.base = cand
                self.token = result.AccessToken
                self.userId = result.User.Id
                self.username = result.User.Name
                let d = UserDefaults.standard
                d.set(srv, forKey: "emby_server")
                d.set(cand, forKey: "emby_base")
                d.set(result.AccessToken, forKey: "emby_token")
                d.set(result.User.Id, forKey: "emby_userid")
                d.set(result.User.Name, forKey: "emby_username")
                upsertCurrentServer(password: password)
                return
            } catch {
                lastError = error
            }
        }
        throw lastError ?? NSError(domain: "EmbyPlayer", code: -1,
                                   userInfo: [NSLocalizedDescriptionKey: "登录失败"])
    }

    /// Connectivity test for a typed address: hit the public
    /// system-info endpoint (no login needed) on both base shapes
    /// and report the round-trip time of the first that answers.
    func testConnection(server rawServer: String) async throws -> Int {
        let srv = normalizedServer(rawServer)
        var lastError: Error?
        for cand in [srv + "/emby", srv] {
            do {
                var req = URLRequest(url: URL(string: cand + "/System/Info/Public")!)
                req.timeoutInterval = 8
                let start = Date()
                let (_, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                    throw NSError(domain: "EmbyPlayer", code: (resp as? HTTPURLResponse)?.statusCode ?? -1,
                                  userInfo: [NSLocalizedDescriptionKey: "服务器没响应"])
                }
                return Int(Date().timeIntervalSince(start) * 1000)
            } catch {
                lastError = error
            }
        }
        throw lastError ?? NSError(domain: "EmbyPlayer", code: -1,
                                   userInfo: [NSLocalizedDescriptionKey: "连不上"])
    }

    /// Normalize a user-typed server address the same way login does.
    private func normalizedServer(_ rawServer: String) -> String {
        var srv = rawServer.trimmingCharacters(in: .whitespacesAndNewlines)
        while srv.hasSuffix("/") { srv.removeLast() }
        if !srv.hasPrefix("http://") && !srv.hasPrefix("https://") {
            srv = "http://" + srv
        }
        return srv
    }

    /// Edit a saved server's address / username WITHOUT a password
    /// (the user's demand, 2026-12-03): keep that entry's token,
    /// first prove it still works at the new address, then commit.
    /// Works for any saved entry, active or not. If the token is
    /// rejected there, throw so the UI can ask for the password
    /// instead of silently breaking the login.
    func updateServerEntry(_ entry: SavedServer, server rawServer: String, username newUsername: String) async throws {
        let srv = normalizedServer(rawServer)
        // Preserve the entry's base shape (with or without "/emby").
        let newBase = entry.base.hasSuffix("/emby") ? srv + "/emby" : srv
        // NOT /Users/Me: his self-hosted Emby 4.10.2.0 500s on it
        // (server-side FormatException parsing "Me" as a Guid —
        // Emby log 2026-12-03 17:47, the app then misleadingly
        // reported 登录已失效 while the password login worked).
        // The real user id is a Guid and validates the same token.
        var req = URLRequest(url: URL(string: newBase + "/Users/\(entry.userId)")!)
        req.setValue(authHeaderValue(), forHTTPHeaderField: "X-Emby-Authorization")
        req.setValue(entry.token, forHTTPHeaderField: "X-Emby-Token")
        let (_, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw NSError(domain: "EmbyPlayer", code: (resp as? HTTPURLResponse)?.statusCode ?? -1,
                          userInfo: [NSLocalizedDescriptionKey: "登录已失效"])
        }
        let updated = SavedServer(id: newBase + "|" + entry.userId, server: srv, base: newBase,
                                  username: newUsername, userId: entry.userId, token: entry.token, note: entry.note, password: entry.password)
        replaceServerEntry(entry, with: updated)
    }

    /// Re-login one saved entry with a password and replace it in
    /// place (position kept); switches to it only if it was active.
    func reloginServerEntry(_ entry: SavedServer, server rawServer: String, username: String, password: String) async throws {
        let srv = normalizedServer(rawServer)
        var lastError: Error?
        for cand in [srv + "/emby", srv] {
            do {
                let result = try await authenticate(base: cand, username: username, password: password)
                let updated = SavedServer(id: cand + "|" + result.User.Id, server: srv, base: cand,
                                          username: result.User.Name, userId: result.User.Id, token: result.AccessToken, note: entry.note, password: password)
                replaceServerEntry(entry, with: updated)
                return
            } catch {
                lastError = error
            }
        }
        throw lastError ?? NSError(domain: "EmbyPlayer", code: -1,
                                   userInfo: [NSLocalizedDescriptionKey: "登录失败"])
    }

    private func replaceServerEntry(_ old: SavedServer, with updated: SavedServer) {
        let wasActive = old.id == activeServerId
        var list = savedServers
        if let i = list.firstIndex(where: { $0.id == old.id }) {
            list[i] = updated
        } else {
            list.append(updated)
        }
        savedServers = list
        Self.storeServerList(list)
        if wasActive {
            switchServer(updated)
        }
    }

    private func authenticate(base: String, username: String, password: String) async throws -> AuthResult {
        var req = URLRequest(url: URL(string: base + "/Users/AuthenticateByName")!)
        req.httpMethod = "POST"
        req.setValue(authHeaderValue(), forHTTPHeaderField: "X-Emby-Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["Username": username, "Pw": password])
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw NSError(domain: "EmbyPlayer", code: (resp as? HTTPURLResponse)?.statusCode ?? -1,
                          userInfo: [NSLocalizedDescriptionKey: "服务器拒绝登录（账号或密码不对，或地址不对）"])
        }
        return try JSONDecoder().decode(AuthResult.self, from: data)
    }

    func logout() {
        token = ""
        userId = ""
        base = ""
        let d = UserDefaults.standard
        d.removeObject(forKey: "emby_token")
        d.removeObject(forKey: "emby_userid")
        d.removeObject(forKey: "emby_base")
    }

    // MARK: - Library counts

    struct ItemCounts: Decodable {
        let MovieCount: Int?
        let SeriesCount: Int?
        let EpisodeCount: Int?
    }

    func fetchItemCounts() async throws -> ItemCounts {
        // /Items/Counts comes back empty/zero on some (shared) servers, so
        // count through the same Items API the library browsing uses:
        // Limit=1 returns TotalRecordCount for each type. Each type
        // is counted independently - one failing type must not blank the
        // whole card (v2.22 did exactly that and showed only "-"). When
        // all three fail, the first error propagates so the card can
        // show the reason instead of a bare "-".
        var firstError: Error?
        func attempt(_ type: String) async -> Int? {
            do { return try await totalCount(includeItemTypes: type) }
            catch { if firstError == nil { firstError = error }; return nil }
        }
        let m = await attempt("Movie")
        let s = await attempt("Series")
        let e = await attempt("Episode")
        if m == nil && s == nil && e == nil, let firstError { throw firstError }
        return ItemCounts(MovieCount: m, SeriesCount: s, EpisodeCount: e)
    }

    private struct TotalCountResponse: Decodable {
        let TotalRecordCount: Int?
    }

    private func totalCount(includeItemTypes: String) async throws -> Int? {
        // Limit=1, not 0: some servers reject Limit=0 with HTTP 400
        // ("pagination parameter invalid" - seen live on his server);
        // TotalRecordCount is returned either way.
        let req = makeRequest(path: "/Users/\(userId)/Items?IncludeItemTypes=\(includeItemTypes)&Recursive=true&StartIndex=0&Limit=1")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            let body = String(data: data.prefix(160), encoding: .utf8) ?? ""
            throw NSError(domain: "EmbyPlayer", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "统计接口 HTTP \(http.statusCode) \(body)"])
        }
        return try JSONDecoder().decode(TotalCountResponse.self, from: data).TotalRecordCount
    }

    /// Trailers stored on the server next to the feature; they play with
    /// the same stream machinery as the feature itself.
    func fetchLocalTrailers(itemId: String) async throws -> [EmbyItem] {
        let req = makeRequest(path: "/Users/\(userId)/Items/\(itemId)/LocalTrailers")
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode([EmbyItem].self, from: data)
    }

    // MARK: - Favorite

    func setFavorite(itemId: String, favorite: Bool) async throws {
        let req = makeRequest(path: "/Users/\(userId)/FavoriteItems/\(itemId)", method: favorite ? "POST" : "DELETE")
        let (_, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "EmbyPlayer", code: (resp as? HTTPURLResponse)?.statusCode ?? -1,
                          userInfo: [NSLocalizedDescriptionKey: "收藏操作失败"])
        }
    }

    func setPlayed(itemId: String, played: Bool) async throws {
        let req = makeRequest(path: "/Users/\(userId)/PlayedItems/\(itemId)", method: played ? "POST" : "DELETE")
        let (_, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "EmbyPlayer", code: (resp as? HTTPURLResponse)?.statusCode ?? -1,
                          userInfo: [NSLocalizedDescriptionKey: "已看完标记失败"])
        }
        // Marking played is an intentional wipe: the local
        // progress copy must not resurrect the position.
        if played { clearLocalProgress(itemId: itemId) }
    }

    /// Drop an item out of Continue Watching WITHOUT marking it
    /// played. Three paths in order, each VERIFIED before the
    /// next is tried (his drivemby server ACKs writes with 2xx
    /// that do not stick — a partial user-data body first, then
    /// even the full round-trip version in v2.70; his report
    /// 2026-12-02 21:41: still not leaving the list):
    /// 1. Emby's dedicated HideFromResume endpoint, verified
    ///    against a fresh Resume list read.
    /// 2. Zero the position via the user-data update endpoint,
    ///    round-tripping the item's current user data; verified
    ///    by re-reading the position.
    /// 3. Played/unplayed toggle: marking played zeroes the
    ///    position server-side; unmarking restores only the flag.
    /// Every step is PLogged, and total failure is a PLog.error,
    /// so the auto-uploaded log shows which path his server
    /// actually honors.
    func clearResume(itemId: String) async throws {
        // Path 1: the dedicated endpoint Emby's own web client
        // uses for this exact action. Servers without it answer
        // 404 and we fall through.
        let hideReq = makeRequest(path: "/Users/\(userId)/Items/\(itemId)/HideFromResume", method: "POST")
        if let (_, resp) = try? await URLSession.shared.data(for: hideReq) {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            if (200..<300).contains(code) {
                let stillListed = (try? await fetchResume(limit: 50))?.contains { $0.Id == itemId } ?? false
                PLog.add(.player, "clearResume hideFromResume http=\(code) stillListed=\(stillListed)")
                if !stillListed { clearLocalProgress(itemId: itemId); return }
            } else {
                PLog.add(.player, "clearResume hideFromResume http=\(code)")
            }
        }
        // Path 2: zero the position through the user-data update
        // endpoint, round-tripping the item's current user data
        // (a partial body came back 2xx but did not stick).
        let ud = (try? await fetchItemDetail(id: itemId))?.UserData
        var payload: [String: Any] = [
            "Played": false,
            "PlaybackPositionTicks": 0,
            "PlayedPercentage": 0,
        ]
        if let fav = ud?.IsFavorite { payload["IsFavorite"] = fav }
        if let pc = ud?.PlayCount { payload["PlayCount"] = pc }
        if let lpd = ud?.LastPlayedDate { payload["LastPlayedDate"] = lpd }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let req = makeRequest(path: "/Users/\(userId)/Items/\(itemId)/UserData", method: "POST", body: body)
        let (_, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            PLog.error(.player, "clearResume \(itemId) failed http=\(code)")
            throw NSError(domain: "EmbyPlayer", code: code,
                          userInfo: [NSLocalizedDescriptionKey: "移出继续观看失败"])
        }
        PLog.add(.player, "clearResume \(itemId) userdata ok http=\(code)")
        if await resumePosition(itemId: itemId) == 0 { clearLocalProgress(itemId: itemId); return }
        // Path 3 (his server kept the position through both writes
        // above — the verify line in the log proves it): marking
        // played zeroes the position server-side, and unmarking
        // restores the flag without restoring the position.
        PLog.add(.player, "clearResume \(itemId) position survived userdata write, trying played-toggle")
        try? await setPlayed(itemId: itemId, played: true)
        try? await setPlayed(itemId: itemId, played: false)
        if await resumePosition(itemId: itemId) == 0 {
            PLog.add(.player, "clearResume \(itemId) played-toggle cleared it")
            clearLocalProgress(itemId: itemId)
            return
        }
        PLog.error(.player, "clearResume \(itemId) STILL has position after all paths")
        throw NSError(domain: "EmbyPlayer", code: -2,
                      userInfo: [NSLocalizedDescriptionKey: "移出继续观看失败"])
    }

    /// The resume position the server currently holds for an
    /// item, re-read fresh (clearResume's verification step).
    private func resumePosition(itemId: String) async -> Int64 {
        let ticks = (try? await fetchItemDetail(id: itemId, patchLocal: false))?.UserData?.PlaybackPositionTicks ?? 0
        PLog.add(.player, "clearResume verify \(itemId) positionTicks=\(ticks)")
        return ticks
    }

    /// 清除播放进度（详情页剧集长按菜单，他 2026-12-03 21:11
    /// 定的）：只把这一集的播放位置清零，其余用户数据（已看
    /// 标记、收藏、播放次数）原样保留；不走 HideFromResume、
    /// 不标已看。进度归零后这一集自然退出继续观看。
    func clearProgress(itemId: String) async throws {
        let ud = (try? await fetchItemDetail(id: itemId))?.UserData
        var payload: [String: Any] = [
            "Played": ud?.Played ?? false,
            "PlaybackPositionTicks": 0,
            "PlayedPercentage": 0,
        ]
        if let fav = ud?.IsFavorite { payload["IsFavorite"] = fav }
        if let pc = ud?.PlayCount { payload["PlayCount"] = pc }
        if let lpd = ud?.LastPlayedDate { payload["LastPlayedDate"] = lpd }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let req = makeRequest(path: "/Users/\(userId)/Items/\(itemId)/UserData", method: "POST", body: body)
        let (_, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            PLog.error(.player, "clearProgress \(itemId) failed http=\(code)")
            throw NSError(domain: "EmbyPlayer", code: code,
                          userInfo: [NSLocalizedDescriptionKey: "清除播放进度失败"])
        }
        PLog.add(.player, "clearProgress \(itemId) ok http=\(code)")
        clearLocalProgress(itemId: itemId)
    }

    // MARK: - Library

    func fetchViews() async throws -> [EmbyItem] {
        let req = makeRequest(path: "/Users/\(userId)/Views")
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(ItemsResult.self, from: data).Items
    }

    func fetchItems(parentId: String, types: String, recursive: Bool = false, search: String? = nil) async throws -> [EmbyItem] {
        var path = "/Users/\(userId)/Items?ParentId=\(parentId)&IncludeItemTypes=\(types)&Recursive=\(recursive)&Fields=Overview&SortBy=SortName&SortOrder=Ascending&EnableUserData=true"
        if recursive {
            path = "/Users/\(userId)/Items?Recursive=true&IncludeItemTypes=\(types)&Fields=Overview&SortBy=SortName&SortOrder=Ascending&EnableUserData=true"
        }
        if let s = search, !s.isEmpty {
            let enc = s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
            path += "&SearchTerm=\(enc)"
        }
        let req = makeRequest(path: path)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(ItemsResult.self, from: data).Items
            .map { applyLocalProgress($0) }
    }

    /// 演员资料（他 2026-11-30 要求点演员头像看资料）：按名字取
    /// 服务器里的人物条目，Overview 是简介，PremiereDate 是出生日期
    func fetchPersonInfo(name: String) async -> EmbyItem? {
        let enc = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        let req = makeRequest(path: "/Persons/\(enc)")
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        return try? JSONDecoder().decode(EmbyItem.self, from: data)
    }

    /// 演员参演作品：按 PersonIds 全库检索，只取电影与剧集，
    /// 按首播日期倒序（新的在前）
    func fetchPersonWorks(personId: String) async -> [EmbyItem] {
        let path = "/Users/\(userId)/Items?PersonIds=\(personId)&Recursive=true&IncludeItemTypes=Movie,Series&Fields=Overview&SortBy=PremiereDate&SortOrder=Descending&EnableUserData=true&Limit=100"
        let req = makeRequest(path: path)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let result = try? JSONDecoder().decode(ItemsResult.self, from: data) else { return [] }
        return result.Items
    }

    /// Total episodes in one season of a series, for the Continue
    /// Watching grid cards ("第8集 · 共12集", his ask 2026-12-02).
    /// Cached per series+season on the client: a grid full of
    /// cards from the same series shares one episodes fetch.
    private var seasonTotalCache: [String: Int] = [:]

    func fetchSeasonTotal(seriesId: String, season: Int) async -> Int? {
        let key = "\(seriesId)|\(season)"
        if let hit = seasonTotalCache[key] { return hit }
        guard let eps = try? await fetchEpisodes(seriesId: seriesId) else { return nil }
        let total = eps.filter { $0.ParentIndexNumber == season }.count
        guard total > 0 else { return nil }
        seasonTotalCache[key] = total
        return total
    }

    func fetchEpisodes(seriesId: String) async throws -> [EmbyItem] {
        // MediaSources+Path ride along so episode playback can
        // take the direct-link path (v2.93 shipped the check but
        // episodes arrived source-less with Fields=Overview and
        // silently fell back to the relay — his 《鱿鱼游戏》 play
        // test 2026-12-03 18:01).
        let path = "/Shows/\(seriesId)/Episodes?UserId=\(userId)&Fields=Overview,MediaSources,Path&EnableUserData=true"
        let req = makeRequest(path: path)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(ItemsResult.self, from: data).Items
            .map { applyLocalProgress($0) }
    }

    /// Season-level CommunityRating straight from the server's own
    /// season items, keyed by season number. Often empty - depends
    /// on what the server's metadata providers filled in.
    func fetchSeasonRatings(seriesId: String) async -> [Int: Double] {
        let path = "/Shows/\(seriesId)/Seasons?UserId=\(userId)&Fields=CommunityRating"
        let req = makeRequest(path: path)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let result = try? JSONDecoder().decode(ItemsResult.self, from: data) else { return [:] }
        var out: [Int: Double] = [:]
        for item in result.Items {
            if let n = item.IndexNumber, let r = item.CommunityRating, r > 0 {
                out[n] = r
            }
        }
        return out
    }

    /// Full single-item detail: People (cast), Genres, rating, backdrop tags.
    func fetchItemDetail(id: String, patchLocal: Bool = true) async throws -> EmbyItem {
        let path = "/Users/\(userId)/Items/\(id)?Fields=Overview,People,Genres,MediaSources,RemoteTrailers&EnableUserData=true"
        let req = makeRequest(path: path)
        let (data, _) = try await URLSession.shared.data(for: req)
        let item = try JSONDecoder().decode(EmbyItem.self, from: data)
        // patchLocal=false exists for clearResume's verification
        // read: it must see the SERVER's position, not the
        // local copy, or a successful wipe looks like a failure.
        return patchLocal ? applyLocalProgress(item) : item
    }

    // MARK: - Local progress copy (see LocalProgressStore)

    /// Record a position this phone has reached, whether or
    /// not the matching server report lands.
    func noteLocalProgress(itemId: String, ticks: Int64) {
        LocalProgressStore.save(base: base, userId: userId, itemId: itemId, ticks: ticks)
    }

    func clearLocalProgress(itemId: String) {
        LocalProgressStore.clear(base: base, userId: userId, itemId: itemId)
    }

    /// Patch an item with the local position when the local
    /// copy is AHEAD of the server's. Played items are never
    /// patched （已观看⇒没进度）, and a position never moves
    /// backwards.
    func applyLocalProgress(_ item: EmbyItem) -> EmbyItem {
        guard item.UserData?.Played != true,
              let local = LocalProgressStore.ticks(base: base, userId: userId, itemId: item.Id),
              local > (item.UserData?.PlaybackPositionTicks ?? 0) else { return item }
        var patched = item
        if patched.UserData == nil {
            patched.UserData = EmbyItem.ItemUserData(PlaybackPositionTicks: local, Played: nil,
                                                    PlayedPercentage: nil, IsFavorite: nil,
                                                    PlayCount: nil, LastPlayedDate: nil)
        } else {
            patched.UserData?.PlaybackPositionTicks = local
        }
        return patched
    }

    /// Full item with no Fields narrowing: some servers return
    /// MediaSources WITHOUT their MediaStreams on the Fields-
    /// narrowed endpoints, which leaves the detail page's media
    /// info with nothing but file names and sizes (his report
    /// 2026-12-02 on 《镖人》). The un-narrowed endpoint returns
    /// the complete source/stream tree.
    func fetchFullItemDetail(id: String) async throws -> EmbyItem {
        let path = "/Users/\(userId)/Items/\(id)?EnableUserData=true"
        let req = makeRequest(path: path)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(EmbyItem.self, from: data)
    }

    private struct PlaybackInfoResponse: Decodable {
        let MediaSources: [EmbyMediaSource]?
    }

    /// The playback-info endpoint: the one response a server
    /// must give in full, because clients decide playback from
    /// it — MediaSources here carry their complete MediaStreams
    /// even on servers whose item endpoints strip them (his
    /// drivemby server, 2026-12-02: media info still showed only
    /// a file size after the full-detail fetch).
    func fetchPlaybackSources(id: String) async throws -> [EmbyMediaSource] {
        let path = "/Items/\(id)/PlaybackInfo?UserId=\(userId)"
        let body = try JSONSerialization.data(withJSONObject: [
            "UserId": userId,
            "MaxStreamingBitrate": 140_000_000,
        ])
        let req = makeRequest(path: path, method: "POST", body: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let snippet = String(data: data.prefix(300), encoding: .utf8) ?? ""
            throw NSError(domain: "PlaybackInfo", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "http \(http.statusCode) \(snippet)"])
        }
        let decoded = try JSONDecoder().decode(PlaybackInfoResponse.self, from: data)
        return decoded.MediaSources ?? []
    }

    // MARK: - Home rows

    func fetchResume(limit: Int = 20) async throws -> [EmbyItem] {
        let path = "/Users/\(userId)/Items/Resume?Limit=\(limit)&MediaTypes=Video&Fields=Overview,MediaSources,Path&EnableUserData=true&Recursive=true"
        let req = makeRequest(path: path)
        let (data, _) = try await URLSession.shared.data(for: req)
        // 已观看的条目不进继续观看（同 resumeTicks 的口径：
        // 已观看就等于没进度，哪怕服务器还残留着位置）
        return try JSONDecoder().decode(ItemsResult.self, from: data).Items
            .filter { $0.UserData?.Played != true }
            .map { applyLocalProgress($0) }
    }

    /// 首页「我的收藏」行（他 2026-12-03 要求新增）：服务器上标了
    /// 收藏的电影与剧集。MediaSources+Path 一并带上，收藏行点进
    /// 详情再播、或日后直达播放都不断链。
    func fetchFavorites() async throws -> [EmbyItem] {
        let path = "/Users/\(userId)/Items?Recursive=true&Filters=IsFavorite&IncludeItemTypes=Movie,Series&Fields=Overview,MediaSources,Path&SortBy=SortName&SortOrder=Ascending&EnableUserData=true"
        let req = makeRequest(path: path)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(ItemsResult.self, from: data).Items
            .map { applyLocalProgress($0) }
    }

    func fetchLatest(types: String, limit: Int = 20) async throws -> [EmbyItem] {
        let path = "/Users/\(userId)/Items?Recursive=true&IncludeItemTypes=\(types)&SortBy=DateCreated&SortOrder=Descending&Limit=\(limit)&Fields=Overview,Genres,PremiereDate&EnableUserData=true"
        let req = makeRequest(path: path)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(ItemsResult.self, from: data).Items
            .map { applyLocalProgress($0) }
    }

    /// 首页轮播用：全库随机抽一批（他 2026-11-30 选「全库随机」方案，
    /// 每次打开 App 换一批，不再固定是最新入库那几部）。字段与
    /// fetchLatest 对齐，保证 HeroCell 取图需要的字段都在
    func fetchRandom(limit: Int = 12) async throws -> [EmbyItem] {
        let path = "/Users/\(userId)/Items?Recursive=true&IncludeItemTypes=Movie,Series&SortBy=Random&Limit=\(limit)&Fields=Overview,Genres,PremiereDate&EnableUserData=true"
        let req = makeRequest(path: path)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(ItemsResult.self, from: data).Items
    }

    /// 某个媒体库（服务器分类）里最新入库的影视，供首页按服务器分类名出
    func fetchLatestInLibrary(parentId: String, limit: Int = 20) async throws -> [EmbyItem] {
        let path = "/Users/\(userId)/Items?ParentId=\(parentId)&Recursive=true&IncludeItemTypes=Movie,Series&SortBy=DateCreated&SortOrder=Descending&Limit=\(limit)&Fields=Overview&EnableUserData=true"
        let req = makeRequest(path: path)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(ItemsResult.self, from: data).Items
            .map { applyLocalProgress($0) }
    }

    func fetchTopRated(limit: Int = 20) async throws -> [EmbyItem] {
        let path = "/Users/\(userId)/Items?Recursive=true&IncludeItemTypes=Movie,Series&SortBy=CommunityRating&SortOrder=Descending&Limit=\(limit)&Fields=Overview&EnableUserData=true"
        let req = makeRequest(path: path)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(ItemsResult.self, from: data).Items
    }

    // MARK: - URLs

    func imageURL(_ item: EmbyItem, maxHeight: Int = 600) -> URL? {
        guard item.ImageTags?["Primary"] != nil else { return nil }
        return URL(string: "\(base)/Items/\(item.Id)/Images/Primary?maxHeight=\(maxHeight)&api_key=\(token)")
    }

    /// Title-treatment logo (transparent artwork) when the server has one.
    func logoURL(_ item: EmbyItem) -> URL? {
        guard item.ImageTags?["Logo"] != nil else { return nil }
        return URL(string: "\(base)/Items/\(item.Id)/Images/Logo?api_key=\(token)")
    }

    /// 按 id 直接拼 Backdrop 图址（不查标签）：单集卡兜底用——
    /// 单集自己的图拉不到时，退回所属剧集的剧照
    func backdropURL(forId id: String, maxWidth: Int = 640) -> URL? {
        guard !id.isEmpty else { return nil }
        return URL(string: "\(base)/Items/\(id)/Images/Backdrop?maxWidth=\(maxWidth)&api_key=\(token)")
    }

    /// Wide banner image: the item's Backdrop when it has one, else its Primary.
    func backdropURL(_ item: EmbyItem, maxWidth: Int = 1920) -> URL? {
        if let tags = item.BackdropImageTags, !tags.isEmpty {
            return URL(string: "\(base)/Items/\(item.Id)/Images/Backdrop?maxWidth=\(maxWidth)&api_key=\(token)")
        }
        return imageURL(item, maxHeight: 800)
    }

    func personImageURL(_ person: EmbyPerson, maxHeight: Int = 200) -> URL? {
        if let remote = person.remoteImageURL, let u = URL(string: remote) { return u }
        guard let pid = person.Id, person.PrimaryImageTag != nil else { return nil }
        return URL(string: "\(base)/Items/\(pid)/Images/Primary?maxHeight=\(maxHeight)&api_key=\(token)")
    }

    /// Direct-play URL: the server streams the original file untouched (Static=true)
    /// and mpv/FFmpeg demuxes it locally, so mkv and other containers AVPlayer
    /// cannot handle play as-is. Resume is handled client-side via MPVOptions.startPlayTime.
    /// 多版本时画质最高的那个源（他 2026-12-01 定：暂时不做版本
    /// 选择 UI，默认播画质最高的版本）：按视频流分辨率排序，
    /// 分辨率相同看码率、再看文件大小。单版本/无元数据返回第一个
    /// 或 nil，行为与原来一致
    /// Dolby Vision detection for one source: server stream
    /// metadata first (VideoRange/Type saying Dolby Vision),
    /// then the source name — shared servers often carry the
    /// only DV marker in the file name ("...4k DoVi HDR10...").
    func isDolbyVision(_ ms: EmbyMediaSource) -> Bool {
        if let v = ms.MediaStreams?.first(where: { $0.type == "Video" }) {
            let rt = (v.VideoRangeType ?? "").lowercased()
            let r = (v.VideoRange ?? "").lowercased()
            if rt.contains("dolby") || rt.contains("dovi")
                || r.contains("dolby") || r.contains("dovi") {
                return true
            }
        }
        let n = (ms.Name ?? "").lowercased()
        return n.contains("dovi") || n.contains("dolby vision") || n.contains("杜比视界")
    }

    func bestMediaSource(for item: EmbyItem) -> EmbyMediaSource? {
        guard let sources = item.MediaSources, !sources.isEmpty else { return nil }
        if sources.count == 1 { return sources.first }
        func score(_ ms: EmbyMediaSource) -> (Int, Int, Int64) {
            let v = ms.MediaStreams?.filter { $0.type == "Video" }
                .max { (($0.Width ?? 0) * ($0.Height ?? 0)) < (($1.Width ?? 0) * ($1.Height ?? 0)) }
            return ((v?.Width ?? 0) * (v?.Height ?? 0), ms.Bitrate ?? v?.BitRate ?? 0, ms.Size ?? 0)
        }
        // mpv cannot render Dolby Vision at all (black picture,
        // audio fine — his 《镖人》 4K DoVi file, 2026-12-02), so
        // the auto-pick takes the best NON-DV source whenever one
        // exists; an all-DV item still plays its only option.
        let nonDV = sources.filter { !isDolbyVision($0) }
        let pool = nonDV.isEmpty ? sources : nonDV
        return pool.max { score($0) < score($1) }
    }

    /// The relay URL: Emby fetches the file itself and re-serves
    /// it through /Videos/stream. Always available, but the data
    /// path runs through the server — for STRM libraries that
    /// means the server's own fetch can time out and kill
    /// playback (2026-12-03 《Doctor X》: Emby's fetch to the
    /// OpenList link timed out, stream endpoint returned 500,
    /// black screen at 0 B/s).
    func relayStreamURL(_ item: EmbyItem) -> URL {
        var s = "\(base)/Videos/\(item.Id)/stream"
        s += "?UserId=\(userId)&DeviceId=\(deviceId)&api_key=\(token)&Static=true"
        if let msId = bestMediaSource(for: item)?.Id {
            s += "&MediaSourceId=\(msId)"
        }
        return URL(string: s)!
    }

    /// When the chosen source is itself a remote http(s) file
    /// (STRM items: the source Path IS the real link, e.g. an
    /// OpenList /d/ URL), hand that link to the player directly
    /// and skip the Emby relay entirely (his call, 2026-12-03
    /// 「改了吧」). The phone then pulls from the CDN itself;
    /// Emby only keeps metadata and progress reporting. A Path
    /// on the server's own host, or a non-URL path, keeps the
    /// relay URL.
    func remoteDirectURL(_ item: EmbyItem) -> URL? {
        guard let path = bestMediaSource(for: item)?.Path,
              let u = URL(string: path),
              let scheme = u.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = u.host,
              host != URL(string: base)?.host else { return nil }
        return u
    }

    func directStreamURL(_ item: EmbyItem) -> URL {
        if let u = remoteDirectURL(item) { return u }
        return relayStreamURL(item)
    }

    /// 预热时存下的最终 CDN 地址（有且新鲜才返回）。
    func resolvedDirectURL(_ item: EmbyItem) -> URL? {
        guard let source = remoteDirectURL(item) else { return nil }
        return ResolvedStreamCache.fetch(source: source)
    }

    func invalidateResolvedURL(_ item: EmbyItem) {
        if let source = remoteDirectURL(item) {
            ResolvedStreamCache.invalidate(source: source)
        }
    }

    /// Detail-page prewarm (his pick, 2026-12-02): fetch the first
    /// chunk of the item's direct stream and drop it. The point is
    /// side effects, not the bytes — DNS resolution, the server's
    /// stream endpoint opening the file, and the network path all
    /// get hot while he is still reading the detail page, so the
    /// real play tap skips that setup. Fire-and-forget: every
    /// failure is silent, and the URL is computed from the same
    /// item the player will receive, so it warms the exact stream
    /// the player is about to request.
    func prewarmStream(for item: EmbyItem) {
        let url = directStreamURL(item)
        Task.detached {
            var req = URLRequest(url: url)
            req.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
            let t0 = Date()
            do {
                let (bytes, response) = try await URLSession.shared.bytes(for: req)
                // 顺带把跳转后的最终地址存下来供点播直达
                if let final = response.url, final != url {
                    ResolvedStreamCache.store(source: url, final: final)
                }
                var got = 0
                for try await _ in bytes {
                    got += 1
                    if got >= 65536 { break }
                }
                PLog.add(.player, "prewarm \(item.Id) \(got)B in \(Int(Date().timeIntervalSince(t0) * 1000))ms")
            } catch {
                PLog.error(.player, "prewarm \(item.Id) failed: \(error.localizedDescription)")
            }
        }
    }

    /// Universal HLS stream: the server remuxes/transcodes to HLS so AVPlayer can play
    /// any container (mkv included). StartTimeTicks resumes where the user left off.
    func streamURL(_ item: EmbyItem) -> URL {
        let start = item.resumeTicks
        var s = "\(base)/Videos/\(item.Id)/master.m3u8"
        s += "?UserId=\(userId)&DeviceId=\(deviceId)&api_key=\(token)"
        s += "&VideoCodec=h264,hevc&AudioCodec=aac,mp3,ac3"
        s += "&TranscodingContainer=ts&SegmentContainer=ts"
        if start > 0 { s += "&StartTimeTicks=\(start)" }
        return URL(string: s)!
    }

    // MARK: - Playback reporting

    func reportPlaying(itemId: String, sessionId: String?) {
        var json: [String: Any] = ["ItemId": itemId]
        if let sessionId { json["PlaySessionId"] = sessionId }
        post(path: "/Sessions/Playing", json: json, label: "playing sid=\(sessionId != nil)")
    }

    func reportProgress(itemId: String, positionTicks: Int64, isPaused: Bool, sessionId: String?) {
        var json: [String: Any] = ["ItemId": itemId, "PositionTicks": positionTicks, "IsPaused": isPaused, "CanSeek": true]
        if let sessionId { json["PlaySessionId"] = sessionId }
        post(path: "/Sessions/Playing/Progress", json: json, label: "progress sid=\(sessionId != nil)")
    }

    func reportStopped(itemId: String, positionTicks: Int64, sessionId: String?) {
        var json: [String: Any] = ["ItemId": itemId, "PositionTicks": positionTicks]
        if let sessionId { json["PlaySessionId"] = sessionId }
        // stopped 是唯一会把续播位置写进服务器的上报，丢了
        // 续播就丢了（他 2026-12-03 20:34 的 5 次 progress
        // netfail 就是前车之鉴）：失败隔 3 秒、10 秒各重报
        // 一次，都失败才把最后位置留存本机，下次打开 App 补报
        Task {
            var ok = false
            for attempt in 0..<3 {
                if attempt > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(attempt == 1 ? 3 : 10) * 1_000_000_000)
                }
                ok = await postOnce(path: "/Sessions/Playing/Stopped", json: json,
                                    label: "stopped sid=\(sessionId != nil)")
                if ok { break }
                PLog.add(.player, "report stopped retry \(attempt + 1)/3 failed")
            }
            if !ok { savePendingStoppedReport(itemId: itemId, positionTicks: positionTicks) }
        }
    }

    /// 上报失败的最后进度留存（他 2026-12-03 20:44 定的欠账，
    /// 20:50 再确认）：stopped 三次重报都失败时把 {itemId,
    /// ticks} 存本机；下次打开 App 时直接回写 UserData 补报
    /// （不走 Sessions，避免旧 PlaySessionId 失效的 400）。
    /// 已观看的条目不补（已观看 ⇒ 没进度），补完即清。
    private static let pendingStoppedKey = "pending_stopped_report_v1"

    private func savePendingStoppedReport(itemId: String, positionTicks: Int64) {
        guard positionTicks > 0 else { return }
        let dict: [String: Any] = ["itemId": itemId, "ticks": positionTicks,
                                   "savedAt": Date().timeIntervalSince1970]
        UserDefaults.standard.set(dict, forKey: Self.pendingStoppedKey)
        PLog.add(.player, "pending stopped report saved item=\(itemId) ticks=\(positionTicks)")
    }

    func flushPendingStoppedReport() async {
        guard let dict = UserDefaults.standard.dictionary(forKey: Self.pendingStoppedKey),
              let itemId = dict["itemId"] as? String,
              let ticks = (dict["ticks"] as? NSNumber)?.int64Value, ticks > 0 else { return }
        // Raw server state only: this reconciliation decides
        // whether the SERVER needs healing, so the local copy
        // must not masquerade as the server's position here.
        let detail = try? await fetchItemDetail(id: itemId, patchLocal: false)
        if detail?.UserData?.Played == true {
            UserDefaults.standard.removeObject(forKey: Self.pendingStoppedKey)
            PLog.add(.player, "pending stopped report dropped (already played) item=\(itemId)")
            return
        }
        if let serverTicks = detail?.UserData?.PlaybackPositionTicks, serverTicks > ticks {
            // 服务器上的位置比待补报的还靠前（他后来又看过、
            // 或位置已被修复）：别拿旧位置把新位置盖回去
            // （2026-12-04 第 9 集进度被反复冲掉的教训）
            UserDefaults.standard.removeObject(forKey: Self.pendingStoppedKey)
            PLog.add(.player, "pending stopped report dropped (server ahead) item=\(itemId)")
            return
        }
        let ud = detail?.UserData
        var payload: [String: Any] = [
            "Played": ud?.Played ?? false,
            "PlaybackPositionTicks": ticks,
        ]
        if let total = detail?.RunTimeTicks, total > 0 {
            payload["PlayedPercentage"] = Double(ticks) / Double(total) * 100
        }
        if let fav = ud?.IsFavorite { payload["IsFavorite"] = fav }
        if let pc = ud?.PlayCount { payload["PlayCount"] = pc }
        if let lpd = ud?.LastPlayedDate { payload["LastPlayedDate"] = lpd }
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        let req = makeRequest(path: "/Users/\(userId)/Items/\(itemId)/UserData", method: "POST", body: body)
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard (200..<300).contains(code) else {
                PLog.error(.player, "pending stopped report flush failed http=\(code)")
                return
            }
            UserDefaults.standard.removeObject(forKey: Self.pendingStoppedKey)
            PLog.add(.player, "pending stopped report flushed item=\(itemId) ticks=\(ticks)")
        } catch {
            PLog.add(.player, "pending stopped report flush netfail: \(error.localizedDescription)")
        }
    }

    /// Ask the server to open a playback session for an item and
    /// return its PlaySessionId. Real Emby clients always report
    /// against one; this app used to report bare, and on his
    /// relay server the position never moved (2026-12-02 22:01).
    func fetchPlaySessionId(itemId: String) async -> String? {
        let body: [String: Any] = ["UserId": userId, "IsPlayback": true, "AutoOpenLiveStream": false]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        let req = makeRequest(path: "/Items/\(itemId)/PlaybackInfo", method: "POST", body: data)
        do {
            let (respData, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            let sid = (try? JSONSerialization.jsonObject(with: respData) as? [String: Any])?["PlaySessionId"] as? String
            PLog.add(.player, "playSessionId http=\(code) got=\(sid != nil)")
            return sid
        } catch {
            PLog.add(.player, "playSessionId failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Fire-and-forget POST that LOGS its HTTP status (it used to
    /// swallow everything — a reporting endpoint could 404 for
    /// months and nobody would know; his server did exactly that
    /// to the user-data endpoint). "stopped" failures are errors:
    /// that report is the one that persists the resume position.
    private func post(path: String, json: [String: Any], label: String) {
        Task { _ = await postOnce(path: path, json: json, label: label) }
    }

    /// One POST attempt that returns whether it landed (2xx).
    /// reportStopped retries through this; playing/progress keep
    /// the fire-and-forget post above (progress is superseded by
    /// the next 10-second tick anyway).
    private func postOnce(path: String, json: [String: Any], label: String) async -> Bool {
        guard let body = try? JSONSerialization.data(withJSONObject: json) else { return false }
        let req = makeRequest(path: path, method: "POST", body: body)
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard (200..<300).contains(code) else {
                // 顺手修一个旧 bug：原来这里写 label == "stopped"，
                // 但传进来的 label 是 "stopped sid=..."，恒不相等，
                // stopped 的失败从没走过 PLog.error（也就从没触发
                // 自动上传）
                if label.hasPrefix("stopped") {
                    PLog.error(.player, "report \(label) http=\(code)")
                } else {
                    PLog.add(.player, "report \(label) http=\(code)")
                }
                return false
            }
            return true
        } catch {
            PLog.add(.player, "report \(label) netfail: \(error.localizedDescription)")
            return false
        }
    }
}

/// One person's TMDB profile, for the person page (his 2026-11-30 call:
/// actor data comes from TMDB, not the Emby server).
struct TMDBPersonDetail {
    let name: String?
    let biography: String?
    let birthday: String?
    let deathday: String?
    let placeOfBirth: String?
    let profileURL: URL?
}

/// One TMDB filmography entry (combined_credits cast) for the person page.
struct TMDBWork: Identifiable, Hashable {
    let tmdbId: Int
    let mediaType: String  // "movie" or "tv"
    let title: String
    let date: String?      // "yyyy-MM-dd", may be nil or empty
    let posterURL: URL?
    let character: String?
    let popularity: Double
    let overview: String?
    // Only filled for search-tab recommendations (trending):
    // the detail fallback page needs a backdrop and the
    // original-language title for library matching. Must be
    // `var` with defaults: a `let = nil` constant is excluded
    // from the memberwise initializer, so the trending/search
    // constructors passing them failed to compile (build #132).
    var backdropURL: URL? = nil
    var originalTitle: String? = nil

    var id: String { "\(mediaType)-\(tmdbId)" }

    var year: Int? {
        guard let date, date.count >= 4 else { return nil }
        return Int(date.prefix(4))
    }
}

/// 服务器里没有的 TMDB 作品的本地收藏/标记（他 2026-12-03
/// 20:26 要求）：没资源的作品走不了服务器的收藏/已看接口，
/// 改存本机；收藏的作品进首页「我的收藏」行，点开仍是 TMDB
/// 详情页（日后服务器有了资源会自动匹配成真详情页）。
struct LocalWorkMark: Codable, Hashable, Identifiable {
    var tmdbId: Int
    var mediaType: String
    var title: String
    var poster: String?
    var year: Int?
    var favorite: Bool = false
    var watched: Bool = false

    var id: String { "\(mediaType)-\(tmdbId)" }

    var work: TMDBWork {
        TMDBWork(tmdbId: tmdbId, mediaType: mediaType, title: title,
                 date: year.map { String($0) },
                 posterURL: poster.flatMap { URL(string: $0) },
                 character: nil, popularity: 0, overview: nil)
    }
}

enum LocalMarks {
    private static let key = "local_work_marks_v1"

    static func all() -> [LocalWorkMark] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([LocalWorkMark].self, from: data)
        else { return [] }
        return list
    }

    private static func save(_ list: [LocalWorkMark]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func mark(for work: TMDBWork) -> LocalWorkMark? {
        all().first { $0.tmdbId == work.tmdbId && $0.mediaType == work.mediaType }
    }

    static func favorites() -> [LocalWorkMark] { all().filter { $0.favorite } }

    static func set(_ work: TMDBWork, favorite: Bool? = nil, watched: Bool? = nil) {
        var list = all()
        if let i = list.firstIndex(where: { $0.tmdbId == work.tmdbId && $0.mediaType == work.mediaType }) {
            if let f = favorite { list[i].favorite = f }
            if let w = watched { list[i].watched = w }
            if !list[i].favorite && !list[i].watched { list.remove(at: i) }
        } else {
            var m = LocalWorkMark(tmdbId: work.tmdbId, mediaType: work.mediaType,
                                   title: work.title,
                                   poster: work.posterURL?.absoluteString,
                                   year: work.year)
            if let f = favorite { m.favorite = f }
            if let w = watched { m.watched = w }
            if m.favorite || m.watched { list.append(m) }
        }
        save(list)
    }
}

/// One season of a TMDB series (TMDB detail fallback page).
struct TMDBSeason: Identifiable, Hashable {
    let number: Int
    let name: String?
    let episodeCount: Int
    var id: Int { number }
}

/// One episode of a TMDB season (TMDB detail fallback page).
struct TMDBEpisode: Identifiable, Hashable {
    let number: Int
    let name: String?
    let overview: String?
    let stillURL: URL?
    let runtime: Int?
    /// "yyyy-MM-dd" broadcast date (追剧日历 uses it; the TMDB
    /// detail page ignores it).
    var airDate: String? = nil
    var id: Int { number }
}

/// Header meta for a TMDB title (TMDB detail page mirrors the
/// library detail page: genres line + date · country · runtime).
struct TMDBWorkMeta {
    var genres: [String] = []
    var dateText: String? = nil
    var country: String? = nil
    var runtimeText: String? = nil
    var backdropURL: URL? = nil
}

// MARK: - TMDB credits (cast is fetched by the app itself, never from Emby)

/// The user's Emby server returns no People data at all (verified by the
/// v2.3 diagnostics: every people endpoint answered 200 without a People
/// field), so the app looks cast & crew up on TMDB itself, matched by
/// title + year. Needs a free TMDB API key (v3), entered in Settings and
/// kept in UserDefaults under "tmdb_api_key".
actor TMDBClient {
    static let shared = TMDBClient()
    private var cache: [String: [EmbyPerson]] = [:]

    // MARK: - TMDB response caching (he 2026-12-01: stop hammering
    // TMDB on every page open; get the cache logic right)

    /// Raw JSON responses by full URL, session-scoped. Every TMDB
    /// GET below goes through tmdbData(for:), so opening the same
    /// title's detail page again costs zero requests.
    private var jsonDataCache: [String: Data] = [:]

    /// Title search results (mediaType|name|year -> TMDB id),
    /// persisted to disk: a title's id never changes, so relaunches
    /// must not search again either.
    private var searchIdCache: [String: Int]

    init() {
        if let data = try? Data(contentsOf: Self.searchCacheFileURL),
           let dict = try? JSONDecoder().decode([String: Int].self, from: data) {
            searchIdCache = dict
        } else {
            searchIdCache = [:]
        }
    }

    private static var searchCacheFileURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tmdb-search-cache.json")
    }

    private func saveSearchCache() {
        if let data = try? JSONEncoder().encode(searchIdCache) {
            try? data.write(to: Self.searchCacheFileURL, options: .atomic)
        }
    }

    private func tmdbData(for url: URL) async -> Data? {
        let key = url.absoluteString
        if let hit = jsonDataCache[key] { return hit }
        // 注意：这里必须是真正的网络请求本体。v2.51 首版把这一行
        // 也误替换成了 tmdbData 自调用，无限递归直接栈溢出闪退
        // （一打开 App 备轮播图就崩），2026-12-01 已修复
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        if jsonDataCache.count > 400 { jsonDataCache.removeAll(keepingCapacity: true) }
        jsonDataCache[key] = data
        return data
    }

    private var apiKey: String {
        let ud = UserDefaults.standard
        // 「自定义 TMDB API」开关关掉时不用密钥（磊哥 2026-12-03
        // 新样式）；开关从没存过时按旧行为：存了密钥就算开。
        if let flag = ud.object(forKey: "tmdb_custom_enabled") as? Bool, !flag { return "" }
        return (ud.string(forKey: "tmdb_api_key") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 自定义 TMDB API 地址拼上 /3（设置里可改，默认官方地址）。
    private var apiBase3: String {
        let raw = (UserDefaults.standard.string(forKey: "tmdb_api_base") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var base = raw.isEmpty ? "https://api.themoviedb.org" : raw
        if base.hasSuffix("/") { base = String(base.dropLast()) }
        return base + "/3"
    }

    /// Checks a candidate key against TMDB's configuration endpoint.
    func verify(key: String, base: String) async -> Bool {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        var b = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if b.isEmpty { b = "https://api.themoviedb.org" }
        if b.hasSuffix("/") { b = String(b.dropLast()) }
        guard !k.isEmpty,
              let url = URL(string: "\(b)/3/configuration?api_key=\(k)") else { return false }
        guard let (_, resp) = try? await URLSession.shared.data(from: url) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    /// Credits straight from a TMDB id (TMDB detail page for
    /// titles the library does not have).
    func fetchCredits(mediaType: String, tmdbId: Int) async -> [EmbyPerson] {
        guard !apiKey.isEmpty else { return [] }
        return await credits(mediaType: mediaType, tmdbId: tmdbId)
    }

    /// Backdrop stills for a TMDB title (TMDB detail page).
    func fetchStills(mediaType: String, tmdbId: Int) async -> [URL] {
        guard !apiKey.isEmpty else { return [] }
        var comps = URLComponents(string: "\(apiBase3)/\(mediaType)/\(tmdbId)/images")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url, let data = await tmdbData(for: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let backs = json["backdrops"] as? [[String: Any]] else { return [] }
        return backs.prefix(12).compactMap { d in
            (d["file_path"] as? String).flatMap { URL(string: "https://image.tmdb.org/t/p/w780" + $0) }
        }
    }

    /// Season list for a TMDB series (TMDB detail page).
    func fetchSeasons(tmdbId: Int) async -> [TMDBSeason] {
        guard !apiKey.isEmpty else { return [] }
        var comps = URLComponents(string: "\(apiBase3)/tv/\(tmdbId)")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey),
                             URLQueryItem(name: "language", value: "zh-CN")]
        guard let url = comps?.url, let data = await tmdbData(for: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let seasons = json["seasons"] as? [[String: Any]] else { return [] }
        return seasons.compactMap { d -> TMDBSeason? in
            guard let n = (d["season_number"] as? NSNumber)?.intValue, n > 0 else { return nil }
            return TMDBSeason(number: n,
                              name: d["name"] as? String,
                              episodeCount: (d["episode_count"] as? NSNumber)?.intValue ?? 0)
        }
    }

    /// Episode list for one TMDB season (TMDB detail page).
    func fetchEpisodes(tmdbId: Int, season: Int) async -> [TMDBEpisode] {
        guard !apiKey.isEmpty else { return [] }
        var comps = URLComponents(string: "\(apiBase3)/tv/\(tmdbId)/season/\(season)")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey),
                             URLQueryItem(name: "language", value: "zh-CN")]
        guard let url = comps?.url, let data = await tmdbData(for: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let eps = json["episodes"] as? [[String: Any]] else { return [] }
        return eps.compactMap { d -> TMDBEpisode? in
            guard let n = (d["episode_number"] as? NSNumber)?.intValue else { return nil }
            return TMDBEpisode(number: n,
                               name: d["name"] as? String,
                               overview: d["overview"] as? String,
                               stillURL: (d["still_path"] as? String)
                                   .flatMap { URL(string: "https://image.tmdb.org/t/p/w300" + $0) },
                               runtime: (d["runtime"] as? NSNumber)?.intValue,
                               airDate: d["air_date"] as? String)
        }
    }

    /// Trailers straight from a TMDB id (TMDB detail page).
    func fetchTrailersById(mediaType: String, tmdbId: Int) async -> [(name: String, url: String)] {
        guard !apiKey.isEmpty else { return [] }
        var found = await videos(mediaType: mediaType, tmdbId: tmdbId, language: "zh-CN")
        if found.isEmpty {
            found = await videos(mediaType: mediaType, tmdbId: tmdbId, language: "en-US")
        }
        if found.isEmpty {
            found = await videos(mediaType: mediaType, tmdbId: tmdbId, language: nil)
        }
        return found
    }

    /// Title logo straight from a TMDB id (TMDB detail page):
    /// widest zh logo first, then en, then language-less.
    func fetchLogoById(mediaType: String, tmdbId: Int) async -> URL? {
        guard !apiKey.isEmpty else { return nil }
        var comps = URLComponents(string: "\(apiBase3)/\(mediaType)/\(tmdbId)/images")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let data = await tmdbData(for: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let logos = obj["logos"] as? [[String: Any]], !logos.isEmpty else { return nil }
        func width(_ d: [String: Any]) -> Int { (d["width"] as? NSNumber)?.intValue ?? 0 }
        func widest(_ lang: String?) -> [String: Any]? {
            logos.filter { ($0["iso_639_1"] as? String) == lang }.max { width($0) < width($1) }
        }
        let chosen = widest("zh") ?? widest("en") ?? widest(nil) ?? logos.max { width($0) < width($1) }
        guard let path = chosen?["file_path"] as? String else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/w500" + path)
    }

    /// Header meta straight from a TMDB id (TMDB detail page):
    /// genres + premiere date + country + runtime, zh-CN.
    func fetchWorkMeta(mediaType: String, tmdbId: Int) async -> TMDBWorkMeta {
        var meta = TMDBWorkMeta()
        guard !apiKey.isEmpty else { return meta }
        var comps = URLComponents(string: "\(apiBase3)/\(mediaType)/\(tmdbId)")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey),
                             URLQueryItem(name: "language", value: "zh-CN")]
        guard let url = comps?.url, let data = await tmdbData(for: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return meta }
        meta.genres = (json["genres"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        if let bp = json["backdrop_path"] as? String, !bp.isEmpty {
            meta.backdropURL = URL(string: "https://image.tmdb.org/t/p/w1280" + bp)
        }
        let rawDate = (json["release_date"] as? String) ?? (json["first_air_date"] as? String)
        if let rawDate, rawDate.count >= 10 {
            let parts = rawDate.prefix(10).split(separator: "-")
            if parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) {
                meta.dateText = "\(y)年\(m)月\(d)日"
            }
        }
        meta.country = (json["production_countries"] as? [[String: Any]])?.first?["name"] as? String
        let minutes = (json["runtime"] as? NSNumber)?.intValue
            ?? (json["episode_run_time"] as? [NSNumber])?.first?.intValue
        if let minutes, minutes > 0 {
            meta.runtimeText = minutes >= 60 ? "\(minutes / 60)小时\(minutes % 60)分" : "\(minutes)分钟"
        }
        return meta
    }

    func fetchPeople(for item: EmbyItem) async -> [EmbyPerson] {
        if let hit = cache[item.Id] { return hit }
        guard !apiKey.isEmpty else { return [] }
        let mediaType = item.type == "Movie" ? "movie" : "tv"
        var found: [EmbyPerson] = []
        if let tmdbId = await searchId(mediaType: mediaType, name: item.Name, year: item.ProductionYear) {
            found = await credits(mediaType: mediaType, tmdbId: tmdbId)
        }
        cache[item.Id] = found
        return found
    }

    private var personDetailCache: [Int: TMDBPersonDetail] = [:]

    /// Person profile from TMDB (person page data source, his
    /// 2026-11-30 call). Chinese first; when TMDB has no Chinese
    /// biography, a second en-US pass fills just the biography in.
    func fetchPersonDetail(tmdbId: Int) async -> TMDBPersonDetail? {
        if let hit = personDetailCache[tmdbId] { return hit }
        guard !apiKey.isEmpty else { return nil }
        guard let obj = await personJSON(tmdbId: tmdbId, language: "zh-CN") else { return nil }
        var bio = (obj["biography"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if bio == nil,
           let en = await personJSON(tmdbId: tmdbId, language: "en-US"),
           let enBio = en["biography"] as? String, !enBio.isEmpty {
            bio = enBio
        }
        let profileURL = (obj["profile_path"] as? String)
            .flatMap { URL(string: "https://image.tmdb.org/t/p/w500" + $0) }
        let detail = TMDBPersonDetail(
            name: obj["name"] as? String,
            biography: bio,
            birthday: (obj["birthday"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            deathday: (obj["deathday"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            placeOfBirth: (obj["place_of_birth"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            profileURL: profileURL)
        personDetailCache[tmdbId] = detail
        return detail
    }

    private func personJSON(tmdbId: Int, language: String) async -> [String: Any]? {
        var comps = URLComponents(string: "\(apiBase3)/person/\(tmdbId)")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey),
                             URLQueryItem(name: "language", value: language)]
        guard let url = comps?.url,
              let data = await tmdbData(for: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private var personCreditsCache: [Int: [TMDBWork]] = [:]

    /// Filmography from TMDB combined_credits (cast only), newest
    /// first, undated entries last, capped at 60.
    /// Trending movies this week, for the search tab's
    /// recommendation grid (his pick 2026-12-02: TMDB source,
    /// tap enters a detail page either way).
    func fetchTrendingMovies() async -> [TMDBWork] {
        guard !apiKey.isEmpty else { return [] }
        var comps = URLComponents(string: "\(apiBase3)/trending/movie/week")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey),
                             URLQueryItem(name: "language", value: "zh-CN")]
        guard let url = comps?.url, let data = await tmdbData(for: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else { return [] }
        return results.compactMap { d -> TMDBWork? in
            guard let id = (d["id"] as? NSNumber)?.intValue,
                  let title = d["title"] as? String else { return nil }
            return TMDBWork(
                tmdbId: id,
                mediaType: "movie",
                title: title,
                date: d["release_date"] as? String,
                posterURL: (d["poster_path"] as? String)
                    .flatMap { URL(string: "https://image.tmdb.org/t/p/w342" + $0) },
                character: nil,
                popularity: (d["popularity"] as? NSNumber)?.doubleValue ?? 0,
                overview: d["overview"] as? String,
                backdropURL: (d["backdrop_path"] as? String)
                    .flatMap { URL(string: "https://image.tmdb.org/t/p/w1280" + $0) },
                originalTitle: d["original_title"] as? String
            )
        }
    }

    /// The random-recommendation pool (his pick 2026-12-02
    /// 23:24: 「随机推荐」): TMDB discover, movies + series, the
    /// first two popularity pages of each. The search tab
    /// shuffles this pool and shows a slice; a shuffle button
    /// draws a fresh slice from the same pool.
    func fetchDiscoverPool() async -> [TMDBWork] {
        guard !apiKey.isEmpty else { return [] }
        var pool: [TMDBWork] = []
        for mediaType in ["movie", "tv"] {
            for page in 1...2 {
                var comps = URLComponents(string: "\(apiBase3)/discover/\(mediaType)")
                comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey),
                                     URLQueryItem(name: "language", value: "zh-CN"),
                                     URLQueryItem(name: "sort_by", value: "popularity.desc"),
                                     URLQueryItem(name: "vote_average.gte", value: "7"),
                                     URLQueryItem(name: "vote_count.gte", value: "50"),
                                     URLQueryItem(name: "page", value: String(page))]
                guard let url = comps?.url, let data = await tmdbData(for: url),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let results = json["results"] as? [[String: Any]] else { continue }
                pool.append(contentsOf: results.compactMap { d -> TMDBWork? in
                    guard let id = (d["id"] as? NSNumber)?.intValue else { return nil }
                    let title = (mediaType == "movie" ? d["title"] : d["name"]) as? String
                    guard let title, !title.isEmpty else { return nil }
                    return TMDBWork(
                        tmdbId: id,
                        mediaType: mediaType,
                        title: title,
                        date: (mediaType == "movie" ? d["release_date"] : d["first_air_date"]) as? String,
                        posterURL: (d["poster_path"] as? String)
                            .flatMap { URL(string: "https://image.tmdb.org/t/p/w342" + $0) },
                        character: nil,
                        popularity: (d["popularity"] as? NSNumber)?.doubleValue ?? 0,
                        overview: d["overview"] as? String,
                        backdropURL: (d["backdrop_path"] as? String)
                            .flatMap { URL(string: "https://image.tmdb.org/t/p/w1280" + $0) },
                        originalTitle: (mediaType == "movie" ? d["original_title"] : d["original_name"]) as? String
                    )
                })
            }
        }
        var seen = Set<String>()
        return pool.filter { seen.insert("\($0.mediaType)-\($0.tmdbId)").inserted }
    }

    /// Title search across TMDB movies + series, for the search
    /// tab's unified search (his call 2026-12-02: searching must
    /// also find titles the server does NOT have).
    func searchWorks(query: String) async -> [TMDBWork] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty, !q.isEmpty else { return [] }
        var comps = URLComponents(string: "\(apiBase3)/search/multi")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey),
                             URLQueryItem(name: "language", value: "zh-CN"),
                             URLQueryItem(name: "query", value: q)]
        guard let url = comps?.url, let data = await tmdbData(for: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else { return [] }
        return results.compactMap { d -> TMDBWork? in
            guard let mt = d["media_type"] as? String, mt == "movie" || mt == "tv",
                  let id = (d["id"] as? NSNumber)?.intValue else { return nil }
            let title = (mt == "movie" ? d["title"] : d["name"]) as? String
            guard let title, !title.isEmpty else { return nil }
            return TMDBWork(
                tmdbId: id,
                mediaType: mt,
                title: title,
                date: (mt == "movie" ? d["release_date"] : d["first_air_date"]) as? String,
                posterURL: (d["poster_path"] as? String)
                    .flatMap { URL(string: "https://image.tmdb.org/t/p/w342" + $0) },
                character: nil,
                popularity: (d["popularity"] as? NSNumber)?.doubleValue ?? 0,
                overview: d["overview"] as? String,
                backdropURL: (d["backdrop_path"] as? String)
                    .flatMap { URL(string: "https://image.tmdb.org/t/p/w1280" + $0) },
                originalTitle: (mt == "movie" ? d["original_title"] : d["original_name"]) as? String
            )
        }
    }

    func fetchPersonCredits(tmdbId: Int) async -> [TMDBWork] {
        if let hit = personCreditsCache[tmdbId] { return hit }
        guard !apiKey.isEmpty else { return [] }
        var comps = URLComponents(string: "\(apiBase3)/person/\(tmdbId)/combined_credits")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey),
                             URLQueryItem(name: "language", value: "zh-CN")]
        guard let url = comps?.url,
              let data = await tmdbData(for: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cast = obj["cast"] as? [[String: Any]] else { return [] }
        var works: [TMDBWork] = []
        for d in cast {
            guard let mediaType = d["media_type"] as? String,
                  mediaType == "movie" || mediaType == "tv",
                  let wid = (d["id"] as? NSNumber)?.intValue else { continue }
            let title = (mediaType == "movie" ? d["title"] : d["name"]) as? String ?? ""
            guard !title.isEmpty else { continue }
            let date = (mediaType == "movie" ? d["release_date"] : d["first_air_date"]) as? String
            let posterURL = (d["poster_path"] as? String)
                .flatMap { URL(string: "https://image.tmdb.org/t/p/w342" + $0) }
            works.append(TMDBWork(
                tmdbId: wid,
                mediaType: mediaType,
                title: title,
                date: (date?.isEmpty == true) ? nil : date,
                posterURL: posterURL,
                character: (d["character"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                popularity: (d["popularity"] as? NSNumber)?.doubleValue ?? 0,
                overview: d["overview"] as? String))
        }
        works.sort { a, b in
            let ad = a.date ?? "", bd = b.date ?? ""
            if ad.isEmpty != bd.isEmpty { return !ad.isEmpty }
            if ad != bd { return ad > bd }
            return a.popularity > b.popularity
        }
        let capped = Array(works.prefix(60))
        personCreditsCache[tmdbId] = capped
        return capped
    }

    /// Fallback for people whose TMDB id the credits pass didn't
    /// carry (e.g. server-sourced cast): search TMDB by name.
    func searchPersonId(name: String) async -> Int? {
        guard !apiKey.isEmpty else { return nil }
        var comps = URLComponents(string: "\(apiBase3)/search/person")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey),
                             URLQueryItem(name: "query", value: name),
                             URLQueryItem(name: "language", value: "zh-CN"),
                             URLQueryItem(name: "include_adult", value: "false")]
        guard let url = comps?.url,
              let data = await tmdbData(for: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]],
              let first = results.first else { return nil }
        return (first["id"] as? NSNumber)?.intValue
    }

    private var logoCache: [String: URL] = [:]

    /// Title logo from TMDB: Chinese artwork first, then English, then
    /// textless/any; the widest entry in the chosen language wins.
    func fetchLogoURL(for item: EmbyItem) async -> URL? {
        if let hit = logoCache[item.Id] { return hit }
        guard !apiKey.isEmpty else { return nil }
        let mediaType = item.type == "Movie" ? "movie" : "tv"
        // 单集条目要用剧名搜：拿单集标题去 TMDB 搜剧基本搜不到，
        // 封面就一直黑（继续观看点进来先拿单集条目渲染的那一下）
        let searchName = (item.type == "Episode" ? item.SeriesName : nil) ?? item.Name
        guard let tmdbId = await searchId(mediaType: mediaType, name: searchName, year: item.ProductionYear) else { return nil }
        var comps = URLComponents(string: "\(apiBase3)/\(mediaType)/\(tmdbId)/images")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let data = await tmdbData(for: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let logos = obj["logos"] as? [[String: Any]], !logos.isEmpty else { return nil }
        func width(_ d: [String: Any]) -> Int { (d["width"] as? NSNumber)?.intValue ?? 0 }
        func widest(_ lang: String?) -> [String: Any]? {
            logos.filter { ($0["iso_639_1"] as? String) == lang }.max { width($0) < width($1) }
        }
        let chosen = widest("zh") ?? widest("en") ?? widest(nil) ?? logos.max { width($0) < width($1) }
        guard let path = chosen?["file_path"] as? String,
              let u = URL(string: "https://image.tmdb.org/t/p/w500" + path) else { return nil }
        logoCache[item.Id] = u
        return u
    }

    private var posterCache: [String: URL] = [:]

    /// 海报从 TMDB 拉（他 2026-11-30 定：服务器里没有元数据图，首页
    /// 海报直接从 TMDB 取）：按片名+年份匹配，中文海报优先、其次最宽的
    /// size 默认 w500（小海报卡够用）；首页轮播大图传 original，
    /// w500 在大屏上糊（他 2026-11-30 指出不清晰）
    /// textless=true 时优先选无字海报（TMDB 里语言字段为空的那批），
    /// 轮播用它配 App 自己的 Logo，不和海报自带片名打架（他 2026-11-30 提醒）
    private var externalIdCache: [Int: String] = [:]

    /// IMDb id for an item, via TMDB's external_ids — SkipDB keys
    /// its segments by IMDb id, TheIntroDB by TMDB id.
    func imdbId(for item: EmbyItem) async -> String? {
        guard let tmdbId = await tmdbId(for: item) else { return nil }
        if let hit = externalIdCache[tmdbId] { return hit }
        let mediaType = item.type == "Movie" ? "movie" : "tv"
        var comps = URLComponents(string: "\(apiBase3)/\(mediaType)/\(tmdbId)/external_ids")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let data = await tmdbData(for: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let imdb = obj["imdb_id"] as? String, !imdb.isEmpty else { return nil }
        externalIdCache[tmdbId] = imdb
        return imdb
    }

    /// The TMDB id the artwork lookups resolve for this item,
    /// exposed for other id-keyed services (TheIntroDB segments).
    /// Episodes resolve through the series name, like the stills.
    func tmdbId(for item: EmbyItem) async -> Int? {
        guard !apiKey.isEmpty else { return nil }
        switch item.type {
        case "Episode":
            guard let seriesName = item.SeriesName, !seriesName.isEmpty else { return nil }
            return await searchId(mediaType: "tv", name: seriesName, year: nil)
        case "Movie":
            return await searchId(mediaType: "movie", name: item.Name, year: item.ProductionYear)
        case "Series":
            return await searchId(mediaType: "tv", name: item.Name, year: item.ProductionYear)
        default:
            return nil
        }
    }

    func fetchPosterURL(for item: EmbyItem, size: String = "w500", textless: Bool = false) async -> URL? {
        if let hit = posterCache[item.Id + "|" + size + "|" + (textless ? "t" : "x")] { return hit }
        guard !apiKey.isEmpty else { return nil }
        guard item.type == "Movie" || item.type == "Series" else { return nil }
        let mediaType = item.type == "Movie" ? "movie" : "tv"
        guard let tmdbId = await searchId(mediaType: mediaType, name: item.Name, year: item.ProductionYear) else { return nil }
        var comps = URLComponents(string: "\(apiBase3)/\(mediaType)/\(tmdbId)/images")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let data = await tmdbData(for: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let posters = obj["posters"] as? [[String: Any]], !posters.isEmpty else { return nil }
        func widest(_ list: [[String: Any]]) -> [String: Any]? {
            list.max { a, b in
                let aw = (a["width"] as? NSNumber)?.intValue ?? 0
                let bw = (b["width"] as? NSNumber)?.intValue ?? 0
                if aw != bw { return aw < bw }
                return ((a["vote_average"] as? NSNumber)?.doubleValue ?? 0) < ((b["vote_average"] as? NSNumber)?.doubleValue ?? 0)
            }
        }
        let zh = posters.filter { ($0["iso_639_1"] as? String) == "zh" }
        let textlessList = posters.filter { ($0["iso_639_1"] as? String) == nil }
        let chosen = (textless ? widest(textlessList) : nil) ?? widest(zh) ?? widest(posters)
        guard let path = chosen?["file_path"] as? String,
              let u = URL(string: "https://image.tmdb.org/t/p/\(size)" + path) else { return nil }
        posterCache[item.Id + "|" + size + "|" + (textless ? "t" : "x")] = u
        return u
    }

    private var textlessPosterCache: [String: URL] = [:]
    private var textlessPosterMisses: Set<String> = []

    /// 轮播专用严格版海报（他 2026-11-30 定死：首页轮播图只准用
    /// TMDB 无字高清海报）：只认 /images 里 iso_639_1 为空的无字
    /// 海报，size 固定 original；高清优先——先在宽 ≥1000 的无字
    /// 海报里按现有口径（宽优先、同宽比 vote）挑，没有 ≥1000 的
    /// 就用无字里最宽的。一张无字都没有返回 nil：不许带字海报、
    /// 不许服务器图兜底，调用方（首页轮播备图）据此剔除这部作品。
    /// 与 fetchPosterURL 分开，PosterCell 的中文优先逻辑不受影响
    func fetchTextlessPosterURL(for item: EmbyItem) async -> URL? {
        if let hit = textlessPosterCache[item.Id] { return hit }
        if textlessPosterMisses.contains(item.Id) { return nil }
        guard !apiKey.isEmpty else { return nil }
        guard item.type == "Movie" || item.type == "Series" else { return nil }
        let mediaType = item.type == "Movie" ? "movie" : "tv"
        guard let tmdbId = await searchId(mediaType: mediaType, name: item.Name, year: item.ProductionYear) else { return nil }
        var comps = URLComponents(string: "\(apiBase3)/\(mediaType)/\(tmdbId)/images")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let data = await tmdbData(for: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let posters = obj["posters"] as? [[String: Any]] else { return nil }
        // 无字判定与 fetchPosterURL 一致：iso_639_1 缺失或为 null
        let textless = posters.filter { ($0["iso_639_1"] as? String) == nil }
        guard !textless.isEmpty else {
            // 确认匹配到了作品、只是没有无字海报：记下来免得反复探
            textlessPosterMisses.insert(item.Id)
            return nil
        }
        func width(_ d: [String: Any]) -> Int { (d["width"] as? NSNumber)?.intValue ?? 0 }
        func best(_ list: [[String: Any]]) -> [String: Any]? {
            list.max { a, b in
                if width(a) != width(b) { return width(a) < width(b) }
                return ((a["vote_average"] as? NSNumber)?.doubleValue ?? 0) < ((b["vote_average"] as? NSNumber)?.doubleValue ?? 0)
            }
        }
        let hd = textless.filter { width($0) >= 1000 }
        let chosen = best(hd.isEmpty ? textless : hd)
        guard let path = chosen?["file_path"] as? String,
              let u = URL(string: "https://image.tmdb.org/t/p/original" + path) else { return nil }
        textlessPosterCache[item.Id] = u
        return u
    }

    private var episodeStillCache: [String: URL] = [:]

    /// 单集剧照从 TMDB 拉：按剧名找到剧，再取该季该集的剧照
    func fetchEpisodeStillURL(for item: EmbyItem) async -> URL? {
        if let hit = episodeStillCache[item.Id] { return hit }
        guard !apiKey.isEmpty else { return nil }
        guard item.type == "Episode",
              let seriesName = item.SeriesName, !seriesName.isEmpty,
              let s = item.ParentIndexNumber, let e = item.IndexNumber else { return nil }
        guard let tmdbId = await searchId(mediaType: "tv", name: seriesName, year: nil) else { return nil }
        var comps = URLComponents(string: "\(apiBase3)/tv/\(tmdbId)/season/\(s)/episode/\(e)/images")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let data = await tmdbData(for: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stills = obj["stills"] as? [[String: Any]], !stills.isEmpty else { return nil }
        let best = stills.max { a, b in
            let aw = (a["width"] as? NSNumber)?.intValue ?? 0
            let bw = (b["width"] as? NSNumber)?.intValue ?? 0
            if aw != bw { return aw < bw }
            return ((a["vote_average"] as? NSNumber)?.doubleValue ?? 0) < ((b["vote_average"] as? NSNumber)?.doubleValue ?? 0)
        }
        guard let path = best?["file_path"] as? String,
              let u = URL(string: "https://image.tmdb.org/t/p/w780" + path) else { return nil }
        episodeStillCache[item.Id] = u
        return u
    }

    private var backdropCache: [String: URL] = [:]

    /// High-resolution backdrop from TMDB, matched by title + year
    /// like the credits lookup. Textless entries (iso_639_1 null, no
    /// baked-in title art) win when present; otherwise the best
    /// backdrop overall is used - a title without textless art used
    /// to fall back to the server's image forever. Nil only when
    /// there is no key, no match, or no backdrop at all.
    func fetchBackdropURL(for item: EmbyItem, size: String = "original") async -> URL? {
        let cacheKey = item.Id + "|" + size
        if let hit = backdropCache[cacheKey] { return hit }
        guard !apiKey.isEmpty else { return nil }
        let mediaType = item.type == "Movie" ? "movie" : "tv"
        // 单集条目要用剧名搜：拿单集标题去 TMDB 搜剧基本搜不到，
        // 封面就一直黑（继续观看点进来先拿单集条目渲染的那一下）
        let searchName = (item.type == "Episode" ? item.SeriesName : nil) ?? item.Name
        guard let tmdbId = await searchId(mediaType: mediaType, name: searchName, year: item.ProductionYear) else { return nil }
        var comps = URLComponents(string: "\(apiBase3)/\(mediaType)/\(tmdbId)/images")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let data = await tmdbData(for: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let backs = obj["backdrops"] as? [[String: Any]] else { return nil }
        func widest(_ list: [[String: Any]]) -> [String: Any]? {
            list.max { a, b in
                let aw = (a["width"] as? NSNumber)?.intValue ?? 0
                let bw = (b["width"] as? NSNumber)?.intValue ?? 0
                if aw != bw { return aw < bw }
                return ((a["vote_average"] as? NSNumber)?.doubleValue ?? 0) < ((b["vote_average"] as? NSNumber)?.doubleValue ?? 0)
            }
        }
        let textless = backs.filter { ($0["iso_639_1"] as? String) == nil }
        let best = widest(textless) ?? widest(backs)
        guard let path = best?["file_path"] as? String,
              let u = URL(string: "https://image.tmdb.org/t/p/\(size)" + path) else { return nil }
        backdropCache[cacheKey] = u
        return u
    }

    private func searchId(mediaType: String, name: String, year: Int?) async -> Int? {
        let key = "\(mediaType)|\(name)|\(year.map(String.init) ?? "-")"
        if let hit = searchIdCache[key] { return hit }
        var resolved = await searchOnce(mediaType: mediaType, name: name, year: year)
        // The server sometimes stamps a wrong production year; retry bare.
        if resolved == nil, year != nil {
            resolved = await searchOnce(mediaType: mediaType, name: name, year: nil)
        }
        if let resolved {
            searchIdCache[key] = resolved
            saveSearchCache()
        }
        return resolved
    }

    private func searchOnce(mediaType: String, name: String, year: Int?) async -> Int? {
        var comps = URLComponents(string: "\(apiBase3)/search/\(mediaType)")
        var q = [URLQueryItem(name: "api_key", value: apiKey),
                 URLQueryItem(name: "query", value: name),
                 URLQueryItem(name: "language", value: "zh-CN"),
                 URLQueryItem(name: "include_adult", value: "false")]
        if let year {
            q.append(URLQueryItem(name: mediaType == "movie" ? "year" : "first_air_date_year", value: String(year)))
        }
        comps?.queryItems = q
        guard let url = comps?.url,
              let data = await tmdbData(for: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]],
              let first = results.first else { return nil }
        return (first["id"] as? NSNumber)?.intValue
    }

    private func credits(mediaType: String, tmdbId: Int) async -> [EmbyPerson] {
        var comps = URLComponents(string: "\(apiBase3)/\(mediaType)/\(tmdbId)/credits")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey),
                             URLQueryItem(name: "language", value: "zh-CN")]
        guard let url = comps?.url,
              let data = await tmdbData(for: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        func makePerson(_ d: [String: Any], type: String, role: String?) -> EmbyPerson {
            var p = EmbyPerson(id: nil,
                               name: d["name"] as? String,
                               role: role,
                               type: type,
                               primaryImageTag: nil)
            p.tmdbId = (d["id"] as? NSNumber)?.intValue
            if let path = d["profile_path"] as? String {
                p.remoteImageURL = "https://image.tmdb.org/t/p/w342" + path
            }
            return p
        }
        var out: [EmbyPerson] = []
        if let crew = obj["crew"] as? [[String: Any]] {
            for d in crew where (d["job"] as? String) == "Director" {
                out.append(makePerson(d, type: "Director", role: nil))
            }
        }
        if let cast = obj["cast"] as? [[String: Any]] {
            for d in cast.prefix(18) {
                out.append(makePerson(d, type: "Actor", role: d["character"] as? String))
            }
        }
        return out
    }

    private var stillsCache: [String: [URL]] = [:]

    private var ratingCache: [String: [(region: String, code: String)]] = [:]

    /// Official content ratings from TMDB (movie release_dates /
    /// TV content_ratings), the most useful regions first. Empty
    /// when there is no key, no match, or no rating data at all.
    func fetchContentRatings(for item: EmbyItem) async -> [(region: String, code: String)] {
        if let hit = ratingCache[item.Id] { return hit }
        guard !apiKey.isEmpty else { return [] }
        let mediaType = item.type == "Movie" ? "movie" : "tv"
        guard let tmdbId = await searchId(mediaType: mediaType, name: item.Name, year: item.ProductionYear) else { return [] }
        let endpoint = mediaType == "movie" ? "release_dates" : "content_ratings"
        var comps = URLComponents(string: "\(apiBase3)/\(mediaType)/\(tmdbId)/\(endpoint)")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let data = await tmdbData(for: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]] else { return [] }
        var byRegion: [String: String] = [:]
        for r in results {
            guard let iso = r["iso_3166_1"] as? String else { continue }
            if mediaType == "movie" {
                if let dates = r["release_dates"] as? [[String: Any]] {
                    for d in dates {
                        if let cert = d["certification"] as? String, !cert.isEmpty {
                            byRegion[iso] = cert
                            break
                        }
                    }
                }
            } else if let rating = r["rating"] as? String, !rating.isEmpty {
                byRegion[iso] = rating
            }
        }
        let regionNames: [String: String] = ["US": "美国", "HK": "香港", "TW": "台湾", "GB": "英国", "JP": "日本", "CN": "中国大陆"]
        let picked: [(region: String, code: String)] = ["US", "HK", "TW", "GB", "JP", "CN"].compactMap { iso in
            guard let code = byRegion[iso] else { return nil }
            return (region: regionNames[iso] ?? iso, code: code)
        }
        ratingCache[item.Id] = picked
        return picked
    }

    private var voteCache: [String: Double] = [:]

    /// TMDB's own score (vote_average from the details endpoint).
    func fetchVote(for item: EmbyItem) async -> Double? {
        if let hit = voteCache[item.Id] { return hit }
        guard !apiKey.isEmpty else { return nil }
        let mediaType = item.type == "Movie" ? "movie" : "tv"
        guard let tmdbId = await searchId(mediaType: mediaType, name: item.Name, year: item.ProductionYear) else { return nil }
        var comps = URLComponents(string: "\(apiBase3)/\(mediaType)/\(tmdbId)")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let data = await tmdbData(for: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let v = (obj["vote_average"] as? NSNumber)?.doubleValue, v > 0 else { return nil }
        voteCache[item.Id] = v
        return v
    }

    private var seasonRatingCache: [String: [Int: Double]] = [:]

    /// Per-season scores from TMDB: no season-level score exists,
    /// so each season's rating is the mean of its episodes'
    /// vote_average over episodes that actually have votes.
    func fetchSeasonRatings(for item: EmbyItem, seasons: [Int]) async -> [Int: Double] {
        if let hit = seasonRatingCache[item.Id] { return hit }
        guard !apiKey.isEmpty else { return [:] }
        guard let tmdbId = await searchId(mediaType: "tv", name: item.Name, year: item.ProductionYear) else { return [:] }
        var out: [Int: Double] = [:]
        for season in seasons {
            var comps = URLComponents(string: "\(apiBase3)/tv/\(tmdbId)/season/\(season)")
            comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
            guard let url = comps?.url,
                  let data = await tmdbData(for: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let eps = obj["episodes"] as? [[String: Any]] else { continue }
            let votes = eps.compactMap { ep -> Double? in
                guard let vc = (ep["vote_count"] as? NSNumber)?.intValue, vc > 0,
                      let va = (ep["vote_average"] as? NSNumber)?.doubleValue, va > 0 else { return nil }
                return va
            }
            if !votes.isEmpty {
                out[season] = votes.reduce(0, +) / Double(votes.count)
            }
        }
        seasonRatingCache[item.Id] = out
        return out
    }

    /// Stills for the detail page's stills strip: TMDB backdrops,
    /// best-voted first, capped at 20, w780 renditions.
    func fetchStills(for item: EmbyItem) async -> [URL] {
        if let hit = stillsCache[item.Id] { return hit }
        guard !apiKey.isEmpty else { return [] }
        let mediaType = item.type == "Movie" ? "movie" : "tv"
        guard let tmdbId = await searchId(mediaType: mediaType, name: item.Name, year: item.ProductionYear) else { return [] }
        var comps = URLComponents(string: "\(apiBase3)/\(mediaType)/\(tmdbId)/images")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let data = await tmdbData(for: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let backs = obj["backdrops"] as? [[String: Any]] else { return [] }
        let sorted = backs.sorted { a, b in
            let av = (a["vote_average"] as? NSNumber)?.doubleValue ?? 0
            let bv = (b["vote_average"] as? NSNumber)?.doubleValue ?? 0
            if av != bv { return av > bv }
            return ((a["width"] as? NSNumber)?.intValue ?? 0) > ((b["width"] as? NSNumber)?.intValue ?? 0)
        }
        let urls = sorted.prefix(20).compactMap { d -> URL? in
            guard let p = d["file_path"] as? String else { return nil }
            return URL(string: "https://image.tmdb.org/t/p/w780" + p)
        }
        stillsCache[item.Id] = urls
        return urls
    }

    private var trailerCache: [String: [(name: String, url: String)]] = [:]

    /// Online trailers from TMDB (YouTube): the user's server stores no
    /// trailer files and often no remote-trailer links either, so the
    /// detail page's trailer section is fed from here.
    func fetchTrailers(for item: EmbyItem) async -> [(name: String, url: String)] {
        if let hit = trailerCache[item.Id] { return hit }
        guard !apiKey.isEmpty else { return [] }
        let mediaType = item.type == "Movie" ? "movie" : "tv"
        guard let tmdbId = await searchId(mediaType: mediaType, name: item.Name, year: item.ProductionYear) else { return [] }
        var found = await videos(mediaType: mediaType, tmdbId: tmdbId, language: "zh-CN")
        if found.isEmpty {
            found = await videos(mediaType: mediaType, tmdbId: tmdbId, language: "en-US")
        }
        if found.isEmpty {
            found = await videos(mediaType: mediaType, tmdbId: tmdbId, language: nil)
        }
        trailerCache[item.Id] = found
        return found
    }

    private func videos(mediaType: String, tmdbId: Int, language: String?) async -> [(name: String, url: String)] {
        var comps = URLComponents(string: "\(apiBase3)/\(mediaType)/\(tmdbId)/videos")
        var q = [URLQueryItem(name: "api_key", value: apiKey)]
        if let language { q.append(URLQueryItem(name: "language", value: language)) }
        comps?.queryItems = q
        guard let url = comps?.url,
              let data = await tmdbData(for: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]] else { return [] }
        let usable = results.filter { d in
            (d["site"] as? String) == "YouTube" &&
            ["Trailer", "Teaser"].contains((d["type"] as? String) ?? "") &&
            (d["key"] as? String) != nil
        }
        let sorted = usable.sorted { a, b in
            let at = (a["type"] as? String) == "Trailer" ? 0 : 1
            let bt = (b["type"] as? String) == "Trailer" ? 0 : 1
            if at != bt { return at < bt }
            let ao = (a["official"] as? Bool) == true ? 0 : 1
            let bo = (b["official"] as? Bool) == true ? 0 : 1
            if ao != bo { return ao < bo }
            return ((a["published_at"] as? String) ?? "") > ((b["published_at"] as? String) ?? "")
        }
        return sorted.prefix(6).map { d in
            (name: (d["name"] as? String) ?? "预告片",
             url: "https://www.youtube.com/watch?v=\(d["key"] as? String ?? "")")
        }
    }
}

// MARK: - TheIntroDB (community skip segments)

/// Community skip-segment database (theintrodb.org): volunteers
/// worldwide publish intro / credits timestamps keyed by TMDB id.
/// Reading is public — no API key (a key is only needed to submit
/// timestamps, which the app never does). Queried once per item
/// when playback starts; a miss simply means no auto-skip for
/// that item.
actor IntroDBClient {
    static let shared = IntroDBClient()

    struct Segments {
        var introStart: Double = 0
        var introEnd: Double
        var creditsStart: Double?
    }

    private var cache: [String: Segments?] = [:]

    func segments(tmdbId: Int, season: Int?, episode: Int?, durationMs: Int?) async -> Segments? {
        let key = "\(tmdbId)|\(season ?? -1)|\(episode ?? -1)"
        if let hit = cache[key] { return hit }
        var comps = URLComponents(string: "https://api.theintrodb.org/v3/media")
        var q = [URLQueryItem(name: "tmdb_id", value: String(tmdbId))]
        if let season { q.append(URLQueryItem(name: "season", value: String(season))) }
        if let episode { q.append(URLQueryItem(name: "episode", value: String(episode))) }
        if let durationMs, durationMs > 0 { q.append(URLQueryItem(name: "duration_ms", value: String(durationMs))) }
        comps?.queryItems = q
        var result: Segments?
        if let url = comps?.url {
            var req = URLRequest(url: url)
            req.setValue("Neo iOS", forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                result = Self.parse(obj)
            }
        }
        cache[key] = result
        return result
    }

    /// Raw shape: {"intro": [{"start_ms": null, "end_ms": 90000}],
    /// "credits": [{"start_ms": 1800000, "end_ms": null}]} —
    /// a null start means 0, a null end means "to the end".
    private static func parse(_ obj: [String: Any]) -> Segments? {
        func ms(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        var intro: (Double, Double)?
        if let list = obj["intro"] as? [[String: Any]] {
            for seg in list {
                if let end = ms(seg["end_ms"]), end > 0 {
                    intro = (ms(seg["start_ms"]) ?? 0, end / 1000)
                    break
                }
            }
        }
        var credits: Double?
        if let list = obj["credits"] as? [[String: Any]] {
            for seg in list {
                if let start = ms(seg["start_ms"]), start > 0 {
                    credits = start / 1000
                    break
                }
            }
        }
        guard let intro else { return credits.map { Segments(introEnd: 0, creditsStart: $0) } }
        return Segments(introStart: intro.0, introEnd: intro.1, creditsStart: credits)
    }
}

// MARK: - SkipDB (second segment source)

/// SkipDB (skipdb.tv): the open-data counterpart — crowdsourced
/// intro/outro timestamps keyed by IMDb ID, data published under
/// ODbL so it can never be locked away. Queried only to fill the
/// kinds TheIntroDB left empty (per-kind fallback, TheIntroDB
/// stays primary). Reading needs no key. Its duration parameter
/// (seconds) enables its stream-length-aware timestamp shifting.
actor SkipDBClient {
    static let shared = SkipDBClient()

    private var cache: [String: IntroDBClient.Segments?] = [:]

    func segments(imdbId: String, season: Int?, episode: Int?, durationSec: Int?) async -> IntroDBClient.Segments? {
        let key = "\(imdbId)|\(season ?? -1)|\(episode ?? -1)"
        if let hit = cache[key] { return hit }
        var comps = URLComponents(string: "https://api.skipdb.tv/api/segments")
        var q = [URLQueryItem(name: "imdb_id", value: imdbId)]
        if let season { q.append(URLQueryItem(name: "season", value: String(season))) }
        if let episode { q.append(URLQueryItem(name: "episode", value: String(episode))) }
        if let durationSec, durationSec > 0 { q.append(URLQueryItem(name: "duration", value: String(durationSec))) }
        comps?.queryItems = q
        var result: IntroDBClient.Segments?
        if let url = comps?.url {
            var req = URLRequest(url: url)
            req.setValue("Neo iOS", forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let segs = obj["segments"] as? [String: Any] {
                result = Self.parse(segs)
            }
        }
        cache[key] = result
        return result
    }

    /// Shape: {"intro": {"start_ms": 229500, "end_ms": 246500} | null,
    /// "outro": {"start_ms": 3434000, ...} | null, ...} — the API
    /// returns the single best segment per kind.
    private static func parse(_ segs: [String: Any]) -> IntroDBClient.Segments? {
        func ms(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        var intro: (Double, Double)?
        if let seg = segs["intro"] as? [String: Any],
           let end = ms(seg["end_ms"]), end > 0 {
            intro = ((ms(seg["start_ms"]) ?? 0) / 1000, end / 1000)
        }
        var credits: Double?
        if let seg = segs["outro"] as? [String: Any],
           let start = ms(seg["start_ms"]), start > 0 {
            credits = start / 1000
        }
        if let intro {
            return IntroDBClient.Segments(introStart: intro.0, introEnd: intro.1, creditsStart: credits)
        }
        return credits.map { IntroDBClient.Segments(introEnd: 0, creditsStart: $0) }
    }
}

extension EmbyItem {
    /// Placeholder item for a TMDB-only title (a search hit the
    /// library doesn't have). DetailView's no-resource mode keys
    /// off DetailView.tmdbWork; this item only carries the basic
    /// text fields so the shared blocks (overview, header meta)
    /// render unchanged. Built by decoding minimal JSON — the
    /// struct's only non-optional fields are Id/Name/Type.
    static func tmdbPlaceholder(_ work: TMDBWork) -> EmbyItem {
        var dict: [String: Any] = [
            "Id": "tmdb-\(work.mediaType)-\(work.tmdbId)",
            "Name": work.title,
            "Type": work.mediaType == "tv" ? "Series" : "Movie",
        ]
        if let ov = work.overview { dict["Overview"] = ov }
        if let y = work.year { dict["ProductionYear"] = y }
        if let d = work.date { dict["PremiereDate"] = d }
        let data = try! JSONSerialization.data(withJSONObject: dict)
        return try! JSONDecoder().decode(EmbyItem.self, from: data)
    }
}
