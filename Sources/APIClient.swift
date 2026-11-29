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

struct EmbyPerson: Decodable, Identifiable {
    let Id: String?
    let Name: String?
    let Role: String?
    let type: String?
    let PrimaryImageTag: String?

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

struct EmbyItem: Decodable, Identifiable {
    let Id: String
    let Name: String
    let type: String

    var id: String { Id }

    enum CodingKeys: String, CodingKey {
        case Id, Name, Overview, RunTimeTicks, SeriesName, SeasonName, SeriesId
        case IndexNumber, ParentIndexNumber, ProductionYear, ImageTags, UserData
        case People, Genres, CommunityRating, DateCreated, BackdropImageTags
        case CollectionType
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
    let DateCreated: String?
    let BackdropImageTags: [String]?
    let Width: Int?
    let Height: Int?

    struct ItemUserData: Decodable {
        let PlaybackPositionTicks: Int64?
        let Played: Bool?
        let PlayedPercentage: Double?
    }

    var resumeTicks: Int64 {
        UserData?.PlaybackPositionTicks ?? 0
    }
}

@MainActor
final class EmbyClient: ObservableObject {
    @Published var server: String = UserDefaults.standard.string(forKey: "emby_server") ?? ""
    @Published var token: String = UserDefaults.standard.string(forKey: "emby_token") ?? ""
    @Published var userId: String = UserDefaults.standard.string(forKey: "emby_userid") ?? ""
    @Published var username: String = UserDefaults.standard.string(forKey: "emby_username") ?? ""

    /// Diagnostic note from the last people fetch: what each endpoint
    /// actually answered, shown in the UI when the cast row stays empty.
    @Published var lastPeopleDiag: String = ""

    /// API base actually in use (server + optional "/emby"), decided at login.
    private(set) var base: String = UserDefaults.standard.string(forKey: "emby_base") ?? ""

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

    func fetchEpisodes(seriesId: String) async throws -> [EmbyItem] {
        let path = "/Shows/\(seriesId)/Episodes?UserId=\(userId)&Fields=Overview&EnableUserData=true"
        let req = makeRequest(path: path)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(ItemsResult.self, from: data).Items
    }

    /// Full single-item detail: People (cast), Genres, rating, backdrop tags.
    func fetchItemDetail(id: String) async throws -> EmbyItem {
        let path = "/Users/\(userId)/Items/\(id)?Fields=Overview,People,Genres&EnableUserData=true"
        let req = makeRequest(path: path)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(EmbyItem.self, from: data)
    }

    /// People-only fetch, tried through several endpoint shapes and parsed
    /// with JSONSerialization on purpose (strict Decodable fails the whole
    /// cast when one person's field has an unexpected type). The first
    /// attempt goes through the list endpoint with an Ids filter, the same
    /// route shape the library lists use. Every attempt records a short
    /// diagnostic note so an empty cast can be traced to what the server
    /// actually answered.
    func fetchPeople(id: String) async -> [EmbyPerson] {
        let attempts: [(label: String, path: String, viaList: Bool)] = [
            ("列表", "/Users/\(userId)/Items?Ids=\(id)&Fields=People,Overview&EnableUserData=true", true),
            ("詳情A", "/Users/\(userId)/Items/\(id)?Fields=People&EnableUserData=true", false),
            ("詳情B", "/Users/\(userId)/Items/\(id)", false),
            ("詳情C", "/Items/\(id)?UserId=\(userId)&Fields=People", false)
        ]
        var notes: [String] = []
        for att in attempts {
            let (people, note) = await fetchPeopleAttempt(path: att.path, viaList: att.viaList)
            notes.append("\(att.label)：\(note)")
            if !people.isEmpty {
                lastPeopleDiag = notes.joined(separator: "；")
                return people
            }
        }
        lastPeopleDiag = notes.joined(separator: "；")
        return []
    }

    private func fetchPeopleAttempt(path: String, viaList: Bool) async -> ([EmbyPerson], String) {
        guard let (data, resp) = try? await URLSession.shared.data(for: makeRequest(path: path)) else {
            return ([], "請求失敗")
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([], "HTTP \(status) 非JSON（\(data.count)字節）")
        }
        var itemObj = obj
        if viaList {
            guard let items = obj["Items"] as? [[String: Any]], let first = items.first else {
                return ([], "HTTP \(status) 列表無此條目")
            }
            itemObj = first
        }
        guard let arr = itemObj["People"] as? [[String: Any]] else {
            let keys = itemObj.keys.sorted().prefix(8).joined(separator: ",")
            return ([], "HTTP \(status) 無People欄位（鍵：\(keys)）")
        }
        let people = arr.compactMap { d -> EmbyPerson? in
            let pid: String?
            if let str = d["Id"] as? String {
                pid = str
            } else if let num = d["Id"] as? NSNumber {
                pid = num.stringValue
            } else {
                pid = nil
            }
            return EmbyPerson(id: pid,
                              name: d["Name"] as? String,
                              role: d["Role"] as? String,
                              type: d["Type"] as? String,
                              primaryImageTag: d["PrimaryImageTag"] as? String)
        }
        return (people, "HTTP \(status) People \(arr.count) 條")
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

    /// Wide banner image: the item's Backdrop when it has one, else its Primary.
    func backdropURL(_ item: EmbyItem, maxWidth: Int = 1920) -> URL? {
        if let tags = item.BackdropImageTags, !tags.isEmpty {
            return URL(string: "\(base)/Items/\(item.Id)/Images/Backdrop?maxWidth=\(maxWidth)&api_key=\(token)")
        }
        return imageURL(item, maxHeight: 800)
    }

    func personImageURL(_ person: EmbyPerson, maxHeight: Int = 200) -> URL? {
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
