import Foundation

// MARK: - Guangya (光鸭云盘) on-device resolution
//
// His call (2026-12-04 23:46, plan B confirmed 23:51): when an
// item's stream is an OpenList /d/ link into his Guangya drive,
// resolve the real download URL on the phone itself, so the CDN
// node is assigned by the PHONE's IP instead of the Hong Kong
// server's. The app logs in with its own SMS flow and keeps its
// own token pair on its own device_id — fully separate from the
// OpenList server's login, because Guangya rotates the refresh
// token on every refresh and two clients sharing one pair
// would keep invalidating each other.
//
// API contract verified against the OpenList GuangYaPan driver
// source and live-tested from the HK server (design doc:
// local-resolve-design.md). Any failure at any step falls back
// to the existing chain (OpenList /d/ -> Emby relay); local
// resolution is strictly an accelerator in front of it.

/// Persistent credentials + device identity for the app's own
/// Guangya login. Tokens live only in UserDefaults on this
/// phone — never in source, never in logs.
nonisolated enum GuangyaStore {
    private static let d = UserDefaults.standard
    private static let deviceKey = "guangya_device_id"
    private static let accessKey = "guangya_access_token"
    private static let refreshKey = "guangya_refresh_token"
    private static let phoneKey = "guangya_phone"

    static var deviceId: String {
        if let v = d.string(forKey: deviceKey), v.count == 32 { return v }
        let v = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        d.set(v, forKey: deviceKey)
        return v
    }

    static var accessToken: String {
        get { d.string(forKey: accessKey) ?? "" }
        set { d.set(newValue, forKey: accessKey) }
    }

    static var refreshToken: String {
        get { d.string(forKey: refreshKey) ?? "" }
        set { d.set(newValue, forKey: refreshKey) }
    }

    static var phone: String {
        get { d.string(forKey: phoneKey) ?? "" }
        set { d.set(newValue, forKey: phoneKey) }
    }

    static var isLoggedIn: Bool { !refreshToken.isEmpty || !accessToken.isEmpty }

    static func clearTokens() {
        d.removeObject(forKey: accessKey)
        d.removeObject(forKey: refreshKey)
    }
}

/// Synchronous, lock-guarded caches. The signed-URL cache must
/// be readable synchronously because the player's playURL is a
/// computed property; the id caches are persisted so a cold
/// start still resolves in a single API call.
nonisolated enum GuangyaCache {
    private static let lock = NSLock()
    private static var signed: [String: (url: URL, issuedAt: Date)] = [:]
    private static let folderKey = "guangya_folder_ids"
    private static let fileKey = "guangya_file_ids"
    /// Server says a signed URL lives 6 h (urlDuration 21600);
    /// stop trusting ours at 5 h to keep a safety margin.
    private static let signedTTL: TimeInterval = 5 * 3600

    private static func loadDict(_ key: String) -> [String: String] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
    }

    static func folderId(forPrefix prefix: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return loadDict(folderKey)[prefix]
    }

    static func setFolderId(_ id: String, forPrefix prefix: String) {
        lock.lock(); defer { lock.unlock() }
        var all = loadDict(folderKey)
        all[prefix] = id
        UserDefaults.standard.set(all, forKey: folderKey)
    }

    static func fileId(forPath path: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return loadDict(fileKey)[path]
    }

    static func setFileId(_ id: String, forPath path: String) {
        lock.lock(); defer { lock.unlock() }
        var all = loadDict(fileKey)
        all[path] = id
        UserDefaults.standard.set(all, forKey: fileKey)
    }

    /// Drop the cached id for a path prefix and everything
    /// under it (a rename/move invalidates the whole subtree),
    /// plus the file entry and signed URL for the exact path.
    static func invalidate(prefix: String, exactPath: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        var folders = loadDict(folderKey)
        for k in Array(folders.keys) where k == prefix || k.hasPrefix(prefix + "/") {
            folders[k] = nil
        }
        UserDefaults.standard.set(folders, forKey: folderKey)
        if let exactPath {
            var files = loadDict(fileKey)
            files[exactPath] = nil
            UserDefaults.standard.set(files, forKey: fileKey)
            signed[exactPath] = nil
        }
    }

    static func storeSigned(url: URL, forPath path: String) {
        lock.lock(); defer { lock.unlock() }
        signed[path] = (url, Date())
    }

    static func signedURL(forPath path: String) -> URL? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = signed[path],
              Date().timeIntervalSince(entry.issuedAt) < signedTTL else { return nil }
        return entry.url
    }

    static func invalidateSigned(forPath path: String) {
        lock.lock(); defer { lock.unlock() }
        signed[path] = nil
    }

    static func clearAll() {
        lock.lock(); defer { lock.unlock() }
        signed = [:]
        UserDefaults.standard.removeObject(forKey: folderKey)
        UserDefaults.standard.removeObject(forKey: fileKey)
    }
}

