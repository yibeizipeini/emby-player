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
    let UserData: ItemUserData?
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
        let PlaybackPositionTicks: Int64?
        let Played: Bool?
        let PlayedPercentage: Double?
        let IsFavorite: Bool?
    }

    var resumeTicks: Int64 {
        UserData?.PlaybackPositionTicks ?? 0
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
        savedServers = list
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

    private func upsertCurrentServer() {
        let entry = SavedServer(id: base + "|" + userId, server: server, base: base,
                                username: username, userId: userId, token: token)
        var list = savedServers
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
        var list = savedServers.filter { $0.id != s.id }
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
                upsertCurrentServer()
                return
            } catch {
                lastError = error
            }
        }
        throw lastError ?? NSError(domain: "EmbyPlayer", code: -1,
                                   userInfo: [NSLocalizedDescriptionKey: "登录失败"])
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

    func fetchEpisodes(seriesId: String) async throws -> [EmbyItem] {
        let path = "/Shows/\(seriesId)/Episodes?UserId=\(userId)&Fields=Overview&EnableUserData=true"
        let req = makeRequest(path: path)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(ItemsResult.self, from: data).Items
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
    func fetchItemDetail(id: String) async throws -> EmbyItem {
        let path = "/Users/\(userId)/Items/\(id)?Fields=Overview,People,Genres,MediaSources,RemoteTrailers&EnableUserData=true"
        let req = makeRequest(path: path)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(EmbyItem.self, from: data)
    }

    // MARK: - Home rows

    func fetchResume(limit: Int = 20) async throws -> [EmbyItem] {
        let path = "/Users/\(userId)/Items/Resume?Limit=\(limit)&Fields=Overview&EnableUserData=true&Recursive=true"
        let req = makeRequest(path: path)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(ItemsResult.self, from: data).Items
    }

    func fetchLatest(types: String, limit: Int = 20) async throws -> [EmbyItem] {
        let path = "/Users/\(userId)/Items?Recursive=true&IncludeItemTypes=\(types)&SortBy=DateCreated&SortOrder=Descending&Limit=\(limit)&Fields=Overview&EnableUserData=true"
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
    /// and KSPlayer/FFmpeg demuxes it locally, so mkv and other containers AVPlayer
    /// cannot handle play as-is. Resume is handled client-side via KSOptions.startPlayTime.
    func directStreamURL(_ item: EmbyItem) -> URL {
        var s = "\(base)/Videos/\(item.Id)/stream"
        s += "?UserId=\(userId)&DeviceId=\(deviceId)&api_key=\(token)&Static=true"
        return URL(string: s)!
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

    func reportPlaying(itemId: String) {
        post(path: "/Sessions/Playing", json: ["ItemId": itemId])
    }

    func reportProgress(itemId: String, positionTicks: Int64, isPaused: Bool) {
        post(path: "/Sessions/Playing/Progress",
             json: ["ItemId": itemId, "PositionTicks": positionTicks, "IsPaused": isPaused, "CanSeek": true])
    }

    func reportStopped(itemId: String, positionTicks: Int64) {
        post(path: "/Sessions/Playing/Stopped",
             json: ["ItemId": itemId, "PositionTicks": positionTicks])
    }

    private func post(path: String, json: [String: Any]) {
        guard let body = try? JSONSerialization.data(withJSONObject: json) else { return }
        let req = makeRequest(path: path, method: "POST", body: body)
        URLSession.shared.dataTask(with: req) { _, _, _ in }.resume()
    }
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

    private var apiKey: String {
        (UserDefaults.standard.string(forKey: "tmdb_api_key") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Checks a candidate key against TMDB's configuration endpoint.
    func verify(key: String) async -> Bool {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty,
              let url = URL(string: "https://api.themoviedb.org/3/configuration?api_key=\(k)") else { return false }
        guard let (_, resp) = try? await URLSession.shared.data(from: url) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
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

    private var logoCache: [String: URL] = [:]

    /// Title logo from TMDB: Chinese artwork first, then English, then
    /// textless/any; the widest entry in the chosen language wins.
    func fetchLogoURL(for item: EmbyItem) async -> URL? {
        if let hit = logoCache[item.Id] { return hit }
        guard !apiKey.isEmpty else { return nil }
        let mediaType = item.type == "Movie" ? "movie" : "tv"
        guard let tmdbId = await searchId(mediaType: mediaType, name: item.Name, year: item.ProductionYear) else { return nil }
        var comps = URLComponents(string: "https://api.themoviedb.org/3/\(mediaType)/\(tmdbId)/images")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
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
    func fetchPosterURL(for item: EmbyItem, size: String = "w500", textless: Bool = false) async -> URL? {
        if let hit = posterCache[item.Id + "|" + size + "|" + (textless ? "t" : "x")] { return hit }
        guard !apiKey.isEmpty else { return nil }
        guard item.type == "Movie" || item.type == "Series" else { return nil }
        let mediaType = item.type == "Movie" ? "movie" : "tv"
        guard let tmdbId = await searchId(mediaType: mediaType, name: item.Name, year: item.ProductionYear) else { return nil }
        var comps = URLComponents(string: "https://api.themoviedb.org/3/\(mediaType)/\(tmdbId)/images")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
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

    private var episodeStillCache: [String: URL] = [:]

    /// 单集剧照从 TMDB 拉：按剧名找到剧，再取该季该集的剧照
    func fetchEpisodeStillURL(for item: EmbyItem) async -> URL? {
        if let hit = episodeStillCache[item.Id] { return hit }
        guard !apiKey.isEmpty else { return nil }
        guard item.type == "Episode",
              let seriesName = item.SeriesName, !seriesName.isEmpty,
              let s = item.ParentIndexNumber, let e = item.IndexNumber else { return nil }
        guard let tmdbId = await searchId(mediaType: "tv", name: seriesName, year: nil) else { return nil }
        var comps = URLComponents(string: "https://api.themoviedb.org/3/tv/\(tmdbId)/season/\(s)/episode/\(e)/images")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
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
        guard let tmdbId = await searchId(mediaType: mediaType, name: item.Name, year: item.ProductionYear) else { return nil }
        var comps = URLComponents(string: "https://api.themoviedb.org/3/\(mediaType)/\(tmdbId)/images")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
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
        if let hit = await searchOnce(mediaType: mediaType, name: name, year: year) {
            return hit
        }
        // The server sometimes stamps a wrong production year; retry bare.
        if year != nil {
            return await searchOnce(mediaType: mediaType, name: name, year: nil)
        }
        return nil
    }

    private func searchOnce(mediaType: String, name: String, year: Int?) async -> Int? {
        var comps = URLComponents(string: "https://api.themoviedb.org/3/search/\(mediaType)")
        var q = [URLQueryItem(name: "api_key", value: apiKey),
                 URLQueryItem(name: "query", value: name),
                 URLQueryItem(name: "language", value: "zh-CN"),
                 URLQueryItem(name: "include_adult", value: "false")]
        if let year {
            q.append(URLQueryItem(name: mediaType == "movie" ? "year" : "first_air_date_year", value: String(year)))
        }
        comps?.queryItems = q
        guard let url = comps?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]],
              let first = results.first else { return nil }
        return (first["id"] as? NSNumber)?.intValue
    }

    private func credits(mediaType: String, tmdbId: Int) async -> [EmbyPerson] {
        var comps = URLComponents(string: "https://api.themoviedb.org/3/\(mediaType)/\(tmdbId)/credits")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey),
                             URLQueryItem(name: "language", value: "zh-CN")]
        guard let url = comps?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        func makePerson(_ d: [String: Any], type: String, role: String?) -> EmbyPerson {
            var p = EmbyPerson(id: nil,
                               name: d["name"] as? String,
                               role: role,
                               type: type,
                               primaryImageTag: nil)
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
        var comps = URLComponents(string: "https://api.themoviedb.org/3/\(mediaType)/\(tmdbId)/\(endpoint)")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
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
        var comps = URLComponents(string: "https://api.themoviedb.org/3/\(mediaType)/\(tmdbId)")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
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
            var comps = URLComponents(string: "https://api.themoviedb.org/3/tv/\(tmdbId)/season/\(season)")
            comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
            guard let url = comps?.url,
                  let (data, _) = try? await URLSession.shared.data(from: url),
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
        var comps = URLComponents(string: "https://api.themoviedb.org/3/\(mediaType)/\(tmdbId)/images")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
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
        var comps = URLComponents(string: "https://api.themoviedb.org/3/\(mediaType)/\(tmdbId)/videos")
        var q = [URLQueryItem(name: "api_key", value: apiKey)]
        if let language { q.append(URLQueryItem(name: "language", value: language)) }
        comps?.queryItems = q
        guard let url = comps?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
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
