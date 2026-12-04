import SwiftUI
import CryptoKit

/// 图片两级缓存（内存 + 磁盘）：TMDB 封面原图动不动几 MB，
/// AsyncImage 每次进页面都重新下载，慢不说、抖一下就黑屏。
/// 这里把下载过的图落盘到 Caches 目录长期保留、不自动清理，
/// 只有用户在设置里手动点清理才清（他 2026-12-01 定：为的是
/// 减少重复请求和流量），下次进同一部片详情页秒出。
final class ImageCacheStore {
    static let shared = ImageCacheStore()

    private let mem = NSCache<NSURL, UIImage>()
    private let dir: URL
    private let ioQueue = DispatchQueue(label: "imagecache.io")

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("tmdb-images", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        mem.countLimit = 120
    }

    private func diskURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(name)
    }

    /// Memory first, then disk.
    func cachedImage(for url: URL) -> UIImage? {
        if let img = mem.object(forKey: url as NSURL) { return img }
        let f = diskURL(for: url)
        guard let data = try? Data(contentsOf: f),
              let img = UIImage(data: data) else { return nil }
        mem.setObject(img, forKey: url as NSURL)
        return img
    }

    /// In-flight downloads, coalesced by URL and deliberately NOT
    /// children of the calling view's task: a cell's .task is
    /// cancelled by scrolling, navigation and view-identity churn,
    /// and every cancelled load used to take its poster down with
    /// it — his exported log (2026-12-02) showed nothing but
    /// "cancelled" on image.tmdb.org AND his own server alike,
    /// which is why the grid was grey while the network was fine.
    /// Now the download runs to completion on its own, lands in
    /// the caches, and whichever cell is alive picks it up.
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let inFlightLock = NSLock()

    func load(url: URL) async -> UIImage? {
        if let hit = cachedImage(for: url) { return hit }
        let key = url.absoluteString
        // Check-and-store stays atomic under one lock, as before,
        // but via withLock: calling lock()/unlock() directly from
        // an async context warns under Swift 6.
        let task: Task<UIImage?, Never> = inFlightLock.withLock {
            if let existing = inFlight[key] { return existing }
            let t = Task.detached { [self] in
                let img = await download(url)
                inFlightLock.withLock { inFlight[key] = nil }
                return img
            }
            inFlight[key] = t
            return t
        }
        return await task.value
    }

    private func download(_ url: URL) async -> UIImage? {
        if let hit = cachedImage(for: url) { return hit }
        // Failures are PLogged with the real error (his 2026-12-02
        // question "为啥 TMDB 加载失败" was unanswerable: the old
        // try? swallowed every error, so timeouts, TLS failures
        // and 404s all looked identical — a grey cell).
        let data: Data
        do {
            let (d, resp) = try await URLSession.shared.data(from: url)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                ALog.add("img load http=\(http.statusCode) \(url.host ?? "?")")
                return nil
            }
            data = d
        } catch {
            ALog.add("img load failed \(url.host ?? "?"): \(error.localizedDescription)")
            return nil
        }
        guard let img = UIImage(data: data) else {
            ALog.add("img undecodable \(data.count)B \(url.host ?? "?")")
            return nil
        }
        mem.setObject(img, forKey: url as NSURL)
        let f = diskURL(for: url)
        ioQueue.async {
            try? data.write(to: f, options: .atomic)
        }
        return img
    }

    /// Total bytes currently held in the disk tier (the Settings
    /// page shows this as part of its cache size).
    func diskUsage() -> Int64 {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        return files.reduce(Int64(0)) { acc, f in
            acc + Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
    }

    /// Manual clear only (the Settings button): empties both
    /// tiers. Nothing else in the app deletes disk-cached art —
    /// no size cap, no eviction, no clear-on-exit.
    func clearAll() {
        mem.removeAllObjects()
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in files { try? fm.removeItem(at: f) }
        }
    }
}

/// Drop-in replacement for the AsyncImage usage in
/// BackdropImageView: same "image or nothing" rendering, but
/// served from ImageCacheStore when possible.
struct CachedImageView: View {
    let url: URL
    // 主图拉不到时试的兜底图（单集卡退回剧集剧照用）
    var fallbackURL: URL? = nil
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            if let hit = ImageCacheStore.shared.cachedImage(for: url) {
                image = hit
                return
            }
            image = await ImageCacheStore.shared.load(url: url)
            // 主图拉不到（404 等）退兜底图，避免整张卡空白
            // （他 2026-12-01 反馈查看全部页部分剧集图没加载出来）
            if image == nil, let fallbackURL, fallbackURL != url {
                if let hit = ImageCacheStore.shared.cachedImage(for: fallbackURL) {
                    image = hit
                    return
                }
                image = await ImageCacheStore.shared.load(url: fallbackURL)
            }
        }
    }
}

/// AsyncImage-shaped view backed by ImageCacheStore, so every
/// surface that shows remote art (posters, logos, stills, people,
/// episode thumbs) reuses the persistent disk cache instead of
/// going through URLCache and re-downloading on every visit.
struct CachedAsyncImage<Content: View, Placeholder: View>: View {
    let url: URL?
    // Tried when the primary URL fails to load (his 2026-12-02
    // report: a library grid where every TMDB poster failed and
    // the cells stayed grey forever, because the server poster
    // behind them was never attempted). Callers that pass no
    // fallback keep the old single-URL behaviour.
    var fallbackURL: URL? = nil
    let content: (Image) -> Content
    let placeholder: () -> Placeholder

    @State private var image: UIImage?

    init(url: URL?,
         fallbackURL: URL? = nil,
         @ViewBuilder content: @escaping (Image) -> Content,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.fallbackURL = fallbackURL
        self.content = content
        self.placeholder = placeholder
    }

    var body: some View {
        Group {
            if let image {
                content(Image(uiImage: image))
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let hit = ImageCacheStore.shared.cachedImage(for: url) {
                image = hit
                return
            }
            // Keep the current image on screen while the new URL
            // loads, and only fall back to the placeholder when
            // every source failed (his 2026-12-02 report: posters
            // flashed once then went grey — the server poster was
            // already showing when the TMDB URL replaced it, the
            // old code blanked the cell first and the TMDB load
            // then failed). With a fallback set, a failed primary
            // lands on the fallback instead of grey.
            if let loaded = await ImageCacheStore.shared.load(url: url) {
                image = loaded
                return
            }
            if let fallbackURL, fallbackURL != url {
                if let hit = ImageCacheStore.shared.cachedImage(for: fallbackURL) {
                    image = hit
                    return
                }
                if let loaded = await ImageCacheStore.shared.load(url: fallbackURL) {
                    image = loaded
                    return
                }
            }
            image = nil
        }
    }
}