struct GuangyaError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private struct GYEntry {
    let fileId: String
    let name: String
    let isFolder: Bool
}

/// The Guangya API client + resolver. An actor so token refresh
/// and the per-endpoint 500 ms throttle stay serialized.
actor GuangyaService {
    static let shared = GuangyaService()

    private let clientId = "aMe_SVSlkrbQXpUT"  // public client constant (open-source driver), not a secret
    private let accountBase = "https://account.guangyapan.com"
    private let apiBase = "https://api.guangyapan.com"

    private var captchaToken = ""
    private var verificationId = ""
    /// Set when a refresh fails: stop trying local resolution
    /// for the rest of this app session instead of hammering
    /// the account endpoint on every play tap.
    private var apiDisabled = false
    private var lastListAt = Date.distantPast
    private var lastDownloadAt = Date.distantPast

    // MARK: phone normalization (mirrors the driver's rules)

    private func e164(_ raw: String) -> String {
        var digits = raw.filter { $0.isNumber }
        if digits.hasPrefix("86"), digits.count > 11 { digits.removeFirst(2) }
        return "+86 " + digits
    }

    // MARK: raw HTTP

    private func accountHeaders(extra: [String: String] = [:]) -> [String: String] {
        var h: [String: String] = [
            "Accept": "application/json, text/plain, */*",
            "Content-Type": "application/json",
            "X-Client-Id": clientId,
            "X-Client-Version": "0.0.1",
            "X-Device-Id": GuangyaStore.deviceId,
            "X-Device-Sign": "wdi10." + GuangyaStore.deviceId,
            "X-Device-Model": "chrome%2F147.0.0.0",
            "X-Device-Name": "PC-Chrome",
            "X-OS-Version": "MacIntel",
            "X-Platform-Version": "1",
            "X-Protocol-Version": "301",
            "X-SDK-Version": "9.0.2",
            "X-Net-Work-Type": "NONE",
            "X-Provider-Name": "NONE",
        ]
        for (k, v) in extra { h[k] = v }
        return h
    }

    private func postJSON(base: String, path: String,
                          headers: [String: String],
                          body: [String: Any]) async throws -> (Int, [String: Any]) {
        var req = URLRequest(url: URL(string: base + path)!)
        req.httpMethod = "POST"
        req.timeoutInterval = 6
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return (status, json)
    }

    private func serverError(_ json: [String: Any], fallback: String) -> GuangyaError {
        let desc = (json["error_description"] as? String) ?? ""
        let err = (json["error"] as? String) ?? ""
        let msg = !desc.isEmpty ? desc : (!err.isEmpty ? err : fallback)
        return GuangyaError(message: msg)
    }

    // MARK: SMS login (plan B: the app's own token pair)

    private func ensureCaptcha(phoneE164: String, force: Bool) async throws {
        if !force, !captchaToken.isEmpty { return }
        let (_, json) = try await postJSON(
            base: accountBase, path: "/v1/shield/captcha/init",
            headers: accountHeaders(),
            body: ["client_id": clientId,
                   "action": "POST:/v1/auth/verification",
                   "device_id": GuangyaStore.deviceId,
                   "meta": ["username": phoneE164,
                            "phone_number": phoneE164,
                            "VERIFICATION_PHONE": phoneE164]])
        guard let token = json["captcha_token"] as? String, !token.isEmpty else {
            throw serverError(json, fallback: "验证码初始化失败")
        }
        captchaToken = token
    }

    /// Step 1+2: captcha init, then ask the account service to
    /// text the SMS code. Mirrors the driver, including the
    /// one captcha-refresh retry on an expired captcha token.
    func sendSMSCode(phone rawPhone: String) async throws {
        let phone = e164(rawPhone)
        try await ensureCaptcha(phoneE164: phone, force: false)
        do {
            verificationId = try await requestVerification(phoneE164: phone)
        } catch let e as GuangyaError
        where e.message.contains("captcha_invalid") || e.message.contains("captcha_token expired") {
            try await ensureCaptcha(phoneE164: phone, force: true)
            verificationId = try await requestVerification(phoneE164: phone)
        }
        GuangyaStore.phone = rawPhone
    }

    private func requestVerification(phoneE164: String) async throws -> String {
        let (_, json) = try await postJSON(
            base: accountBase, path: "/v1/auth/verification",
            headers: accountHeaders(extra: ["X-Captcha-Token": captchaToken]),
            body: ["phone_number": phoneE164, "target": "ANY", "client_id": clientId])
        guard let vid = json["verification_id"] as? String, !vid.isEmpty else {
            throw serverError(json, fallback: "验证码发送失败")
        }
        return vid
    }

    /// Step 3+4: verify the code, then sign in. On success the
    /// fresh token pair replaces whatever the app held before.
    func signIn(phone rawPhone: String, code: String) async throws {
        let phone = e164(rawPhone)
        guard !verificationId.isEmpty else {
            throw GuangyaError(message: "请先获取验证码")
        }
        let (_, vjson) = try await postJSON(
            base: accountBase, path: "/v1/auth/verification/verify",
            headers: accountHeaders(),
            body: ["verification_id": verificationId,
                   "verification_code": code,
                   "client_id": clientId])
        guard let vtoken = vjson["verification_token"] as? String, !vtoken.isEmpty else {
            throw serverError(vjson, fallback: "验证码不正确")
        }
        let (_, sjson) = try await postJSON(
            base: accountBase, path: "/v1/auth/signin",
            headers: accountHeaders(),
            body: ["verification_code": code,
                   "verification_token": vtoken,
                   "username": phone,
                   "client_id": clientId])
        guard let at = sjson["access_token"] as? String, !at.isEmpty else {
            throw serverError(sjson, fallback: "登录失败")
        }
        GuangyaStore.accessToken = at
        if let rt = sjson["refresh_token"] as? String, !rt.isEmpty {
            GuangyaStore.refreshToken = rt
        }
        GuangyaStore.phone = rawPhone
        verificationId = ""
        apiDisabled = false
        PLog.add(.player, "guangya signed in (app token pair)")
    }

    func logout() {
        GuangyaStore.clearTokens()
        GuangyaCache.clearAll()
        captchaToken = ""
        verificationId = ""
        apiDisabled = false
        PLog.add(.player, "guangya signed out")
    }

    // MARK: token refresh

    /// Refresh rotates the pair: whatever comes back replaces
    /// BOTH stored values, immediately (same rule the driver
    /// follows with its storage write-back).
    private func refresh() async -> Bool {
        let rt = GuangyaStore.refreshToken
        guard !rt.isEmpty else { return false }
        guard let (_, json) = try? await postJSON(
            base: accountBase, path: "/v1/auth/token",
            headers: accountHeaders(),
            body: ["client_id": clientId,
                   "grant_type": "refresh_token",
                   "refresh_token": rt]),
              let at = json["access_token"] as? String, !at.isEmpty else {
            apiDisabled = true
            PLog.error(.player, "guangya token refresh failed; local resolve disabled this session")
            return false
        }
        GuangyaStore.accessToken = at
        if let newRt = json["refresh_token"] as? String, !newRt.isEmpty {
            GuangyaStore.refreshToken = newRt
        }
        return true
    }

    // MARK: business API (list + download URL)

    // (No inout parameter: actor-isolated properties cannot be
    // passed inout to an async call — that was the v2.116 first
    // build's compile error. Two fixed helpers instead.)
    private func throttleList() async {
        let wait = 0.5 - Date().timeIntervalSince(lastListAt)
        if wait > 0 {
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
        lastListAt = Date()
    }

    private func throttleDownload() async {
        let wait = 0.5 - Date().timeIntervalSince(lastDownloadAt)
        if wait > 0 {
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
        lastDownloadAt = Date()
    }

    /// One business-domain call with the driver's recovery:
    /// 401/403 -> refresh once -> retry the call once.
    private func apiPOST(path: String, body: [String: Any],
                         retried: Bool = false) async throws -> [String: Any] {
        let headers: [String: String] = [
            "Accept": "application/json, text/plain, */*",
            "Content-Type": "application/json",
            "Did": GuangyaStore.deviceId,
            "Dt": "4",
            "Authorization": "Bearer " + GuangyaStore.accessToken,
        ]
        let (status, json) = try await postJSON(base: apiBase, path: path,
                                                headers: headers, body: body)
        if (status == 401 || status == 403), !retried {
            if await refresh() {
                return try await apiPOST(path: path, body: body, retried: true)
            }
            throw GuangyaError(message: "登录已过期")
        }
        // Success is judged by msg (empty or "success"), never
        // by the code field — live responses carry code: null.
        let msg = (json["msg"] as? String) ?? ""
        guard msg.isEmpty || msg.lowercased() == "success" else {
            throw GuangyaError(message: msg)
        }
        return json
    }

    private func listFolder(parentId: String) async throws -> [GYEntry] {
        var entries: [GYEntry] = []
        var page = 0
        while true {
            await throttleList()
            let json = try await apiPOST(
                path: "/nd.bizuserres.s/v1/file/get_file_list",
                body: ["parentId": parentId, "page": page, "pageSize": 100,
                       "orderBy": 3, "sortType": 1])
            let data = (json["data"] as? [String: Any]) ?? [:]
            let list = (data["list"] as? [[String: Any]]) ?? []
            for row in list {
                guard let name = row["fileName"] as? String else { continue }
                let fid: String
                if let s = row["fileId"] as? String { fid = s }
                else if let n = row["fileId"] as? NSNumber { fid = n.stringValue }
                else { continue }
                let resType = (row["resType"] as? NSNumber)?.intValue ?? 0
                entries.append(GYEntry(fileId: fid, name: name, isFolder: resType == 2))
            }
            let total = (data["total"] as? NSNumber)?.intValue ?? entries.count
            if list.count < 100 || entries.count >= total { break }
            page += 1
        }
        return entries
    }

    private func downloadURL(fileId: String) async throws -> URL {
        await throttleDownload()
        let json = try await apiPOST(
            path: "/nd.bizuserres.s/v1/get_res_download_url",
            body: ["fileId": fileId])
        let data = (json["data"] as? [String: Any]) ?? [:]
        let s = ((data["signedURL"] as? String) ?? "").isEmpty
            ? ((data["downloadUrl"] as? String) ?? "")
            : (data["signedURL"] as? String ?? "")
        guard let url = URL(string: s) else {
            throw GuangyaError(message: "下载地址为空")
        }
        return url
    }

    // MARK: resolution

    /// Walk root -> folders -> file, matching names EXACTLY
    /// (file names carry full-width characters; any Unicode
    /// normalization would miss them). Cached ids are trusted
    /// first; a miss clears that subtree and re-walks once.
    private func findFileId(components: [String], deadline: Date) async throws -> String {
        let fullPath = components.joined(separator: "/")
        if let cached = GuangyaCache.fileId(forPath: fullPath) { return cached }
        var retried = false
        while true {
            do {
                var parentId = ""
                var prefix = ""
                for folder in components.dropLast() {
                    prefix = prefix.isEmpty ? folder : prefix + "/" + folder
                    if let cached = GuangyaCache.folderId(forPrefix: prefix) {
                        parentId = cached
                        continue
                    }
                    guard Date() < deadline else { throw GuangyaError(message: "解析超时") }
                    let entries = try await listFolder(parentId: parentId)
                    guard let hit = entries.first(where: { $0.isFolder && $0.name == folder }) else {
                        throw GuangyaError(message: "找不到文件夹")
                    }
                    GuangyaCache.setFolderId(hit.fileId, forPrefix: prefix)
                    parentId = hit.fileId
                }
                guard Date() < deadline else { throw GuangyaError(message: "解析超时") }
                let entries = try await listFolder(parentId: parentId)
                guard let file = entries.first(where: { !$0.isFolder && $0.name == components.last }) else {
                    throw GuangyaError(message: "找不到文件")
                }
                GuangyaCache.setFileId(file.fileId, forPath: fullPath)
                return file.fileId
            } catch let e as GuangyaError where !retried && e.message.hasPrefix("找不到") {
                // A rename/move poisons cached ids: drop the
                // whole subtree and walk fresh, once.
                retried = true
                GuangyaCache.invalidate(prefix: components.first ?? "", exactPath: fullPath)
                continue
            }
        }
    }

    /// Resolve a full path ("微风/<剧名>/<文件>") to a signed
    /// download URL, or nil when any step fails — the caller
    /// then uses the existing chain. Overall budget ~3 s of
    /// API time; the signed-URL cache makes warm resolves free.
    func resolve(path components: [String]) async -> URL? {
        guard !apiDisabled, GuangyaStore.isLoggedIn, components.count >= 2 else { return nil }
        let fullPath = components.joined(separator: "/")
        if let cached = GuangyaCache.signedURL(forPath: fullPath) { return cached }
        let deadline = Date().addingTimeInterval(3)
        do {
            var fileId = try await findFileId(components: components, deadline: deadline)
            do {
                let url = try await downloadURL(fileId: fileId)
                GuangyaCache.storeSigned(url: url, forPath: fullPath)
                PLog.add(.player, "guangya resolved host=\(url.host ?? "?") path=\(components.last ?? "")")
                return url
            } catch {
                // The cached file id may be stale (file replaced
                // under the same name): drop it, re-walk, retry once.
                GuangyaCache.invalidate(prefix: components.first ?? "", exactPath: fullPath)
                fileId = try await findFileId(components: components, deadline: deadline)
                let url = try await downloadURL(fileId: fileId)
                GuangyaCache.storeSigned(url: url, forPath: fullPath)
                PLog.add(.player, "guangya resolved after id rewalk host=\(url.host ?? "?")")
                return url
            }
        } catch {
            PLog.error(.player, "guangya resolve failed: \(error.localizedDescription)")
            return nil
        }
    }
}

/// Entry points used by the player and settings UI.
nonisolated enum GuangyaResolver {
    /// The one host whose /d/ links this resolver understands.
    private static let openListHost = "ol.yibeizipeini.eu.org"

    /// Extract the Guangya path components from an OpenList
    /// /d/ URL, or nil when the URL is not a Guangya link.
    /// URL.path is already percent-decoded exactly once, which
    /// is precisely what the exact-name matching needs.
    static func pathComponents(fromDirectURL url: URL?) -> [String]? {
        guard let url, url.host == openListHost else { return nil }
        let prefix = "/d/guangya/"
        guard url.path.hasPrefix(prefix) else { return nil }
        let rest = String(url.path.dropFirst(prefix.count))
        let parts = rest.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        return parts.count >= 2 ? parts : nil
    }

    /// Synchronous cache read for the player's playURL.
    static func cachedURL(forDirectURL url: URL?) -> URL? {
        guard let parts = url.flatMap({ pathComponents(fromDirectURL: $0) }) else { return nil }
        return GuangyaCache.signedURL(forPath: parts.joined(separator: "/"))
    }

    static func invalidate(directURL url: URL?) {
        guard let parts = url.flatMap({ pathComponents(fromDirectURL: $0) }) else { return }
        GuangyaCache.invalidateSigned(forPath: parts.joined(separator: "/"))
    }

    /// Async resolve for a direct URL; safe to call for any
    /// item — non-Guangya links and logged-out state return nil
    /// immediately.
    static func resolve(directURL url: URL?) async -> URL? {
        guard let url, let parts = pathComponents(fromDirectURL: url) else { return nil }
        return await GuangyaService.shared.resolve(path: parts)
    }
}
