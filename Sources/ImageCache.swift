import SwiftUI
import CryptoKit

/// 图片两级缓存（内存 + 磁盘）：TMDB 封面原图动不动几 MB，
/// AsyncImage 每次进页面都重新下载，慢不说、抖一下就黑屏。
/// 这里把下载过的图落盘到 Caches 目录（上限约 250MB，
/// 超了按最久未用删到 200MB），下次进同一部片详情页秒出。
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

    /// Memory first, then disk (a disk hit also refreshes the
    /// file's mtime so the trim keeps recently used art).
    func cachedImage(for url: URL) -> UIImage? {
        if let img = mem.object(forKey: url as NSURL) { return img }
        let f = diskURL(for: url)
        guard let data = try? Data(contentsOf: f),
              let img = UIImage(data: data) else { return nil }
        mem.setObject(img, forKey: url as NSURL)
        try? FileManager.default.setAttributes(
            [.modificationDate: Date()], ofItemAtPath: f.path)
        return img
    }

    func load(url: URL) async -> UIImage? {
        if let hit = cachedImage(for: url) { return hit }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let img = UIImage(data: data) else { return nil }
        mem.setObject(img, forKey: url as NSURL)
        let f = diskURL(for: url)
        ioQueue.async { [weak self] in
            try? data.write(to: f, options: .atomic)
            self?.trim()
        }
        return img
    }

    /// Cap the disk cache at ~250 MB; evict least-recently-used
    /// files down to ~200 MB.
    private func trim() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) else { return }
        var entries: [(url: URL, size: Int, date: Date)] = []
        var total = 0
        for f in files {
            let v = try? f.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = v?.fileSize ?? 0
            total += size
            entries.append((f, size, v?.contentModificationDate ?? .distantPast))
        }
        let cap = 250 * 1024 * 1024
        guard total > cap else { return }
        let target = 200 * 1024 * 1024
        for e in entries.sorted(by: { $0.date < $1.date }) {
            if total <= target { break }
            try? fm.removeItem(at: e.url)
            total -= e.size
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
