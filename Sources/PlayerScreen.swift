import SwiftUI
import UIKit
import AVFoundation
import AVKit
import MediaPlayer

/// Reference box for playback position, written by the engine's onPlay callback
/// (which fires on the main actor from the layer delegate) and read by the
/// progress timer / stop reporting.
final class PlaybackProgressBox {
    var seconds: Double = 0
    var total: Double = 0
    var buffered: Double = 0
    var stoppedReported = false
    /// 本次打开的起始位置（续播点，秒）与「是否见过真实位置」：
    /// 冷启动要 2~3 秒，刚打开就关掉时 mpv 还没吐出位置，
    /// box.seconds 与 live 位置都是 0——2026-12-04 他复开
    /// 《Doctor X》第 9 集、2 秒后关掉，stopped 报了 0，把
    /// 上一次停在 12:44 的进度整个冲掉（服务器日志实锤）。
    /// 没见过真实位置就退出时，stopped 改用起始位置报，
    /// 书签不倒退。
    var startSeconds: Double = 0
    var sawPosition = false
    /// PlaySessionId from the item's PlaybackInfo, fetched when
    /// playback starts; progress/stopped reports carry it so the
    /// server can match the report to a real playback session
    /// (bare ItemId-only reports are the prime suspect for his
    /// "watched 10 minutes, Continue Watching didn't move" —
    /// this relay server already 404s other standard writes).
    var playSessionId: String?
    /// The in-flight session fetch: reports are sequenced
    /// BEHIND it (his 2026-12-03 00:07 log: every report raced
    /// ahead of the fetch and came back http=400/404, while the
    /// fetch itself always landed http=200 got=true).
    var sessionTask: Task<String?, Never>?
}

/// In-app playback diagnostic log: no computer needed. Records taps,
/// control visibility, player state and track loads so a controls or
/// subtitle failure can be diagnosed from evidence instead of guesses.
/// Exported from Settings -> 诊断日志 (as the player log;
/// non-playback events live in ALog below, exported separately).
enum PLog {
    private static let key = "player_debug_log"

    enum Cat: String {
        case player = "PLAYER"
        case ui = "UI"
        case gesture = "GESTURE"
        case tracks = "TRACKS"
        case episodes = "EPISODES"
    }

    static func add(_ cat: Cat, _ msg: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        var old = UserDefaults.standard.string(forKey: key) ?? ""
        old += "[\(f.string(from: Date()))] [\(cat.rawValue)] \(msg)\n"
        if old.count > 60_000 { old = String(old.suffix(60_000)) }
        UserDefaults.standard.set(old, forKey: key)
    }

    /// A genuine failure entry (not routine tracing): logging it
    /// also triggers an automatic upload of both logs to his
    /// server (his call 2026-12-02), so the evidence is already
    /// there when he reports a problem.
    static func error(_ cat: Cat, _ msg: String) {
        add(cat, msg)
        LogUploader.uploadOnError()
    }

    static func text() -> String {
        UserDefaults.standard.string(forKey: key) ?? ""
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

/// App-wide diagnostic log, kept apart from the player log at his
/// request (2026-12-02): everything that is not playback — image
/// loads, app-level failures — lands here, so a playback problem
/// can be exported without the app noise and vice versa.
/// Exported from Settings -> 诊断日志.
enum ALog {
    private static let key = "app_debug_log"

    static func add(_ msg: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        var old = UserDefaults.standard.string(forKey: key) ?? ""
        old += "[\(f.string(from: Date()))] [APP] \(msg)\n"
        if old.count > 60_000 { old = String(old.suffix(60_000)) }
        UserDefaults.standard.set(old, forKey: key)
        // Every ALog entry is an app-side failure by design, so
        // each one is an upload trigger (throttled in LogUploader).
        LogUploader.uploadOnError()
    }

    static func text() -> String {
        UserDefaults.standard.string(forKey: key) ?? ""
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

/// Uploads both logs to his own server (his idea, 2026-12-02) so he
/// never has to export and send files by hand: the receiver lives
/// on the canteen box under /neologs/, and Muse pulls the files
/// from there over SSH. The shared token is NOT in the source (the
/// repo is public): he pastes it once into Settings, it stays in
/// UserDefaults like the TMDB key.
enum LogUploader {
    static func upload(token: String) async -> Bool {
        guard !token.isEmpty,
              let url = URL(string: "https://neo.yibeizipeini.eu.org/upload") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(token, forHTTPHeaderField: "X-Log-Token")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = ["player": PLog.text(), "app": ALog.text()]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard req.httpBody != nil else { return false }
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
        return true
    }

    /// Error-triggered auto upload (his call 2026-12-02): a
    /// playback or app error landing in either log pushes both
    /// logs to his server on its own. Uses the token he pasted
    /// into Settings (no token, no upload). Throttled to once
    /// per 5 minutes so an error burst — a grid of posters all
    /// failing at once — does not flood the server, and delayed
    /// a few seconds so the triggering entry itself is included.
    private static var lastAutoUpload = Date.distantPast
    static func uploadOnError() {
        let token = (UserDefaults.standard.string(forKey: "log_upload_token") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        let now = Date()
        guard now.timeIntervalSince(lastAutoUpload) > 300 else { return }
        lastAutoUpload = now
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            _ = await upload(token: token)
        }
    }
}

/// Minimal stored (uncompressed) ZIP writer: just enough to pack
/// the two .log files into one shareable bundle (his ask,
/// 2026-12-02: settings show one log entry, sharing packs both
/// files automatically). No dependency, deterministic layout.
enum ZipStore {
    private static func le16(_ v: UInt16) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]
    }
    private static func le32(_ v: UInt32) -> [UInt8] {
        (0..<4).map { UInt8((v >> UInt32(8 * $0)) & 0xFF) }
    }
    private static let crcTable: [UInt32] = (0...255).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
        return c
    }
    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in data { crc = crcTable[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
    static func zip(files: [(name: String, data: Data)]) -> Data {
        var out = Data()
        var central = Data()
        for f in files {
            let nameData = Data(f.name.utf8)
            let crc = crc32(f.data)
            let size = UInt32(f.data.count)
            let offset = UInt32(out.count)
            var lh = Data()
            lh.append(contentsOf: le32(0x04034b50))
            lh.append(contentsOf: le16(20))
            lh.append(contentsOf: le16(0x0800))
            lh.append(contentsOf: le16(0))
            lh.append(contentsOf: le16(0))
            lh.append(contentsOf: le16(0))
            lh.append(contentsOf: le32(crc))
            lh.append(contentsOf: le32(size))
            lh.append(contentsOf: le32(size))
            lh.append(contentsOf: le16(UInt16(nameData.count)))
            lh.append(contentsOf: le16(0))
            out.append(lh)
            out.append(nameData)
            out.append(f.data)
            var cd = Data()
            cd.append(contentsOf: le32(0x02014b50))
            cd.append(contentsOf: le16(20))
            cd.append(contentsOf: le16(20))
            cd.append(contentsOf: le16(0x0800))
            cd.append(contentsOf: le16(0))
            cd.append(contentsOf: le16(0))
            cd.append(contentsOf: le16(0))
            cd.append(contentsOf: le32(crc))
            cd.append(contentsOf: le32(size))
            cd.append(contentsOf: le32(size))
            cd.append(contentsOf: le16(UInt16(nameData.count)))
            cd.append(contentsOf: le16(0))
            cd.append(contentsOf: le16(0))
            cd.append(contentsOf: le16(0))
            cd.append(contentsOf: le16(0))
            cd.append(contentsOf: le32(0))
            cd.append(contentsOf: le32(offset))
            central.append(cd)
            central.append(nameData)
        }
        let cdStart = UInt32(out.count)
        out.append(central)
        var eocd = Data()
        eocd.append(contentsOf: le32(0x06054b50))
        eocd.append(contentsOf: le16(0))
        eocd.append(contentsOf: le16(0))
        eocd.append(contentsOf: le16(UInt16(files.count)))
        eocd.append(contentsOf: le16(UInt16(files.count)))
        eocd.append(contentsOf: le32(UInt32(central.count)))
        eocd.append(contentsOf: le32(cdStart))
        eocd.append(contentsOf: le16(0))
        out.append(eocd)
        return out
    }
}

/// 片头片尾数据的本地缓存（UserDefaults）：键＝条目 Id＋时长
/// （换个剪辑版本时长就变、自动失效）。有数据的存一周，社区
/// 库未命中的存一天。
private enum SkipSegmentsCache {
    struct Entry: Codable {
        var introStart: Double?
        var introEnd: Double?
        var creditsStart: Double?
        var fetchedAt: Double
    }

    private static let key = "skip_segments_cache_v1"

    static func get(_ id: String) -> (intro: (start: Double, end: Double)?, credits: Double?)? {
        guard let e = all()[id] else { return nil }
        let hasData = (e.introEnd ?? 0) > 0 || e.creditsStart != nil
        let ttl: Double = hasData ? 7 * 24 * 3600 : 24 * 3600
        guard Date().timeIntervalSince1970 - e.fetchedAt < ttl else { return nil }
        var intro: (start: Double, end: Double)?
        if let s = e.introStart, let en = e.introEnd, en > 0 { intro = (s, en) }
        return (intro, e.creditsStart)
    }

    static func set(_ id: String, intro: (start: Double, end: Double)?, credits: Double?) {
        var dict = all()
        dict[id] = Entry(introStart: intro?.start, introEnd: intro?.end,
                         creditsStart: credits,
                         fetchedAt: Date().timeIntervalSince1970)
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private static func all() -> [String: Entry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let dict = try? JSONDecoder().decode([String: Entry].self, from: data)
        else { return [:] }
        return dict
    }
}

/// Mini equalizer for the now-playing badge (he picked it
/// 2026-12-04 22:16: three little bars bouncing beside the
/// text). Each bar runs its own repeating ease-in-out between
/// its low and high height with a different period, so the
/// trio never syncs into a mechanical up-down. Only the one
/// playing row ever shows it, so the animation cost is nil.
private struct PlayingBars: View {
    @State private var on = false
    private let ranges: [(low: CGFloat, high: CGFloat, period: Double)] = [
        (3, 7, 0.34), (5, 8.5, 0.27), (2.5, 6, 0.41)
    ]

    var body: some View {
        HStack(alignment: .center, spacing: 1.2) {
            ForEach(0..<3, id: \.self) { i in
                Capsule()
                    .fill(Color.white)
                    .frame(width: 1.6, height: on ? ranges[i].high : ranges[i].low)
                    .animation(.easeInOut(duration: ranges[i].period).repeatForever(autoreverses: true), value: on)
            }
        }
        .frame(height: 8.5)
        .onAppear { on = true }
    }
}

struct PlayerScreen: View {
    @EnvironmentObject var client: EmbyClient
    @Environment(\.dismiss) private var dismiss
    let item: EmbyItem

    @StateObject private var coordinator: MPVPlayerView.Coordinator
    @StateObject private var progress = PlaybackProgressBoxWrapper()
    // Timers are created inline at the .onReceive sites: storing
    // the autoconnect publishers as properties warned under the
    // iOS 27 SDK (generic/Publishers misuse diagnostics).

    /// UIScreen.main is deprecated; the screen comes from the
    /// window scene now. Single-scene app, so the first scene's
    /// screen is the same display as ever.
    private var sceneScreen: UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen
    }

    // Custom chrome state: every control is ours, rendered in liquid glass
    // over the bare MPVPlayerView (video only, no built-in toolbar).
    @State private var playerState: MPVPlayerState = .initialized
    /// Direct-link playback safety net (2026-12-03): if the
    /// remote direct URL fails BEFORE the first ready frame,
    /// retry that one item through the Emby relay URL. Keyed by
    /// item id so episode switches start clean on direct again.
    @State private var relayFallbackItemId: String?
    /// 预解析回退标记：缓存的最终 CDN 地址在出画前失败时，先
    /// 退回源 /d/ 链重试（并清掉那条缓存），源链再失败才走
    /// 上面的转发回退。同样按条目 id 记，换集自动干净。
    @State private var resolvedFallbackItemId: String?
    /// 光鸭本地解析的回退与定案标记（按条目 id 记）：本地要来
    /// 的地址在出画前失败就作废退回现有链路；解析必须在出画
    /// 前定案才置 localURLItemId，置位后本集地址恒定不翻链，
    /// 出画后才解析完的只入缓存供下次用。
    @State private var localFallbackItemId: String?
    @State private var localURLItemId: String?
    @State private var readyItemId: String?
    @State private var currentTime: Double = 0
    @State private var totalTime: Double = 0
    @State private var bufferedTime: Double = 0
    @State private var sliderValue: Double = 0
    @State private var isSeeking = false
    @State private var showControls = true
    @State private var systemVolume: Float = AVAudioSession.sharedInstance().outputVolume
    @State private var volumeObservation: NSKeyValueObservation?
    @State private var volumeHudGen = 0
    @State private var showOverview = false
    @State private var currentItem: EmbyItem
    @State private var showEpisodes = false
    @State private var showMore = false
    // 0 适应（等比完整）/ 1 填充（等比铺满裁切）/ 2 拉伸（铺满变形），点按钮循环切换
    @AppStorage("video_scale_mode") private var scaleMode = 0
    // Status-pill visibility switches (his 2026-12-05 ask):
    // Settings → 播放 toggles each of speed / clock / battery.
    @AppStorage("player_show_speed") private var showSpeed = true
    @AppStorage("player_show_clock") private var showClock = true
    @AppStorage("player_show_battery") private var showBattery = true
    @State private var showSubtitles = false
    @State private var showAudio = false
    @State private var showSubtitleSettings = false
    // 字幕设置面板的二级页：nil = 主页；0/1/2 = 字体/描边/阴影颜色页
    // （他 2026-12-01 定的：选颜色不要弹全屏 sheet，就在面板里翻页）
    @State private var subColorTarget: Int? = nil
    @AppStorage("sub_font_size") private var subFontSize: Double = 16
    @AppStorage("sub_bold") private var subBold: Bool = true
    @AppStorage("sub_color") private var subColor: String = "#FFFFFF"
    @AppStorage("sub_opacity") private var subOpacity: Double = 1.0
    @AppStorage("sub_outline") private var subOutline: Bool = true
    @AppStorage("sub_outline_color") private var subOutlineColor: String = "#000000"
    @AppStorage("sub_outline_opacity") private var subOutlineOpacity: Double = 1.0
    @AppStorage("sub_shadow") private var subShadow: Bool = true
    @AppStorage("sub_shadow_color") private var subShadowColor: String = "#000000"
    @AppStorage("sub_shadow_opacity") private var subShadowOpacity: Double = 1.0
    @State private var resolutionLabel: String = ""
    // Gesture switches (Settings → 手势 since v2.118; he
    // 2026-12-05 asked for the switches and default OFF).
    @AppStorage("gesture_double_tap") private var gestureDoubleTap: Bool = false
    @AppStorage("gesture_swipe_seek") private var gestureSwipeSeek: Bool = false
    @AppStorage("gesture_side_adjust") private var gestureSideAdjust: Bool = false
    @AppStorage("gesture_long_press_boost") private var gestureLongPressBoost: Bool = false
    // Next-episode switches (Settings → 播放 since v2.118;
    // default ON = the long-standing behavior).
    @AppStorage("auto_preload_next") private var autoPreloadNext: Bool = true
    @AppStorage("auto_play_next") private var autoPlayNextEnabled: Bool = true
    @State private var dragKind: Int = 0
    @State private var dragStartTime: Double = 0
    @State private var dragStartLevel: CGFloat = 0
    @State private var dragIsBrightness: Bool = true
    @State private var gestureSeekTarget: Double?
    @State private var gestureSeekGen: Int = 0
    @State private var gestureLevelIcon: String?
    @State private var gestureLevelValue: CGFloat = 0
    @State private var mediaBadges: [String] = []
    @State private var episodes: [EmbyItem] = []
    @State private var episodesSeriesId: String?
    // Auto-advance to the next episode fires once per episode end;
    // switchEpisode clears it for the new episode.
    @State private var didAutoAdvance = false
    // TheIntroDB skip segments for the current item (he asked for
    // the hookup 2026-12-01): intro is auto-skipped once, reaching
    // the credits start hands over to auto-play-next.
    @AppStorage("skip_segments_enabled") private var skipSegmentsEnabled = true
    @State private var skipIntroRange: (start: Double, end: Double)?
    @State private var skipCreditsStart: Double?
    @State private var didSkipIntro = false
    // 预告式 (he chose it 2026-12-01): a few seconds BEFORE the
    // segment, a tappable glass capsule appears top-right; doing
    // nothing lets the skip fire on time, tapping cancels this
    // one skip. Declines are per-episode and reset on item change.
    @State private var pendingIntroSkip = false
    @State private var introSkipDeclined = false
    @State private var pendingCreditsSkip = false
    @State private var creditsSkipDeclined = false
    @State private var creditsSuppressed = false
    // Up-next countdown (his ask, 2026-12-01): episodes only,
    // never movies — in the last 15 seconds a top-right pill
    // counts down to the next episode. Resolved lazily once the
    // remaining time drops under 30s; the last episode of a
    // series resolves to nil and no pill ever shows.
    @State private var upNextItem: EmbyItem?
    @State private var upNextChecked = false
    // Post-skip confirmation toast (top-right, non-interactive).
    @State private var skipToastText: String?
    @State private var skipToastTask: Task<Void, Never>?
    @State private var episodesError: String?
    @State private var controlsGeneration = 0
    @State private var lastPokeAt = Date.distantPast
    @State private var rate: Float = 1.0
    // 长按临时 2 倍速（他 2026-12-03 选的新功能 3）：按住手势层
    // 超过 0.35 秒进入 2×、松手恢复原速；boostPrevRate 记进入
    // 前的倍速，lastBoostEndAt 供单击吞掉松手那一下的误触
    @State private var boostHeld = false
    @State private var boostPrevRate: Float = 1.0
    @State private var lastBoostEndAt = Date.distantPast
    // 手势意图判断（他 2026-12-03 20:18 要求「增加判断防止误
    // 触发」）：touchMoved 由一个全程观察的零距离拖动手势维护，
    // 本次触摸只要累计位移超过 10pt 就判定为滑动意图；boostArm
    // 是预备代次，长按达标后先预备、延迟确认，期间出现滑动
    // 意图就作废，确认时仍是静止按住才真正进加速
    @State private var touchMoved = false
    @State private var boostArm = 0
    // 本场播放里用户有没有手动拖动过进度（起播点校正的守卫：
    // 拖过就不许校正，免得把用户自己选的位置抢走）
    @State private var userSeeked = false
    // 上次轨道刷新的内容签名，只用来给日志去重（同一布局反复
    // 刷只记一行）
    @State private var lastTrackSignature = ""
    @State private var audioTracks: [MPVPlayerTrack] = []
    @State private var subtitleTracks: [MPVPlayerTrack] = []
    @State private var subtitleInfos: [any MPVSubtitleInfo] = []

    // The subtitle menu's checkmark reads this mirror, set synchronously in
    // the tap action: PlayerScreen does not observe MPVSubtitleModel, so reading
    // the model at menu-build time showed the stale selection (his actual
    // bug — the subtitles themselves always rendered fine).
    @State private var selectedSubID: String?

    // Status pill state (network speed / clock / battery).
    @State private var now = Date()
    @State private var batteryLevel: Float = -1
    // 播放历史的观看时长累计（他 2026-12-05 要的历史图表）：
    // refreshStatus 每秒在真播放时 +1，切集/退出时落盘
    @State private var watchSeconds: Double = 0
    @State private var watchItemId: String = ""
    @State private var netSpeedBps: Int64?

    init(item: EmbyItem) {
        self.item = item
        _coordinator = StateObject(wrappedValue: MPVPlayerView.Coordinator())
        _currentItem = State(initialValue: item)
        // Playback engine is mpv (MPVKit): every container and codec
        // (mkv, ass subtitles, ...) plays locally without transcoding.
    }

    private var options: MPVOptions {
        let o = MPVOptions()
        // Resume where the user left off; the engine seeks inside the
        // file itself via mpv's "start" property.
        o.startPlayTime = Double(currentItem.resumeTicks) / 10_000_000
        // Image-subtitle tracks only start decoding once selected.
        // mpv renders them natively on selection, so cues appear right
        // away; the flag is kept for parity with the old options shape.
        o.isSeekImageSubtitle = true
        return o
    }

    /// What the player actually loads: the source's own remote
    /// link when there is one (STRM libraries), the Emby relay
    /// otherwise — or after a direct-link failure (see the
    /// fallback in onStateChanged).
    private var playURL: URL {
        if relayFallbackItemId == currentItem.Id {
            return client.relayStreamURL(currentItem)
        }
        // 光鸭本地解析：手机自己向光鸭要来的地址（节点按手机
        // IP 分），出画前定案的才用，优先级高于预解析直达。
        if localFallbackItemId != currentItem.Id,
           localURLItemId == currentItem.Id,
           let local = GuangyaResolver.cachedURL(forDirectURL: client.remoteDirectURL(currentItem)) {
            return local
        }
        // 预解析直达：详情页预热时存下的最终 CDN 地址，新鲜就
        // 直接用，省一次 302 跳转；已回退过的条目不再用。
        if resolvedFallbackItemId != currentItem.Id,
           let resolved = client.resolvedDirectURL(currentItem) {
            return resolved
        }
        return client.directStreamURL(currentItem)
    }

    private var isPlaying: Bool { coordinator.state.isPlaying }
    private var isBuffering: Bool {
        playerState == .buffering || playerState == .preparing || playerState == .initialized
    }
    private var isEnded: Bool { playerState == .playedToTheEnd }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            // No .id() on the player view: with a shared coordinator,
            // the old view's dismantle (resetPlayer) can land after the
            // new view's makeView and kill the fresh player layer -
            // episode switches died silently that way (2026-11-29 log:
            // after the switch the player stayed nil). URL changes are
            // handled by MPVPlayerView.updateUIViewController ->
            // makeView -> playerLayer.set(url:).
            MPVPlayerView(coordinator: coordinator,
                          url: playURL,
                          options: options)
                .onStateChanged { _, state in
                    playerState = state
                    PLog.add(.player, "state=\(stateName(state))")
                    if state == .readyToPlay {
                        readyItemId = currentItem.Id
                        reloadTracks()
                        reloadTracksSoon()
                    }
                    if state == .error, readyItemId != currentItem.Id {
                        // 先判断这次失败用的是哪一级地址：光鸭本地
                        // 地址先退回现有链路，预解析地址退回源链，
                        // 源链再失败才走转发回退。usedLocal /
                        // usedResolved 必须在改任何状态之前算好，
                        // 不然同一次回调里会连跳两级。
                        let usedLocal = localFallbackItemId != currentItem.Id
                            && localURLItemId == currentItem.Id
                            && GuangyaResolver.cachedURL(forDirectURL: client.remoteDirectURL(currentItem)) != nil
                        let usedResolved = resolvedFallbackItemId != currentItem.Id
                            && client.resolvedDirectURL(currentItem) != nil
                        if usedLocal {
                            PLog.error(.player, "guangya local link failed before first frame, dropping to existing chain for \(currentItem.Id)")
                            GuangyaResolver.invalidate(directURL: client.remoteDirectURL(currentItem))
                            localFallbackItemId = currentItem.Id
                        } else if usedResolved {
                            PLog.error(.player, "resolved link failed before first frame, dropping to source link for \(currentItem.Id)")
                            client.invalidateResolvedURL(currentItem)
                            resolvedFallbackItemId = currentItem.Id
                        } else if relayFallbackItemId != currentItem.Id,
                                  client.remoteDirectURL(currentItem) != nil {
                            PLog.error(.player, "direct link failed before first frame, falling back to relay for \(currentItem.Id)")
                            relayFallbackItemId = currentItem.Id
                        }
                    }
                    if state == .playedToTheEnd {
                        autoPlayNext()
                    }
                }
                .ignoresSafeArea()
            // Gesture surface: a clear layer above the player that owns
            // taps and drags. Attached to the player view itself, the
            // gestures never fired on device (v2.27) - the player's
            // internal UIKit view swallows drags and breaks the tap
            // composition. Chrome and panels sit above this surface,
            // so their own controls keep priority.
            Color.clear
                .contentShape(Rectangle())
                .modifier(PlayerTapGestures(
                    doubleTapEnabled: gestureDoubleTap,
                    onSingle: {
                        // 长按加速松手的那一下抬指别顺带把控制层
                        // 切换了（长按结束 0.35 秒内的单击吞掉）
                        if boostHeld || Date().timeIntervalSince(lastBoostEndAt) < 0.35 {
                            PLog.add(.gesture, "tap swallowed after boost")
                            return
                        }
                        PLog.add(.gesture, "tap reached gesture layer"); toggleControls()
                    },
                    onDouble: { loc in doubleTapSeek(location: loc) }
                ))
                .gesture(playerDragGesture)
                // 意图观察者：只记位移、不消费手势。滑动意图一
                // 出现就否决待确认的加速；加速中出现滑动则由
                // playerDragGesture 的 onChanged 兜底退出
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            if abs(v.translation.width) > 10 || abs(v.translation.height) > 10 {
                                touchMoved = true
                            }
                        }
                        .onEnded { _ in touchMoved = false }
                )
                .onLongPressGesture(minimumDuration: 0.35, maximumDistance: 8, pressing: { pressing in
                    guard gestureLongPressBoost else { return }
                    if pressing {
                        // 先预备、延迟 0.15 秒确认：确认时本次触摸
                        // 已被判为滑动就不进加速（防慢起手滑动在
                        // 原地停留骗过长按，他 2026-12-03 两次实报）
                        boostArm += 1
                        let arm = boostArm
                        Task {
                            try? await Task.sleep(nanoseconds: 150_000_000)
                            if arm == boostArm, !touchMoved { beginBoost() }
                        }
                    } else {
                        boostArm += 1
                        endBoost()
                    }
                }, perform: {})
                .ignoresSafeArea()
            SubtitleOverlay(model: coordinator.subtitleModel,
                            bottomPadding: (showControls || !isPlaying) ? 106 : 28)
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.25), value: showControls)
            VStack(spacing: 8) {
            if boostHeld {
                HStack(spacing: 6) {
                    Image(systemName: "forward.fill")
                        .font(.subheadline)
                    Text("2×")
                        .font(.headline).bold().monospacedDigit()
                        .lineLimit(1)
                }
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .glassEffect(.clear, in: Capsule())
            }
            if let t = gestureSeekTarget {
                HStack(spacing: 7) {
                    Image(systemName: "forward.fill")
                        .font(.subheadline)
                    Text(formatTime(t))
                        .font(.headline).bold().monospacedDigit()
                        .lineLimit(1)
                    Text("/ \(formatTime(totalTime))")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.7))
                        .lineLimit(1)
                }
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .glassEffect(.clear, in: Capsule())
            }
            if pendingIntroSkip || pendingCreditsSkip {
                // 预告式 notice: shows ~5s ahead; untouched, the skip
                // fires on schedule. Tapping still cancels this one
                // skip, but the capsule no longer SAYS "点按取消" —
                // he picked exactly that (option 1, 2026-12-01):
                // cleaner text, hidden cancel.
                HStack {
                    Spacer()
                    Button {
                        if pendingIntroSkip {
                            pendingIntroSkip = false
                            introSkipDeclined = true
                            PLog.add(.player, "intro skip declined by tap")
                        } else {
                            pendingCreditsSkip = false
                            creditsSkipDeclined = true
                            PLog.add(.player, "credits skip declined by tap")
                        }
                    } label: {
                        Text(pendingIntroSkip ? "即将跳过片头" : "即将播下一集")
                            .font(.subheadline).bold()
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .glassEffect(.clear, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)
                .padding(.trailing, 16)
                .frame(maxHeight: .infinity, alignment: .top)
                .transition(.opacity)
            }
            if let toast = skipToastText {
                // Post-skip confirmation, same corner, purely
                // informational and never intercepts touches.
                HStack {
                    Spacer()
                    Text(toast)
                        .font(.subheadline).bold()
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .glassEffect(.clear, in: Capsule())
                }
                .padding(.top, 4)
                .padding(.trailing, 16)
                .frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            if upNextItem != nil, autoPlayNextEnabled, upNextRemaining <= 15, upNextRemaining > 0, !didAutoAdvance {
                // Up-next countdown pill, second row in the same
                // top-right corner (the pending-skip capsule and
                // the toast live on the first row).
                HStack {
                    Spacer()
                    HStack(spacing: 7) {
                        Text("即将播放下一集")
                            .font(.subheadline).bold()
                        Text("\(Int(upNextRemaining.rounded(.up)))s")
                            .font(.subheadline).bold().monospacedDigit()
                            .foregroundColor(.white.opacity(0.75))
                    }
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .glassEffect(.clear, in: Capsule())
                }
                .padding(.top, 50)
                .padding(.trailing, 16)
                .frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            if let icon = gestureLevelIcon {
                VStack(spacing: 7) {
                    Image(systemName: icon)
                        .font(.headline)
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.3))
                            .frame(width: 90, height: 4)
                        Capsule()
                            .fill(Color.white)
                            .frame(width: 90 * gestureLevelValue, height: 4)
                    }
                }
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .glassEffect(.clear, in: Capsule())
            }
                Spacer()
            }
            .padding(.top, 64)
            .allowsHitTesting(false)
            // The chrome MUST be bound to showControls: it was rendered
            // unconditionally, so the state flipped (and logged) on taps
            // and on the auto-hide timer while nothing on screen ever
            // changed - the real cause of "tap the blank area and the
            // controls won't hide" all along. Hit testing follows
            // visibility so hidden controls can't eat player taps.
            // 面板打开时自动隐藏其余播放控件（他 2026-11-30 圈图指出：
            // 选集面板开着时中央按钮、进度条还透出来）。例外是他
            // 2026-12-01 定的：音轨/字幕/更多三个小菜单打开时底部
            // 胶囊行不隐藏，菜单贴在胶囊正上方（间距 8）弹出，
            // 右边缘与胶囊对齐；选集/字幕设置仍照旧隐藏。
            chrome
                .opacity(showControls && !showEpisodes && !showSubtitleSettings ? 1 : 0)
                .allowsHitTesting(showControls && !showEpisodes && !showSubtitleSettings)
                .animation(.easeInOut(duration: 0.25), value: showControls)
            if showEpisodes {
                episodePanel
                    .transition(.opacity)
                    .zIndex(10)
                    .onAppear { PLog.add(.episodes, "episode panel shown") }
            }
            if showSubtitles {
                subtitlePanel
                    .transition(.opacity)
                    .zIndex(10)
                    .onAppear { PLog.add(.tracks, "subtitle panel shown") }
            }
            if showAudio {
                audioPanel
                    .transition(.opacity)
                    .zIndex(10)
                    .onAppear { PLog.add(.tracks, "audio panel shown") }
            }
            if showSubtitleSettings {
                subtitleSettingsPanel
                    .transition(.opacity)
                    .zIndex(11)
                    .onAppear { PLog.add(.tracks, "subtitle settings panel shown") }
            }
            if showMore {
                morePanel
                    .transition(.opacity)
                    .zIndex(11)
                    .onAppear { PLog.add(.ui, "more panel shown") }
            }
        }
        .task(id: controlsGeneration) {
            // A newer poke cancels this task. A cancelled sleep must NOT
            // fall through to the hide below: with try? the cancellation
            // was swallowed and the dying task hid the controls instantly,
            // so every tap flashed the controls and killed them at once
            // (diagnosed from the 2026-11-29 exported playback log).
            do {
                try await Task.sleep(nanoseconds: 4_000_000_000)
            } catch {
                PLog.add(.ui, "auto-hide timer cancelled, controls stay visible")
                return
            }
            if isPlaying && !isSeeking && !showEpisodes && !showSubtitles && !showSubtitleSettings && !showMore && !showAudio {
                PLog.add(.ui, "auto-hide fired, controls hidden")
                withAnimation { showControls = false }
            }
        }
        .onAppear {
            PLog.add(.player, "enter player item=\(currentItem.Id) type=\(currentItem.type)")
            UIApplication.shared.isIdleTimerDisabled = true
            UIDevice.current.isBatteryMonitoringEnabled = true
            refreshStatus()
            setupReporting()
            refreshBadges(for: currentItem)
            systemVolume = AVAudioSession.sharedInstance().outputVolume
            startVolumeObservation()
            applyScaleMode()
            AppOrientation.set(.landscape, rotateTo: .landscape)
        }
        // Periodic work runs in .task loops, NOT onReceive
        // timers: the Timer publishers were created inline in
        // the modifier chain, and this view re-renders several
        // times a second (every time-pos callback), so each
        // render swapped in a fresh publisher and the 1 s timer
        // NEVER fired — refreshStatus ran exactly once, from
        // onAppear, in every session ever logged. That froze
        // the speed pill at its entry value (0) through three
        // measurement rewrites that were all blamed instead
        // (found 2026-12-04 22:50 from the v2.112 uiSpeed audit:
        // one single uiSpeed line per session). The 10 s
        // progress timer had the same defect; mid-play progress
        // reports only ever went out via pause/stop paths.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                refreshStatus()
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                if Task.isCancelled { break }
                reportProgress()
            }
        }
        .task(id: currentItem.Id) {
            // 光鸭本地解析（磊哥 2026-12-04 拍板，方案 B 独立
            // 令牌）：解析在出画前定案才换链；出画后才回来的
            // 只入缓存，下次进这集或下一集直接命中。
            let direct = client.remoteDirectURL(currentItem)
            if let resolved = await GuangyaResolver.resolve(directURL: direct) {
                if readyItemId != currentItem.Id {
                    localURLItemId = currentItem.Id
                    PLog.add(.player, "play route upgraded guangya-local host=\(resolved.host ?? "?") item=\(currentItem.Id)")
                } else {
                    PLog.add(.player, "guangya resolved after first frame, keeping current route item=\(currentItem.Id)")
                }
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            volumeObservation = nil
            flushWatchTime()
            reportStopped()
            AppOrientation.set(.portrait, rotateTo: .portrait)
        }
        .task(id: currentItem.Id) {
            PlayHistoryStore.record(item: currentItem, client: client)
        }
        .onChange(of: currentItem.Id) {
            flushWatchTime()
        }
        .sheet(isPresented: $showOverview) { overviewSheet }
    }

    // MARK: - Liquid-glass chrome

    private var chrome: some View {
        ZStack {
            // Hidden system volume view: the bridge that lets the
            // gesture volume control actually change the system volume
            // (it used to ride inside the top-right volume capsule,
            // removed in v2.29 - volume is gesture-only now).
            SystemVolumeBridge()
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
            VStack {
                LinearGradient(colors: [.black.opacity(0.40), .clear],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 100)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.50)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 180)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack {
                ZStack {
                    HStack(alignment: .top, spacing: 10) {
                        Button {
                            PLog.add(.ui, "close button tapped, exiting player")
                            dismiss()
                            reportStopped()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 46, height: 46)
                                .glassEffect(.regular, in: Circle())
                                // The one chrome button that had no explicit
                                // hit shape: with glassEffect the tap could
                                // miss it entirely (his 2026-11-29 report:
                                // top-left X dead while play/menu worked).
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        // 左上角原 AirPlay 投屏按钮：他 2026-11-30 说取消掉
                        Spacer()
                    }
                    statusText
                        .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            HStack(spacing: 28) {
                skipButton(icon: "gobackward.15", seconds: -15)
                Button {
                    togglePlay()
                } label: {
                    Image(systemName: isEnded ? "arrow.counterclockwise" : (isPlaying ? "pause.fill" : "play.fill"))
                        .font(.system(size: 28))
                        .foregroundColor(.white)
                        .frame(width: 66, height: 66)
                        .glassEffect(.clear, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                skipButton(icon: "goforward.15", seconds: 15)
            }

            VStack {
                Spacer()
                bottomArea
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
    }

    /// Bottom-left caption over the series name: the episode's
    /// own title prefixed with its number — the bare title alone
    /// never said which episode this is (his report, 2026-12-01:
    /// "没显示是多少集，只有单集标题").
    private var episodeCaption: String {
        if let n = currentItem.IndexNumber {
            return "第\(n)集 · \(currentItem.Name)"
        }
        return currentItem.Name
    }

    /// Seconds left of the current file, following the drag
    /// position while scrubbing (the same position the time
    /// labels show).
    private var upNextRemaining: Double {
        totalTime - (isSeeking ? sliderValue : currentTime)
    }

    private var bottomArea: some View {
        VStack(spacing: 10) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if let sn = currentItem.SeriesName, !sn.isEmpty {
                        Text(episodeCaption)
                            .font(.caption).bold()
                            .foregroundColor(.white.opacity(0.75))
                            .lineLimit(1)
                        Text(sn)
                            .font(.headline).bold()
                            .foregroundColor(.white)
                            .lineLimit(1)
                    } else {
                        Text(currentItem.Name)
                            .font(.headline).bold()
                            .foregroundColor(.white)
                            .lineLimit(1)
                    }
                    if !mediaBadges.isEmpty {
                        HStack(spacing: 5) {
                            ForEach(mediaBadges, id: \.self) { b in
                                Text(b)
                                    .font(.caption2).bold()
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .glassEffect(.clear, in: Capsule())
                            }
                        }
                        .padding(.top, 3)
                    }
                }
                .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                Spacer()
                HStack(spacing: 2) {
                    rateMenu
                    audioMenu
                    subtitleMenu
                    scaleMenu
                    moreMenu
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .glassEffect(.clear, in: Capsule())
            }
            HStack(spacing: 10) {
                Text(formatTime(sliderValue))
                    .font(.footnote).bold().monospacedDigit()
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .frame(width: 64, alignment: .leading)
                    .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                GeometryReader { geo in
                    let w = geo.size.width
                    let frac = CGFloat(min(max(sliderValue / max(totalTime, 1), 0), 1))
                    let bufferedFrac = CGFloat(min(max(bufferedTime / max(totalTime, 1), 0), 1))
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.28))
                            .frame(height: isSeeking ? 7 : 5)
                        // Buffered stretch (he 2026-12-01: 进度条要
                        // 能看到缓存到哪): lighter white running
                        // ahead of the played fill.
                        Capsule()
                            .fill(Color.white.opacity(0.55))
                            .frame(width: w * bufferedFrac, height: isSeeking ? 7 : 5)
                        Capsule()
                            .fill(Color.white)
                            .frame(width: w * frac, height: isSeeking ? 7 : 5)
                        Circle()
                            .fill(Color.white)
                            .frame(width: isSeeking ? 17 : 13, height: isSeeking ? 17 : 13)
                            .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                            .offset(x: w * frac - (isSeeking ? 8.5 : 6.5))
                        if isSeeking {
                            Text(formatTime(sliderValue))
                                .font(.footnote).bold().monospacedDigit()
                                .foregroundColor(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .glassEffect(.clear, in: Capsule())
                                .offset(x: min(max(w * frac - 26, 0), max(w - 52, 0)), y: -27)
                        }
                    }
                    .frame(height: 24)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                if !isSeeking { isSeeking = true }
                                pokeControls()
                                let f = min(max(v.location.x / max(w, 1), 0), 1)
                                sliderValue = Double(f) * max(totalTime, 1)
                            }
                            .onEnded { _ in
                                userSeek(to: sliderValue)
                                isSeeking = false
                                pokeControls()
                            }
                    )
                }
                .frame(height: 24)
                Text("-" + formatTime(max(totalTime - sliderValue, 0)))
                    .font(.footnote).bold().monospacedDigit()
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .frame(width: 64, alignment: .trailing)
                    .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
            }
        }
    }

    private var moreMenu: some View {
        Button {
            openMore()
        } label: {
            Image(systemName: "ellipsis")
                .font(.callout)
                .foregroundColor(.white)
                .frame(width: 40, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func openMore() {
        PLog.add(.ui, "open more panel")
        pokeControls()
        withAnimation(.easeOut(duration: 0.2)) { showMore = true }
    }

    private func closeMore() {
        withAnimation(.easeInOut(duration: 0.25)) { showMore = false }
        pokeControls()
    }

    private let rateSteps: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    /// 长按临时 2 倍速的进出：直接写倍速、不 pokeControls
    /// （加速时不该把控制层弹出来）；暂停中不进，播放中途暂停
    /// 由 isPlaying 变化处兜底退出
    private func beginBoost() {
        guard isPlaying, !boostHeld else { return }
        boostPrevRate = rate
        boostHeld = true
        rate = 2.0
        coordinator.playerLayer?.player.playbackRate = 2.0
        PLog.add(.gesture, "long press boost on (was \(boostPrevRate))")
    }

    private func endBoost() {
        guard boostHeld else { return }
        boostHeld = false
        lastBoostEndAt = Date()
        rate = boostPrevRate
        coordinator.playerLayer?.player.playbackRate = boostPrevRate
        PLog.add(.gesture, "long press boost off")
    }

    private func setRate(_ r: Double) {
        if Float(r) != rate {
            rate = Float(r)
            coordinator.playerLayer?.player.playbackRate = Float(r)
        }
        pokeControls()
    }

    // 倍速入口：在右下角底部胶囊最左边，按钮显示当前倍数。
    // 他 2026-12-01 先后否了系统 Menu（框太大）和自制小窗，
    // 最终定：不要任何弹出框，点一下切下一档、循环切，
    // 按钮上的数字即当前倍速，切换时有中央闪示确认
    private var rateMenu: some View {
        Button {
            let idx = rateSteps.firstIndex { Float($0) == rate } ?? 2
            setRate(rateSteps[(idx + 1) % rateSteps.count])
        } label: {
            Text(rateText(Double(rate)) + "×")
                .font(.callout).bold()
                .foregroundColor(.white)
                .frame(minWidth: 40, minHeight: 38)
                .padding(.horizontal, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var morePanel: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomTrailing) {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture { closeMore() }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Image(systemName: "ellipsis.circle.fill")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.85))
                        Text("更多")
                            .font(.headline)
                            .foregroundColor(.white)
                        Spacer()
                        Button {
                            closeMore()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 32, height: 32)
                                .glassEffect(.regular, in: Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    moreActionRow(icon: "rectangle.stack", title: "选集",
                                  show: currentItem.type == "Episode" || currentItem.SeriesId != nil) {
                        closeMore()
                        openEpisodePicker()
                    }
                    moreActionRow(icon: "captions.bubble", title: "字幕设置", show: true) {
                        closeMore()
                        openSubtitleSettings()
                    }
                    moreActionRow(icon: "info.circle", title: "简介",
                                  show: currentItem.Overview?.isEmpty == false) {
                        closeMore()
                        showOverview = true
                    }
                }
                .frame(width: min(geo.size.width - 32, 280))
                .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 24))
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .shadow(color: .black.opacity(0.35), radius: 24, x: 0, y: -6)
                .padding(.trailing, 16)
                .padding(.bottom, 98)
            }
        }
    }

    // 画幅按钮图标随当前模式切换（他 2026-11-30 要求）：适应=向内收、
    // 填充=向外扩（双箭头）、拉伸=四角扩满
    private var scaleIcon: String {
        switch scaleMode {
        case 1: return "arrow.up.left.and.arrow.down.right"
        case 2: return "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left"
        default: return "arrow.down.right.and.arrow.up.left"
        }
    }

    private var scaleMenu: some View {
        Button {
            scaleMode = (scaleMode + 1) % 3
            applyScaleMode()
            PLog.add(.player, "scale mode changed=\(scaleMode)")
            pokeControls()
        } label: {
            Image(systemName: scaleIcon)
                .font(.callout)
                .foregroundColor(.white)
                .frame(width: 40, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func applyScaleMode() {
        let p = coordinator.playerLayer?.player
        switch scaleMode {
        case 1: p?.contentMode = .scaleAspectFill
        case 2: p?.contentMode = .scaleToFill
        default: p?.contentMode = .scaleAspectFit
        }
    }

    @ViewBuilder
    private func moreActionRow(icon: String, title: String, show: Bool, action: @escaping () -> Void) -> some View {
        if show {
            Button {
                action()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.85))
                        .frame(width: 22)
                    Text(title)
                        .font(.subheadline)
                        .foregroundColor(.white)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2).bold()
                        .foregroundColor(.white.opacity(0.4))
                }
                .padding(.horizontal, 16)
                .frame(height: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var overviewSheet: some View {
        NavigationStack {
            ScrollView {
                Text(currentItem.Overview ?? "")
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("简介")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // Icon-only on purpose: a text toolbar button
                    // gets an elliptical glass capsule on iOS 26,
                    // an icon gets a circle — he asked for the
                    // circle (2026-12-01, "简介按钮是个椭圆改成圆形").
                    Button { showOverview = false } label: {
                        Image(systemName: "xmark")
                            .fontWeight(.bold)
                    }
                }
            }
        }
    }

    private var audioMenu: some View {
        Button {
            openAudio()
        } label: {
            Image(systemName: "waveform")
                .font(.callout)
                .foregroundColor(.white)
                .frame(width: 40, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var subtitleMenu: some View {
        Button {
            openSubtitles()
        } label: {
            Image(systemName: "captions.bubble")
                .font(.callout)
                .foregroundColor(.white)
                .frame(width: 40, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // The system Menu's checkmark never reflected the live selection
    // (his report across v2.19-v2.22), while the 2026-11-29 log proved
    // the model itself switches within ~0.2s. This panel draws its own
    // checkmark from the mirror the selection writes, re-synced from
    // the model every time the panel opens.
    private var subtitlePanel: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomTrailing) {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture { closeSubtitles() }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Image(systemName: "captions.bubble.fill")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.85))
                        Text("字幕")
                            .font(.headline)
                            .foregroundColor(.white)
                        Spacer()
                        Button {
                            closeSubtitles()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 32, height: 32)
                                .glassEffect(.regular, in: Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            subtitleRow(title: "关闭字幕", icon: nil, selected: selectedSubID == nil) {
                                coordinator.subtitleModel.selectedSubtitleInfo = nil
                                selectedSubID = nil
                                PLog.add(.tracks, "subtitles turned off")
                                closeSubtitles()
                                pokeControls()
                            }
                            if subtitleInfos.isEmpty {
                                VStack(spacing: 8) {
                                    Image(systemName: "captions.bubble")
                                        .font(.system(size: 26))
                                        .foregroundColor(.white.opacity(0.35))
                                    Text("无可选字幕")
                                        .font(.subheadline)
                                        .foregroundColor(.white.opacity(0.55))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 26)
                            }
                            ForEach(sortedSubtitleInfos, id: \.subtitleID) { info in
                                subtitleRow(title: trackDisplayName(info), icon: nil, selected: selectedSubID == info.subtitleID) {
                                    selectSubtitle(info)
                                    closeSubtitles()
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                    }
                    .frame(maxHeight: geo.size.height * 0.6 - 64)
                }
                .frame(width: min(geo.size.width - 32, 280))
                .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 24))
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .shadow(color: .black.opacity(0.35), radius: 24, x: 0, y: -6)
                .padding(.trailing, 16)
                .padding(.bottom, 98)
            }
        }
    }

    // 音轨改液态玻璃面板（他 2026-12-01 定的：不再用系统菜单，
    // 与其它面板同款玻璃、右下角弹出、高度按内容最高 60% 屏）
    private var audioPanel: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomTrailing) {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture { closeAudio() }

                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white.opacity(0.85))
                        Text("音轨")
                            .font(.headline)
                            .foregroundColor(.white)
                        Spacer()
                        Button {
                            closeAudio()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 32, height: 32)
                                .glassEffect(.regular, in: Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.leading, 16)
                    .padding(.trailing, 8)

                    ScrollView {
                        VStack(spacing: 2) {
                            if audioTracks.isEmpty {
                                VStack(spacing: 8) {
                                    Image(systemName: "speaker.slash")
                                        .font(.title3)
                                        .foregroundColor(.white.opacity(0.5))
                                    Text("无可选音轨")
                                        .font(.subheadline)
                                        .foregroundColor(.white.opacity(0.6))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 18)
                            }
                            ForEach(Array(audioTracks.enumerated()), id: \.offset) { _, track in
                                subtitleRow(title: trackDisplayName(track), icon: nil, badge: track.detail.isEmpty ? nil : track.detail, selected: track.isEnabled) {
                                    coordinator.playerLayer?.player.select(track: track)
                                    closeAudio()
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                        reloadTracks()
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                    }
                    .frame(maxHeight: geo.size.height * 0.6 - 64)
                }
                .padding(.top, 10)
                .padding(.bottom, 10)
                .frame(width: min(geo.size.width - 32, 280))
                .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 24))
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .shadow(color: .black.opacity(0.35), radius: 24, x: 0, y: -6)
                .padding(.trailing, 16)
                .padding(.bottom, 98)
            }
        }
    }

    private var subtitleSettingsPanel: some View {
        GeometryReader { geo in
            ZStack(alignment: .trailing) {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .onTapGesture { closeSubtitleSettings() }
                // Panel placement (shared with the episode panel):
                // the ZStack is forced to the full-bleed geometry so
                // .trailing pins the panel flush to the right edge
                // and its full height sits flush top and bottom —
                // no floating card margins (his screenshots,
                // 2026-12-01: "靠右贴，上下贴满屏，左边收窄一点").
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.85))
                        Text("字幕设置")
                            .font(.headline)
                            .foregroundColor(.white)
                        Spacer()
                        Button {
                            closeSubtitleSettings()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 32, height: 32)
                                .glassEffect(.regular, in: Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(LinearGradient(colors: [Color.white.opacity(0.16), Color.black.opacity(0.4)], startPoint: .top, endPoint: .bottom))
                            Text("字幕预览效果")
                                .font(.system(size: CGFloat(subFontSize), weight: subBold ? .bold : .regular))
                                .foregroundColor(Color(hexString: subColor).opacity(subOpacity))
                                .modifier(SubtitleTextStyle(
                                    outlineOn: subOutline,
                                    outlineColor: Color(hexString: subOutlineColor).opacity(subOutlineOpacity),
                                    shadowOn: subShadow,
                                    shadowColor: Color(hexString: subShadowColor).opacity(subShadowOpacity)))
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                        }
                        .frame(height: 46)
                        .padding(.bottom, 4)
                        if let target = subColorTarget {
                            subColorPage(target)
                        } else {
                        settingsRow("字号") {
                            HStack(spacing: 3) {
                                subSizeChip(13, "小")
                                subSizeChip(16, "标准")
                                subSizeChip(20, "大")
                                subSizeChip(24, "特大")
                            }
                            .padding(3)
                            .background(Color.white.opacity(0.08))
                            .clipShape(Capsule())
                        }
                        settingsDivider
                        settingsRow("加粗") {
                            Toggle("", isOn: $subBold)
                                .labelsHidden()
                        }
                        settingsDivider
                        settingsRow("颜色") {
                            GlassColorWell(color: subTextColorBinding) { subColorTarget = 0 }
                        }
                        settingsDivider
                        settingsRow("描边") {
                            HStack(spacing: 10) {
                                if subOutline {
                                    GlassColorWell(color: colorOpacityBinding($subOutlineColor, $subOutlineOpacity)) { subColorTarget = 1 }
                                }
                                Toggle("", isOn: $subOutline)
                                    .labelsHidden()
                            }
                        }
                        settingsDivider
                        settingsRow("阴影") {
                            HStack(spacing: 10) {
                                if subShadow {
                                    GlassColorWell(color: colorOpacityBinding($subShadowColor, $subShadowOpacity)) { subColorTarget = 2 }
                                }
                                Toggle("", isOn: $subShadow)
                                    .labelsHidden()
                            }
                        }
                        }
                    }
                    .padding(14)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
                    .padding(.horizontal, 10)
                    .padding(.bottom, 12)
                    }
                }
                .frame(width: min(geo.size.width - 32, 340))
                .frame(height: geo.size.height)
                .glassEffect(.clear, in: UnevenRoundedRectangle(topLeadingRadius: 24, bottomLeadingRadius: 24, bottomTrailingRadius: 0, topTrailingRadius: 0))
                .shadow(color: .black.opacity(0.35), radius: 24, x: -6, y: 0)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
    }

    private var settingsDivider: some View {
        Divider()
            .overlay(Color.white.opacity(0.07))
            .padding(.vertical, 2)
    }

    // 字幕颜色二级页（面板内翻页，不弹 sheet）：返回键 + 12 色卡
    // （4 列）+ 透明度滑块；点颜色写回对应 hex 并自动返回主页，
    // 透明度与颜色分开存（sub_*_color 与 sub_*_opacity），互不干扰
    private func subColorPage(_ target: Int) -> some View {
        let titles = ["字体颜色", "描边颜色", "阴影颜色"]
        let presets = [
            "#FFFFFF", "#FFD60A", "#FF9F0A", "#FF453A",
            "#FF6482", "#BF5AF2", "#0A84FF", "#64D2FF",
            "#32D74B", "#98989F", "#636366", "#000000",
        ]
        let currentHex = (target == 0 ? subColor : (target == 1 ? subOutlineColor : subShadowColor)).uppercased()
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Button {
                    subColorTarget = nil
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .bold))
                        Text("返回")
                            .font(.subheadline)
                    }
                    .foregroundColor(.white)
                }
                .buttonStyle(.plain)
                Spacer()
                Text(titles[target])
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white.opacity(0.85))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                ForEach(presets, id: \.self) { hex in
                    Button {
                        setSubColorHex(target, hex)
                        subColorTarget = nil
                    } label: {
                        Circle()
                            .fill(Color(hexString: hex))
                            .frame(width: 40, height: 40)
                            .overlay(Circle().strokeBorder(
                                Color.white.opacity(currentHex == hex ? 0.95 : 0.18),
                                lineWidth: currentHex == hex ? 2.5 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 10) {
                Text("透明度")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.75))
                Slider(value: subOpacityBinding(target), in: target == 0 ? 0.1...1.0 : 0.0...1.0)
                    .tint(.white)
            }
        }
    }

    private func setSubColorHex(_ target: Int, _ hex: String) {
        switch target {
        case 0: subColor = hex
        case 1: subOutlineColor = hex
        default: subShadowColor = hex
        }
    }

    private func subOpacityBinding(_ target: Int) -> Binding<Double> {
        switch target {
        case 0: return $subOpacity
        case 1: return $subOutlineOpacity
        default: return $subShadowOpacity
        }
    }

    private func settingsRow<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.75))
            Spacer()
            control()
        }
        .padding(.vertical, 7)
    }

    private func subSizeChip(_ size: Double, _ label: String) -> some View {
        Button {
            subFontSize = size
        } label: {
            Text(label)
                .font(.caption).bold()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundColor(subFontSize == size ? .black : .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(subFontSize == size ? Color.white : Color.white.opacity(0.14))
                .clipShape(Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func colorBinding(_ hex: Binding<String>) -> Binding<Color> {
        Binding(
            get: { Color(hexString: hex.wrappedValue) },
            set: { hex.wrappedValue = $0.hexString() }
        )
    }

    /// Hex + separate opacity key behind one Color binding, so the
    /// outline / shadow wells get the picker's opacity slider too
    /// (same arrangement as the text colour's subTextColorBinding).
    private func colorOpacityBinding(_ hex: Binding<String>, _ opacity: Binding<Double>) -> Binding<Color> {
        Binding(
            get: { Color(hexString: hex.wrappedValue).opacity(opacity.wrappedValue) },
            set: { newColor in
                let ui = UIColor(newColor)
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                if ui.getRed(&r, green: &g, blue: &b, alpha: &a) {
                    hex.wrappedValue = String(format: "#%02X%02X%02X",
                                              Int((r * 255).rounded()),
                                              Int((g * 255).rounded()),
                                              Int((b * 255).rounded()))
                    opacity.wrappedValue = min(1.0, max(0.0, Double(a)))
                }
            }
        )
    }

    // The subtitle TEXT colour picker carries the opacity too (his
    // call: opacity belongs inside the colour picker, not as its own
    // slider row). Alpha bridges into subOpacity so the renderer and
    // the preview keep using the one value.
    private var subTextColorBinding: Binding<Color> {
        Binding(
            get: { Color(hexString: subColor).opacity(subOpacity) },
            set: { newColor in
                let ui = UIColor(newColor)
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                if ui.getRed(&r, green: &g, blue: &b, alpha: &a) {
                    subColor = String(format: "#%02X%02X%02X",
                                      Int((r * 255).rounded()),
                                      Int((g * 255).rounded()),
                                      Int((b * 255).rounded()))
                    subOpacity = min(1.0, max(0.1, Double(a)))
                }
            }
        )
    }

    private func subtitleRow(title: String, icon: String?, badge: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let icon {
                    Image(systemName: icon)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.75))
                        .frame(width: 20)
                }
                Text(title)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .lineLimit(1)
                Spacer()
                if let badge {
                    Text(badge)
                        .font(.caption2).bold()
                        .foregroundColor(.white.opacity(0.65))
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.25), lineWidth: 1))
                }
                if selected {
                    ZStack {
                        Circle().fill(Color.white)
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .black))
                            .foregroundColor(.black)
                    }
                    .frame(width: 20, height: 20)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(selected ? Color.white.opacity(0.13) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 字幕面板排序：中文字幕靠前（磊哥 2026-12-04）——简体第一、
    /// 繁体第二、其它中文（粤语/国语等）第三，其余语言按文件
    /// 原顺序排在后面。只排面板显示顺序，轨道与自动选的逻辑
    /// 都不动。同级之间保持原顺序（带下标 tie-break 的稳定排序）。
    private var sortedSubtitleInfos: [any MPVSubtitleInfo] {
        func rank(_ info: any MPVSubtitleInfo) -> Int {
            let hay = (((info as? MPVPlayerTrack)?.languageCode ?? "") + " " + info.name).lowercased()
            func has(_ keys: [String]) -> Bool { keys.contains { hay.contains($0) } }
            if has(["简体", "簡體", "简中", "簡中", "chs", "zh-hans", "hans", "simplified"]) { return 0 }
            if has(["繁体", "繁體", "繁中", "繁中", "cht", "zh-hant", "hant", "traditional"]) { return 1 }
            if has(["中文", "chinese", "chi", "zho", "粤", "粵", "cantonese", "国语", "國語", "mandarin"]) { return 2 }
            return 3
        }
        return subtitleInfos.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map { $0.element }
    }

    /// 字幕/音轨面板的显示名一律简体中文（磊哥 2026-12-04：有些
    /// 片的轨道标题是文件里嵌的英文名，如 Traditional/Arabic，
    /// 他看不懂）。只改面板显示，轨道本身的名字不动（自动选
    /// 字幕、日志都还按原名走）。认不出的原样显示。
    private func trackDisplayName(_ info: any MPVSubtitleInfo) -> String {
        let raw = info.name
        // 本来就是中文的（含简繁字形）直接用
        if raw.range(of: "[\\u{4e00}-\\u{9fff}]", options: .regularExpression) != nil {
            return raw
        }
        let lower = raw.lowercased()
        var base: String?
        if lower.contains("simplified") || lower.contains("chs") {
            base = "简体中文"
        } else if lower.contains("traditional") || lower.contains("cht") {
            base = "繁体中文"
        } else {
            let table: [(String, String)] = [
                ("cantonese", "粤语"), ("mandarin", "国语"), ("chinese", "中文"),
                ("arabic", "阿拉伯语"), ("czech", "捷克语"), ("danish", "丹麦语"),
                ("german", "德语"), ("greek", "希腊语"), ("english", "英语"),
                ("spanish", "西班牙语"), ("finnish", "芬兰语"), ("filipino", "菲律宾语"),
                ("french", "法语"), ("hebrew", "希伯来语"), ("croatian", "克罗地亚语"),
                ("hungarian", "匈牙利语"), ("indonesian", "印尼语"), ("italian", "意大利语"),
                ("japanese", "日语"), ("korean", "韩语"), ("malay", "马来语"),
                ("norwegian", "挪威语"), ("dutch", "荷兰语"), ("polish", "波兰语"),
                ("portuguese", "葡萄牙语"), ("romanian", "罗马尼亚语"), ("russian", "俄语"),
                ("swedish", "瑞典语"), ("thai", "泰语"), ("turkish", "土耳其语"),
                ("ukrainian", "乌克兰语"), ("vietnamese", "越南语"),
            ]
            for (en, zh) in table where lower.contains(en) { base = zh; break }
        }
        if base == nil, let code = (info as? MPVPlayerTrack)?.languageCode,
           let zh = Locale(identifier: "zh-Hans").localizedString(forLanguageCode: code) {
            base = zh
        }
        guard var name = base else { return raw }
        if lower.contains("sdh") { name += " SDH" }
        if lower.contains("forced") { name += "（强制）" }
        if lower.contains("commentary") { name += "（评论）" }
        return name
    }

    private func selectSubtitle(_ info: any MPVSubtitleInfo) {
        // 只走模型这一条路（磊哥 2026-12-02 说切换字幕卡顿）：
        // 以前赋值完又多调一次 player.select，等于把 sid 写两遍、
        // 字幕管线拆建两轮，切换时就顿一下。模型的 didSet 里
        // isEnabled 已经把 sid 设到位了。
        coordinator.subtitleModel.selectedSubtitleInfo = info
        selectedSubID = info.subtitleID
        PLog.add(.tracks, "subtitle selected name=\(info.name) isTrack=\(info is MPVPlayerTrack)")
        pokeControls()
    }

    private func openAudio() {
        PLog.add(.tracks, "open audio panel")
        pokeControls()
        withAnimation(.easeOut(duration: 0.2)) { showAudio = true }
    }

    private func closeAudio() {
        withAnimation(.easeInOut(duration: 0.25)) { showAudio = false }
        pokeControls()
    }

    private func openSubtitles() {
        PLog.add(.tracks, "open subtitle panel")
        // Re-sync the checkmark from the player model at open time so
        // the panel always shows the track that is actually live.
        selectedSubID = coordinator.subtitleModel.selectedSubtitleInfo?.subtitleID
        pokeControls()
        withAnimation(.easeOut(duration: 0.2)) { showSubtitles = true; showSubtitleSettings = false }
    }

    private func closeSubtitles() {
        withAnimation(.easeInOut(duration: 0.25)) { showSubtitles = false }
        pokeControls()
    }

    private func openSubtitleSettings() {
        PLog.add(.tracks, "open subtitle settings")
        pokeControls()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            withAnimation(.easeOut(duration: 0.2)) {
                showSubtitleSettings = true
                showSubtitles = false
            }
        }
    }

    private func closeSubtitleSettings() {
        subColorTarget = nil
        withAnimation(.easeInOut(duration: 0.25)) { showSubtitleSettings = false }
        pokeControls()
    }


    // MARK: - Episode picker

    private func openEpisodePicker() {
        pokeControls()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            withAnimation(.easeOut(duration: 0.2)) { showEpisodes = true }
        }
        PLog.add(.episodes, "open episode picker type=\(currentItem.type) seriesId=\(currentItem.SeriesId ?? "nil") cached=\(episodes.count)")
        loadEpisodesIfNeeded()
    }

    private func loadEpisodesIfNeeded() {
        // A list loaded for a DIFFERENT series must not be reused.
        if let sid = currentItem.SeriesId, episodesSeriesId == sid, !episodes.isEmpty { return }
        episodesError = nil
        Task {
            do {
                var sid = currentItem.SeriesId
                if sid == nil {
                    // The item payload sometimes lacks SeriesId (list
                    // endpoints trim fields) - pull the full detail.
                    sid = try await client.fetchItemDetail(id: currentItem.Id).SeriesId
                }
                guard let sid else {
                    episodesError = "这集没有剧集信息"
                    PLog.error(.episodes, "episode load failed: no SeriesId")
                    return
                }
                let eps = try await client.fetchEpisodes(seriesId: sid)
                episodes = eps
                episodesSeriesId = sid
                PLog.add(.episodes, "episode load finished count=\(eps.count)")
            } catch {
                episodesError = "加载失败，点重试"
                PLog.error(.episodes, "episode load error \(error.localizedDescription)")
            }
        }
    }

    private var seasonGroups: [(season: Int, eps: [EmbyItem])] {
        let grouped = Dictionary(grouping: episodes) { $0.ParentIndexNumber ?? 1 }
        return grouped.keys.sorted().map { key in
            (season: key, eps: (grouped[key] ?? []).sorted { ($0.IndexNumber ?? 0) < ($1.IndexNumber ?? 0) })
        }
    }

    private var episodePanel: some View {
        GeometryReader { geo in
            ZStack(alignment: .trailing) {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .onTapGesture { closeEpisodePanel() }
                // Flush-right, full-height placement: see the note
                // on subtitleSettingsPanel (same treatment).
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("选集")
                            .font(.headline)
                            .foregroundColor(.white)
                        Spacer()
                        Button {
                            closeEpisodePanel()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 32, height: 32)
                                .glassEffect(.regular, in: Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    if episodes.isEmpty {
                        VStack(spacing: 10) {
                            if let episodesError {
                                Text(episodesError)
                                    .font(.footnote)
                                    .foregroundColor(.white.opacity(0.6))
                                Button {
                                    loadEpisodesIfNeeded()
                                } label: {
                                    Text("重试")
                                        .font(.subheadline).bold()
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 18)
                                        .padding(.vertical, 8)
                                        .background(Color.white.opacity(0.15), in: Capsule())
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            } else {
                                ProgressView().tint(.white)
                                Text("加载剧集…")
                                    .font(.footnote)
                                    .foregroundColor(.white.opacity(0.6))
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 170)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(seasonGroups, id: \.season) { group in
                                    Text("第 \(group.season) 季")
                                        .font(.subheadline).bold()
                                        .foregroundColor(.white.opacity(0.85))
                                        .padding(.horizontal, 16)
                                        .padding(.top, 14)
                                        .padding(.bottom, 4)
                                    ForEach(group.eps) { ep in
                                        episodeRow(ep)
                                        Divider()
                                            .overlay(Color.white.opacity(0.10))
                                            .padding(.leading, 16)
                                    }
                                }
                            }
                            .padding(.bottom, 18)
                        }
                            }
                }
                .frame(width: min(geo.size.width - 32, 340))
                .frame(height: geo.size.height)
                .glassEffect(.clear, in: UnevenRoundedRectangle(topLeadingRadius: 24, bottomLeadingRadius: 24, bottomTrailingRadius: 0, topTrailingRadius: 0))
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 24, bottomLeadingRadius: 24, bottomTrailingRadius: 0, topTrailingRadius: 0))
                .shadow(color: .black.opacity(0.35), radius: 24, x: -6, y: 0)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
    }

    private func episodeRow(_ ep: EmbyItem) -> some View {
        let isCurrent = ep.Id == currentItem.Id
        return Button {
            switchEpisode(ep)
        } label: {
            HStack(spacing: 12) {
                episodeThumb(ep, isCurrent: isCurrent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(episodeRowTitle(ep))
                        .font(.footnote).bold()
                        .foregroundColor(.white)
                        .lineLimit(1)
                        // 不许缩小字体（他 2026-12-02 看截图说播放中
                        // 那集标题字体怎么那么小）：原先 minimumScale
                        // Factor 0.55 让长标题缩到半大、还被右侧
                        // 「播放中」徽章挤得更窄；改为放不下就省略号
                        // 截断，字号与其它集保持一致
                    if let ov = ep.Overview, !ov.isEmpty {
                        // 简介字号必须明显小于标题（他 2026-12-02 看
                        // 截图先说简介比标题还大、又说标题和简介都
                        // 调小）：现行标题 footnote 粗体、简介 10 点
                        Text(ov)
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.55))
                            .lineLimit(2)
                    }
                    // Playback progress as a LINE under the
                    // overview, replacing the thumbnail's bottom-
                    // left 「已看 N%」 badge (his call 2026-12-03
                    // 00:21 from the picker screenshot: 「改成简
                    // 介下面一条线，就代表播放进度」) — same red
                    // bar language as the home continue-watching
                    // cards. Partially watched only; fully played
                    // keeps the green check on the right.
                    if ep.UserData?.Played != true,
                       let pct = ep.UserData?.PlayedPercentage,
                       pct > 0, pct < 100 {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.18))
                                    .frame(height: 3)
                                Capsule().fill(Color.white)
                                    .frame(width: geo.size.width * CGFloat(pct) / 100,
                                           height: 3)
                            }
                        }
                        .frame(height: 3)
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
                // 「播放中」不再占行尾（他 2026-12-04 21:59 定：
                // 它挤占文字列、标题简介显示不全）——已移到剧集
                // 图右下角、顶替原时长徽章，见 episodeThumb。
                if !isCurrent, ep.UserData?.Played == true {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(isCurrent ? Color.white.opacity(0.10) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func episodeThumb(_ ep: EmbyItem, isCurrent: Bool) -> some View {
        CachedAsyncImage(url: client.imageURL(ep, maxHeight: 160)) { img in
            img.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                Color.white.opacity(0.12)
                Image(systemName: "play.rectangle")
                    .foregroundColor(.white.opacity(0.5))
            }
        }
        .frame(width: 104, height: 58)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        // 图内右下角原来是时长徽章，他 2026-12-04 21:59 定：
        // 时长移除、让位给「播放中」——只有正在播的这集在右下
        // 角挂深色「播放中」胶囊（沿用角标的 8 点字号与内边距，
        // 不占行尾文字列的宽度）。已看百分比早在 2026-12-03
        // 就改成简介下方一条白线，不在图里。
        .overlay(alignment: .bottomTrailing) {
            if isCurrent {
                HStack(spacing: 2.5) {
                    PlayingBars()
                    Text("播放中")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 3)
                .padding(.vertical, 1)
                .background(Color.black.opacity(0.55))
                .clipShape(Capsule())
                .padding(3)
            }
        }
    }

    private func episodeRowTitle(_ ep: EmbyItem) -> String {
        if let n = ep.IndexNumber {
            return "第\(n)集 · \(ep.Name)"
        }
        return ep.Name
    }

    private func closeEpisodePanel() {
        PLog.add(.episodes, "episode panel closed")
        withAnimation(.easeInOut(duration: 0.25)) { showEpisodes = false }
        pokeControls()
    }

    private func switchEpisode(_ ep: EmbyItem) {
        closeEpisodePanel()
        guard ep.Id != currentItem.Id else { return }
        PLog.add(.episodes, "episode switch \(currentItem.Id) -> \(ep.Id) \(ep.Name)")
        // Report the old episode's stop BEFORE currentItem changes:
        // reportStopped reads currentItem.
        reportStopped()
        let box = progress.box
        box.seconds = 0
        box.total = 0
        box.buffered = 0
        box.stoppedReported = false
        audioTracks = []
        subtitleTracks = []
        subtitleInfos = []
        playerState = .initialized
        currentTime = 0
        totalTime = 0
        bufferedTime = 0
        sliderValue = 0
        didAutoAdvance = false
        currentItem = ep
        resolutionLabel = ""
        setupReporting()
        refreshBadges(for: ep)
        pokeControls()
    }

    /// Binge flow (he picked it 2026-12-01): when an episode plays
    /// to the end, roll straight into the next one — no trip back
    /// to the detail page. Fires once per episode end; on the last
    /// episode (or a movie) it simply stays on the end screen.
    /// One lazy lookup per episode for the up-next countdown:
    /// the episode after the current one in its series, or nil
    /// when this is the last one (or the lookup fails). Guarded
    /// by the item id so a late answer never lands on the next
    /// episode's screen.
    private func resolveUpNext() async {
        let forId = currentItem.Id
        if episodesSeriesId != currentItem.SeriesId || episodes.isEmpty {
            var sid = currentItem.SeriesId
            if sid == nil {
                sid = try? await client.fetchItemDetail(id: currentItem.Id).SeriesId
            }
            guard let sid, let eps = try? await client.fetchEpisodes(seriesId: sid) else { return }
            episodes = eps
            episodesSeriesId = sid
        }
        guard currentItem.Id == forId,
              let idx = episodes.firstIndex(where: { $0.Id == forId }),
              idx + 1 < episodes.count else {
            PLog.add(.episodes, "upnext: none for \(forId)")
            return
        }
        upNextItem = episodes[idx + 1]
        // Preload the next episode into the player's own cache and
        // say so once (his ask, 2026-12-02; the wording is ours):
        // when this episode ends, playback steps straight into the
        // buffered opening instead of a cold start.
        if let next = upNextItem {
            // Arming the playlist IS auto-advance at EOF, so
            // preload only arms when both switches are on; with
            // autoplay off the file must not be queued at all.
            if autoPreloadNext && autoPlayNextEnabled {
                coordinator.playerLayer?.prefetchNext(url: client.directStreamURL(next))
                // 顺带把下一集的光鸭地址在手机本地先要好，切集时
                // 缓存直接命中，不用再等解析。
                Task { _ = await GuangyaResolver.resolve(directURL: client.remoteDirectURL(next)) }
                PLog.add(.episodes, "prefetch next \(next.Id)")
                showSkipToast("下一集已预加载")
            } else {
                PLog.add(.episodes, "prefetch skipped (preload=\(autoPreloadNext) autoplay=\(autoPlayNextEnabled))")
            }
        }
    }

    private func autoPlayNext() {
        if !autoPlayNextEnabled {
            PLog.add(.episodes, "autoplay off, staying at end of \(currentItem.Id)")
            return
        }
        guard !didAutoAdvance, currentItem.type == "Episode" else { return }
        didAutoAdvance = true
        Task {
            if episodesSeriesId != currentItem.SeriesId || episodes.isEmpty {
                var sid = currentItem.SeriesId
                if sid == nil {
                    sid = try? await client.fetchItemDetail(id: currentItem.Id).SeriesId
                }
                guard let sid, let eps = try? await client.fetchEpisodes(seriesId: sid) else { return }
                episodes = eps
                episodesSeriesId = sid
            }
            guard let idx = episodes.firstIndex(where: { $0.Id == currentItem.Id }),
                  idx + 1 < episodes.count else {
                PLog.add(.episodes, "autoplay: no next episode (end of series)")
                return
            }
            let next = episodes[idx + 1]
            PLog.add(.episodes, "autoplay next -> \(next.Id) \(next.Name)")
            switchEpisode(next)
        }
    }

    // MARK: - Media badges (HDR / Dolby / resolution / codec / audio)

    private func refreshBadges(for item: EmbyItem) {
        if item.MediaSources != nil {
            mediaBadges = computeBadges(item)
            return
        }
        mediaBadges = []
        Task {
            if let d = try? await client.fetchItemDetail(id: item.Id) {
                mediaBadges = computeBadges(d)
            }
        }
    }

    /// Dynamic range from the server's stream metadata for one video
    /// stream. Single source of truth for the range wording: the
    /// badge row (computeBadges) renders from it, and the status
    /// pill falls back to those same badges. HDR10+ collapses into
    /// .hdrPQ here; computeBadges re-checks the HDR10+ condition to
    /// keep its exact badge text.
    private func serverDynamicRange(_ v: EmbyMediaStream) -> MPVDynamicRange {
        let rangeType = (v.VideoRangeType ?? "").uppercased()
        let range = (v.VideoRange ?? "").uppercased()
        let profile = (v.Profile ?? "").lowercased()
        let disp = (v.DisplayTitle ?? "").uppercased()
        let transfer = (v.ColorTransfer ?? "").lowercased()
        // Servers spell Dolby Vision several ways ("Dolby Vision",
        // "DOVI", "DOVIWithHDR10", ...). Match loosely on any of the
        // three text fields or the badge silently disappears.
        let dvText = [rangeType, range, disp].contains {
            $0.contains("DOLBY") || $0.contains("VISION") || $0.contains("DOVI")
        }
        if dvText || profile.contains("dvhe") || profile.contains("dvav") || profile.contains("dvh1") {
            return .dolbyVision
        }
        if rangeType.contains("HDR10PLUS") || rangeType.contains("HDR10+") || disp.contains("HDR10+")
            || range == "HDR10" || rangeType == "HDR10" || transfer == "smpte2084" {
            return .hdrPQ
        }
        if range == "HLG" || transfer == "arib-std-b67" {
            return .hlg
        }
        if range == "SDR" || rangeType == "SDR" {
            return .sdr
        }
        return .unknown
    }

    private func computeBadges(_ item: EmbyItem) -> [String] {
        guard let streams = client.bestMediaSource(for: item)?.MediaStreams else { return [] }
        var out: [String] = []
        let videos = streams.filter { $0.type == "Video" }
        let v = videos.max { (($0.Width ?? 0) * ($0.Height ?? 0)) < (($1.Width ?? 0) * ($1.Height ?? 0)) }
        if let v {
            // Resolution + dynamic range render as ONE merged badge
            // per the user (2026-12-03), e.g. "4K 杜比视界" / "4K HDR10".
            let w = v.Width ?? item.Width ?? 0
            let h = v.Height ?? item.Height ?? 0
            var resText = ""
            if h >= 2000 || w >= 3800 {
                resText = "4K"
            } else if h >= 1000 || w >= 1900 {
                resText = "1080P"
            } else if h >= 700 || w >= 1200 {
                resText = "720P"
            }
            var rangeText = ""
            switch serverDynamicRange(v) {
            case .dolbyVision:
                rangeText = "杜比视界"
            case .hdrPQ:
                let rangeType = (v.VideoRangeType ?? "").uppercased()
                let disp = (v.DisplayTitle ?? "").uppercased()
                if rangeType.contains("HDR10PLUS") || rangeType.contains("HDR10+") || disp.contains("HDR10+") {
                    rangeText = "HDR10+"
                } else {
                    rangeText = "HDR10"
                }
            case .hlg:
                rangeText = "HLG"
            case .sdr, .unknown:
                break
            }
            let merged = [resText, rangeText].filter { !$0.isEmpty }.joined(separator: " ")
            if !merged.isEmpty {
                out.append(merged)
            }
            switch (v.Codec ?? "").lowercased() {
            case "hevc": out.append("HEVC")
            case "av1": out.append("AV1")
            case "vp9": out.append("VP9")
            case "h264": out.append("H.264")
            default: break
            }
            if v.BitDepth == 10 {
                out.append("10bit")
            }
        }
        let audios = streams.filter { $0.type == "Audio" }
        let a = audios.first { $0.IsDefault == true } ?? audios.first
        if let a {
            let profile = a.Profile ?? ""
            let disp = a.DisplayTitle ?? ""
            let codec = (a.Codec ?? "").lowercased()
            if profile.localizedCaseInsensitiveContains("atmos") || disp.localizedCaseInsensitiveContains("atmos") {
                out.append("杜比全景声")
            } else if profile.localizedCaseInsensitiveContains("dts:x") || disp.localizedCaseInsensitiveContains("dts:x") {
                out.append("DTS:X")
            } else if codec == "truehd" {
                out.append("TrueHD")
            } else if profile.localizedCaseInsensitiveContains("dts-hd ma") || disp.localizedCaseInsensitiveContains("dts-hd ma") {
                out.append("DTS-HD MA")
            } else if codec == "eac3" {
                out.append("杜比数字+")
            } else if codec == "dts" {
                out.append("DTS")
            }
        }
        return out
    }

    // MARK: - Player gestures (double-tap / drag seek / side adjust)

    private func doubleTapSeek(location: CGPoint) {
        let w = max(sceneScreen?.bounds.width ?? 0, 1)
        let delta: Double = location.x > w / 2 ? 15 : -15
        PLog.add(.gesture, "double tap \(delta > 0 ? "seek forward" : "seek back")")
        let target = min(max(sliderValue + delta, 0), max(totalTime, 1))
        userSeek(to: target)
        gestureSeekTarget = target
        pokeControls()
        gestureSeekGen += 1
        let gen = gestureSeekGen
        Task {
            try? await Task.sleep(nanoseconds: 650_000_000)
            if dragKind == 0, gestureSeekGen == gen { gestureSeekTarget = nil }
        }
    }

    private var playerDragGesture: some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { v in
                // 手指一动就是滑动手势（调音量/亮度/进度），不是
                // 长按：加速若已误触发立刻退出（他 2026-12-03
                // 20:17 实报：上下滑调音量也会进 2 倍速——慢起手
                // 的滑动在原地停留超过 0.35 秒被长按抢了先）
                if boostHeld { endBoost() }
                let w = max(sceneScreen?.bounds.width ?? 0, 1)
                let dx = v.translation.width
                let dy = v.translation.height
                if dragKind == 0 {
                    if abs(dx) > abs(dy), gestureSwipeSeek {
                        dragKind = 1
                        dragStartTime = sliderValue
                        PLog.add(.gesture, "horizontal swipe seek")
                    } else if abs(dy) > abs(dx), gestureSideAdjust {
                        dragKind = 2
                        PLog.add(.gesture, "side swipe adjust")
                        dragIsBrightness = v.startLocation.x < w / 2
                        dragStartLevel = dragIsBrightness
                            ? CGFloat(sceneScreen?.brightness ?? 0)
                            : CGFloat(AVAudioSession.sharedInstance().outputVolume)
                    } else {
                        return
                    }
                }
                if dragKind == 1 {
                    let span = min(max(totalTime, 1), 600)
                    gestureSeekTarget = min(max(dragStartTime + Double(dx / w) * span, 0), max(totalTime, 1))
                } else if dragKind == 2 {
                    let value = min(max(dragStartLevel + CGFloat(-dy) / 250, 0), 1)
                    gestureLevelValue = value
                    // 图标跟着大小变（他 2026-12-02 问的）：与实体
                    // 音量键胶囊同款分档——音量静音/小/大三档，
                    // 亮度小/大两档
                    if dragIsBrightness {
                        gestureLevelIcon = value < 0.5 ? "sun.min.fill" : "sun.max.fill"
                    } else {
                        gestureLevelIcon = value <= 0.001 ? "speaker.fill" : (value < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
                    }
                    if dragIsBrightness {
                        sceneScreen?.brightness = value
                    } else {
                        systemVolume = Float(value)
                        SystemVolumeSetter.set(Float(value))
                    }
                }
            }
            .onEnded { _ in
                if dragKind == 1, let t = gestureSeekTarget {
                    userSeek(to: t)
                    pokeControls()
                }
                dragKind = 0
                gestureSeekTarget = nil
                gestureLevelIcon = nil
            }
    }

    // MARK: - Controls plumbing

    /// Hardware volume buttons change the system volume with no
    /// on-screen feedback at all (the hidden MPVolumeView bridge
    /// suppresses the iOS HUD) — his 2026-12-02 report. Watch
    /// outputVolume while the player is open and light up the
    /// same centre capsule the side-swipe gesture uses, for about
    /// a second per press; rapid presses extend it.
    private func startVolumeObservation() {
        volumeObservation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { _, change in
            guard let v = change.newValue else { return }
            Task { @MainActor in
                systemVolume = v
                // The side-swipe gesture drives this HUD itself.
                if dragKind == 2 { return }
                gestureLevelValue = CGFloat(v)
                gestureLevelIcon = v <= 0.001 ? "speaker.fill" : (v < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
                volumeHudGen += 1
                let gen = volumeHudGen
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if volumeHudGen == gen, dragKind != 2 {
                    gestureLevelIcon = nil
                }
            }
        }
    }

    private func skipButton(icon: String, seconds: Double) -> some View {
        Button {
            userSeek(to: min(max(currentTime + seconds, 0), max(totalTime, 0)))
            pokeControls()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 21))
                .foregroundColor(.white)
                .frame(width: 51, height: 51)
                .glassEffect(.clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    private func togglePlay() {
        PLog.add(.ui, "play/pause tapped isPlaying=\(isPlaying) isEnded=\(isEnded)")
        if isEnded {
            seek(to: 0)
            coordinator.playerLayer?.play()
        } else if isPlaying {
            coordinator.playerLayer?.pause()
        } else {
            coordinator.playerLayer?.play()
        }
        pokeControls()
    }

    private func seek(to time: Double) {
        coordinator.playerLayer?.seek(time: time, autoPlay: true) { _ in }
    }

    /// A seek the USER asked for (slider, double-tap, swipe, ±10s
    /// buttons). If he deliberately drags INTO the intro or the
    /// credits, that is his choice: suppress the auto action for
    /// that segment, or the player snatches the playhead away the
    /// moment he lets go (his report, 2026-12-01: "一拖到后面就
    /// 自己跳过了，都不让我手动拖到片尾那里"). The suppression
    /// is NOT an episode-long latch (he rejected that the same
    /// evening, "不能这样"): dragging back to before the
    /// segment's preview window (start - 5s) re-arms the auto
    /// action, so playing through naturally skips again.
    /// Programmatic seeks (the skip itself, restart) keep using
    /// seek(to:) and never touch these flags.
    private func userSeek(to time: Double) {
        userSeeked = true
        if let intro = skipIntroRange {
            if time >= intro.start {
                didSkipIntro = true
                pendingIntroSkip = false
            } else if time < intro.start - 5 {
                didSkipIntro = false
                pendingIntroSkip = false
            }
        }
        if let credits = skipCreditsStart {
            if time >= credits - 1 {
                creditsSuppressed = true
                pendingCreditsSkip = false
                PLog.add(.player, "user seek into credits (\(time) >= \(credits)), auto-advance suppressed")
            } else if time < credits - 5 {
                if creditsSuppressed {
                    PLog.add(.player, "user seek back before credits (\(time) < \(credits - 5)), auto-advance re-armed")
                }
                creditsSuppressed = false
                pendingCreditsSkip = false
            }
        }
        seek(to: time)
    }

    private func toggleControls() {
        PLog.add(.ui, "toggleControls showControls=\(showControls) isPlaying=\(isPlaying)")
        // Pure toggle: the old version refused to hide unless playing,
        // so taps while paused/buffering (or after a dead episode
        // switch) only ever showed the controls - his report of
        // "tap the blank area and the controls won't hide".
        if showControls {
            withAnimation { showControls = false }
            PLog.add(.ui, "controls hidden")
        } else {
            pokeControls()
        }
    }

    private func pokeControls() {
        if !showControls {
            withAnimation { showControls = true }
        }
        // Scrubbing the progress bar (or dragging volume) calls this per
        // frame: hundreds of log writes and timer restarts a second, which
        // is what made his buttons feel laggy (2026-11-29 log flood).
        // Coalesce: at most 4 timer bumps a second still keeps the
        // controls awake through any drag.
        let now = Date()
        if now.timeIntervalSince(lastPokeAt) >= 0.25 {
            lastPokeAt = now
            PLog.add(.ui, "pokeControls, controls shown")
            controlsGeneration += 1
        }
    }

    private func stateName(_ s: MPVPlayerState) -> String {
        switch s {
        case .initialized: return "initialized"
        case .preparing: return "preparing"
        case .readyToPlay: return "readyToPlay"
        case .buffering: return "buffering"
        case .bufferFinished: return "bufferFinished"
        case .paused: return "paused"
        case .playedToTheEnd: return "playedToTheEnd"
        case .error: return "error"
        }
    }

    private func reloadTracks() {
        guard let player = coordinator.playerLayer?.player else {
            PLog.add(.tracks, "track refresh skipped: player is nil")
            return
        }
        let ns = player.naturalSize
        if ns.width > 0, ns.height > 0 {
            // Status pill shows dynamic range only — the user asked
            // for the resolution text (e.g. "1080P") to be removed.
            var label = ""
            switch resolvedDynamicRange(player: player) {
            case .dolbyVision: label = "杜比视界"
            case .hdrPQ: label = "HDR"
            case .hlg: label = "HLG"
            case .sdr, .unknown: break
            }
            resolutionLabel = label
        }
        audioTracks = player.tracks(mediaType: .audio)
        subtitleTracks = player.tracks(mediaType: .subtitle)
        subtitleInfos = coordinator.subtitleModel.subtitleInfos
        selectedSubID = coordinator.subtitleModel.selectedSubtitleInfo?.subtitleID
        // 同一布局反复刷只记一行：原来每次开播同样的 37 条字幕
        // 列表要刷 3 遍进日志，纯噪音（2026-12-04 日志里 44 行）
        let signature = "\(audioTracks.count)|\(subtitleTracks.count)|\(subtitleInfos.count)|\(resolutionLabel)|\(subtitleInfos.map { $0.name }.joined(separator: ","))"
        if signature != lastTrackSignature {
            lastTrackSignature = signature
            PLog.add(.tracks, "tracks refreshed audio=\(audioTracks.count) subtitleTracks=\(subtitleTracks.count) subtitleInfos=\(subtitleInfos.count) label=\(resolutionLabel) [\(subtitleInfos.map { $0.name }.joined(separator: ","))]")
        }
    }

    /// Dynamic range for the status pill. mpv's own measurement
    /// wins, with one exception: Dolby Vision carried as RPU side
    /// data on an HEVC stream (the usual MKV case) has no dvh*
    /// codec tag, so mpv measures it as generic PQ HDR while the
    /// server metadata (already rendered into mediaBadges by
    /// computeBadges) does know it's Dolby Vision — a server Dolby
    /// Vision verdict therefore outranks mpv's .hdrPQ / .unknown,
    /// and is the fallback for everything else mpv can't tell yet.
    private func resolvedDynamicRange(player: MPVPlayer) -> MPVDynamicRange {
        let measured = player.dynamicRange
        if mediaBadges.contains(where: { $0.contains("杜比视界") }), measured == .hdrPQ || measured == .unknown {
            return .dolbyVision
        }
        if measured != .unknown { return measured }
        if mediaBadges.contains(where: { $0.contains("HDR10+") || $0.contains("HDR10") }) {
            return .hdrPQ
        }
        if mediaBadges.contains(where: { $0.contains("HLG") }) {
            return .hlg
        }
        return .unknown
    }

    private func reloadTracksSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            reloadTracks()
        }
        // Embedded subtitle infos reach the coordinator's subtitle model
        // about a second after readyToPlay; refresh once more for them.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            reloadTracks()
        }
    }

    private func formatTime(_ t: Double) -> String {
        guard t.isFinite, t > 0 else { return "00:00" }
        let s = Int(t)
        let h = s / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, sec)
        }
        return String(format: "%02d:%02d", m, sec)
    }

    private func rateText(_ r: Double) -> String {
        r == floor(r) ? String(Int(r)) : String(r)
    }

    // MARK: - Status pill (network speed / clock / battery), liquid glass

    private var statusText: some View {
        // 三样紧凑成一组、整组在顶部正中（磊哥 2026-12-03 定：
        // 删掉 HDR 胶囊后整组重新居中即可，不要把网速和电量
        // 拉到屏幕两头）。
        HStack(spacing: 12) {
            if showSpeed {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down")
                        .font(.caption).bold()
                    Text(speedText)
                }
            }
            if showClock {
                Text(clockText)
            }
            if showBattery {
                HStack(spacing: 4) {
                    Image(systemName: batteryIcon)
                        .foregroundColor(batteryColor)
                    Text(batteryText)
                }
            }
        }
        .font(.caption).bold()
        .foregroundColor(.white.opacity(0.75))
    }

    private var clockText: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: now)
    }

    private var speedText: String {
        guard let spd = netSpeedBps else { return "-- KB/s" }
        if spd >= 1_048_576 { return String(format: "%.1f MB/s", Double(spd) / 1_048_576) }
        if spd >= 1024 { return "\(spd / 1024) KB/s" }
        return "\(spd) B/s"
    }

    private var batteryText: String {
        batteryLevel >= 0 ? "\(Int(batteryLevel * 100))%" : "--"
    }

    /// 电池图标颜色（他 2026-12-03 20:34 定的）：充电中绿色、
    /// 低于 20% 红色、其余跟随状态条的白色；充电优先于低电量。
    /// 只染图标，百分比数字不动
    private var batteryColor: Color {
        let state = UIDevice.current.batteryState
        if state == .charging || state == .full { return .green }
        if batteryLevel >= 0, batteryLevel < 0.20 { return .red }
        return .white.opacity(0.75)
    }

    private var batteryIcon: String {
        let state = UIDevice.current.batteryState
        if state == .charging || state == .full {
            return "battery.100.bolt"
        }
        switch batteryLevel {
        case 0.87...: return "battery.100"
        case 0.62...: return "battery.75"
        case 0.37...: return "battery.50"
        case 0.12...: return "battery.25"
        default: return "battery.0"
        }
    }

    private func refreshStatus() {
        now = Date()
        batteryLevel = UIDevice.current.batteryLevel
        applyScaleMode()
        // The rate is computed in the player layer itself
        // (10 s window over its own stream-pos samples); this
        // view only formats it. UI-side differencing of the
        // cumulative counter showed 0 on device while the
        // counter advanced (2026-12-04 logs), so it is gone.
        if let info = coordinator.playerLayer?.player.dynamicInfo {
            netSpeedBps = info.bytesPerSecond
        }
        if coordinator.state.isPlaying {
            if watchItemId != currentItem.Id {
                watchItemId = currentItem.Id
                watchSeconds = 0
            }
            watchSeconds += 1
        }
        // The uiSpeed audit that indicted the dead inline
        // timers was removed once the fix verified on device
        // (2026-12-04 22:59 log: audit lines every 5 s, rates
        // flowing, net == layer rate throughout).
    }

    /// Flush the accumulated real playing time into the history
    /// store (under 5 s isn't worth a chart entry).
    private func flushWatchTime() {
        guard watchSeconds >= 5, !watchItemId.isEmpty else {
            watchSeconds = 0
            return
        }
        PlayHistoryStore.addDuration(itemId: watchItemId, seconds: watchSeconds)
        watchSeconds = 0
    }

    // MARK: - Emby playback reporting

    private func setupReporting() {
        // Which delivery route this item is playing through —
        // logged at every item start (his 2026-12-04 standing
        // rule: the log is written before there is a problem to
        // explain, so a slow or failed start already has its
        // route on record).
        let route: String
        if localFallbackItemId != currentItem.Id,
           localURLItemId == currentItem.Id,
           GuangyaResolver.cachedURL(forDirectURL: client.remoteDirectURL(currentItem)) != nil {
            route = "guangya-local"
        } else if relayFallbackItemId == currentItem.Id {
            route = "relay-fallback"
        } else if resolvedFallbackItemId != currentItem.Id,
                  client.resolvedDirectURL(currentItem) != nil {
            route = "resolved-cdn"
        } else {
            route = "direct"
        }
        PLog.add(.player, "play route=\(route) host=\(playURL.host ?? "?") item=\(currentItem.Id)")
        let box = progress.box
        box.startSeconds = Double(currentItem.resumeTicks) / 10_000_000
        box.sawPosition = false
        userSeeked = false
        lastTrackSignature = ""
        coordinator.onPlay = { current, total, buffered in
            if current > 0 { box.sawPosition = true }
            box.seconds = current
            box.total = total
            box.buffered = buffered
            currentTime = current
            totalTime = total
            bufferedTime = buffered
            if !isSeeking {
                sliderValue = current
            }
            // Community segments, 预告式: the notice capsule shows
            // ~5s ahead; untouched, the skip fires when the segment
            // starts; tapped, this one skip is cancelled (the
            // capsule doesn't advertise it). Resuming INTO a
            // segment skips it right away.
            if !isSeeking, let intro = skipIntroRange, !didSkipIntro, !introSkipDeclined {
                if pendingIntroSkip {
                    if current >= intro.start {
                        pendingIntroSkip = false
                        didSkipIntro = true
                        PLog.add(.player, "skip intro \(intro.start)->\(intro.end)")
                        seek(to: intro.end)
                        showSkipToast("已跳过片头")
                    } else if current < intro.start - 6 || current > intro.end {
                        pendingIntroSkip = false
                    }
                } else if current >= intro.start, current < intro.end - 0.5 {
                    didSkipIntro = true
                    PLog.add(.player, "skip intro (resumed inside) \(intro.start)->\(intro.end)")
                    seek(to: intro.end)
                    showSkipToast("已跳过片头")
                } else if current >= intro.start - 5, current < intro.start {
                    pendingIntroSkip = true
                }
            }
            if !isSeeking, let credits = skipCreditsStart, current > 0,
               currentItem.type == "Episode", !didAutoAdvance, !creditsSkipDeclined, !creditsSuppressed {
                if pendingCreditsSkip {
                    if current >= credits {
                        pendingCreditsSkip = false
                        PLog.add(.player, "credits reached, autoplay next")
                        autoPlayNext()
                    } else if current < credits - 6 {
                        pendingCreditsSkip = false
                    }
                } else if current >= credits {
                    autoPlayNext()
                } else if current >= credits - 5 {
                    pendingCreditsSkip = true
                }
            }
            // Up-next countdown: resolve the next episode once
            // the tail is near (checked once per item).
            if currentItem.type == "Episode", total > 0,
               current > 0, total - current <= 30, !upNextChecked {
                upNextChecked = true
                Task { await resolveUpNext() }
            }
        }
        // Reports are sequenced BEHIND the session fetch: the
        // 2026-12-03 00:07 log showed every report racing ahead
        // of it (playing/progress/stopped all http=400, switch
        // 404) while the fetch itself always lands 200. So:
        // fetch first, THEN send Playing with the session id;
        // progress ticks skip until the id is on hand; stopped
        // awaits the same task (see reportStopped).
        progress.box.playSessionId = nil
        let startedItemId = currentItem.Id
        let fetchTask = Task<String?, Never> {
            await client.fetchPlaySessionId(itemId: startedItemId)
        }
        progress.box.sessionTask = fetchTask
        Task {
            let sid = await fetchTask.value
            guard currentItem.Id == startedItemId else { return }
            progress.box.playSessionId = sid
            client.reportPlaying(itemId: startedItemId, sessionId: sid)
        }
        loadSkipSegments(for: currentItem)
        // 起播点校正：手里这份条目数据可能是旧的（快速重进同一
        // 集时，上一场退出报的位置还没回到本地数据里——
        // 2026-12-04 15:14 日志实锤：第二场停在 815.9，第三场
        // 却按第一场的书签从约 780 起播，关掉时又把服务器书
        // 签拖回 789.5）。向服务器现查一次：服务器位置明显更
        // 靠前、用户还没手动拖过、且本场还没看出去多远，就程
        // 序化跳过去，并把 box 的起始点同步成校正值（v2.102
        // 的零位兜底按它走）。
        Task {
            guard let fresh = try? await client.fetchItemDetail(id: startedItemId) else {
                PLog.add(.player, "resume check: fetch failed item=\(startedItemId)")
                return
            }
            let serverSeconds = Double(fresh.resumeTicks) / 10_000_000
            guard currentItem.Id == startedItemId, !userSeeked else { return }
            let localStart = box.startSeconds
            let nowSeconds = box.seconds > 0 ? box.seconds : localStart
            // The decision is logged either way (2026-12-04 rule):
            // on 2026-12-04 only the correction branch logged, and
            // the "why did it start from the old spot" question had
            // to be reconstructed from three separate logs.
            let willCorrect = serverSeconds > localStart + 2 && serverSeconds > nowSeconds + 5
                && nowSeconds <= localStart + 20
            PLog.add(.player, "resume check server=\(Int(serverSeconds)) local=\(Int(localStart)) now=\(Int(nowSeconds)) -> \(willCorrect ? "correct" : "keep")")
            guard willCorrect else { return }
            box.startSeconds = serverSeconds
            PLog.add(.player, "resume start corrected \(Int(localStart))->\(Int(serverSeconds)) (stale local data)")
            seek(to: serverSeconds)
        }
    }

    /// Show the top-right glass toast for ~2.5 seconds; a second
    /// skip replaces the text and restarts the clock.
    private func showSkipToast(_ text: String) {
        skipToastTask?.cancel()
        withAnimation { skipToastText = text }
        skipToastTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation { skipToastText = nil }
        }
    }

    /// One TheIntroDB lookup per played item. A miss (series not in
    /// the community database) leaves both ranges empty and nothing
    /// changes on screen.
    private func loadSkipSegments(for item: EmbyItem) {
        skipIntroRange = nil
        skipCreditsStart = nil
        didSkipIntro = false
        pendingIntroSkip = false
        introSkipDeclined = false
        pendingCreditsSkip = false
        creditsSkipDeclined = false
        creditsSuppressed = false
        upNextItem = nil
        upNextChecked = false
        guard skipSegmentsEnabled, item.type == "Episode" || item.type == "Movie" else { return }
        Task {
            // 本地缓存：同一集的片头片尾数据基本不变，缓存一周，
            // 免得每次打开都现查社区库（2026-12-04 15:13 实测现
            // 查花了 2 秒，跳过提示可能赶不上片头窗口）。社区库
            // 没有的（未命中）也缓存，1 天后再重试。
            let cacheKey = "\(item.Id)|\(item.RunTimeTicks ?? 0)"
            if let hit = SkipSegmentsCache.get(cacheKey) {
                guard currentItem.Id == item.Id else { return }
                if let intro = hit.intro { skipIntroRange = intro }
                skipCreditsStart = hit.credits
                PLog.add(.player, "segments src=cache intro=\(hit.intro.map { "\($0.start)-\($0.end)" } ?? "none") credits=\(hit.credits.map { "\($0)" } ?? "none")")
                return
            }
            guard let tmdbId = await TMDBClient.shared.tmdbId(for: item) else { return }
            let durationMs = item.RunTimeTicks.map { Int($0 / 10_000) }
            let season = item.type == "Episode" ? item.ParentIndexNumber : nil
            let episode = item.type == "Episode" ? item.IndexNumber : nil
            let primary = await IntroDBClient.shared.segments(
                tmdbId: tmdbId, season: season, episode: episode, durationMs: durationMs)
            var intro: (start: Double, end: Double)?
            if let primary, primary.introEnd > 0 { intro = (primary.introStart, primary.introEnd) }
            var credits = primary?.creditsStart
            var source = "theintrodb"
            // Per-kind fallback: SkipDB fills only what TheIntroDB
            // left empty (he approved the second source 2026-12-01).
            if intro == nil || credits == nil,
               let imdbId = await TMDBClient.shared.imdbId(for: item),
               let fill = await SkipDBClient.shared.segments(
                   imdbId: imdbId, season: season, episode: episode,
                   durationSec: item.RunTimeTicks.map { Int($0 / 10_000_000) }) {
                if intro == nil, fill.introEnd > 0 {
                    intro = (fill.introStart, fill.introEnd)
                    source += "+skipdb"
                }
                if credits == nil, fill.creditsStart != nil {
                    credits = fill.creditsStart
                    if !source.contains("skipdb") { source += "+skipdb" }
                }
            }
            SkipSegmentsCache.set(cacheKey, intro: intro, credits: credits)
            guard currentItem.Id == item.Id else { return }
            if let intro { skipIntroRange = intro }
            skipCreditsStart = credits
            PLog.add(.player, "segments src=\(source) intro=\(intro.map { "\($0.start)-\($0.end)" } ?? "none") credits=\(credits.map { "\($0)" } ?? "none")")
        }
    }

    private func reportProgress() {
        if audioTracks.isEmpty && subtitleTracks.isEmpty {
            reloadTracks()
        }
        let sel = coordinator.subtitleModel.selectedSubtitleInfo
        PLog.add(.tracks, "subtitle state selected=\(sel?.name ?? "none") cues=\(coordinator.subtitleModel.parts.count)")
        let ticks = Int64(max(0, reportSeconds()) * 10_000_000)
        // The local copy is written BEFORE the session guard:
        // it must land even when the server report is skipped
        // or fails (his 2026-12-04 23:30 ask).
        client.noteLocalProgress(itemId: currentItem.Id, ticks: ticks)
        // No session id yet -> skip this tick; a bare report is
        // exactly what the server 400s (2026-12-03 log).
        guard let sid = progress.box.playSessionId else { return }
        PLog.add(.player, "report progress ticks=\(ticks)")
        client.reportProgress(itemId: currentItem.Id,
                              positionTicks: ticks,
                              isPaused: !coordinator.state.isPlaying,
                              sessionId: sid)
    }

    /// 上报用的位置秒数：优先播放器此刻的真实位置，计数器
    /// （onPlay 回调喂的 box.seconds）只作兜底——自动连播接管
    /// 预取文件时计数器曾停在 0，上报出去的位置就是 0
    private func reportSeconds() -> Double {
        let live = coordinator.playerLayer?.currentPosition ?? 0
        return live > 0 ? live : progress.box.seconds
    }

    private func reportStopped() {
        let box = progress.box
        guard !box.stoppedReported else { return }
        box.stoppedReported = true
        var ticks = Int64(max(0, reportSeconds()) * 10_000_000)
        if ticks == 0 && !box.sawPosition && box.startSeconds > 0 {
            // 还没真正播起来就关了：用起始位置报，别把书签冲成 0
            ticks = Int64(box.startSeconds * 10_000_000)
            PLog.add(.player, "report stopped: no position seen, using start position")
        }
        PLog.add(.player, "report stopped ticks=\(ticks)")
        client.noteLocalProgress(itemId: currentItem.Id, ticks: ticks)
        let itemId = currentItem.Id
        if let sid = box.playSessionId {
            client.reportStopped(itemId: itemId, positionTicks: ticks,
                                 sessionId: sid)
        } else if let task = box.sessionTask {
            // Quick exits raced the fetch (his 00:03:46 stopped
            // went out 2s after entry, before the session
            // landed): wait for it, then report with the id.
            Task {
                let sid = await task.value
                client.reportStopped(itemId: itemId, positionTicks: ticks,
                                     sessionId: sid)
            }
        } else {
            client.reportStopped(itemId: itemId, positionTicks: ticks,
                                 sessionId: nil)
        }
    }
}

/// @StateObject needs an ObservableObject; this thin wrapper just holds the box.
final class PlaybackProgressBoxWrapper: ObservableObject {
    let box = PlaybackProgressBox()
}


/// Renders the current subtitle parts from the engine's subtitle model.
/// Since the mpv switch (v2.45) mpv renders subtitles natively (libass /
/// bitmap), so the model never produces parts and this overlay draws
/// nothing; it stays wired so the chrome layout is untouched, and the
/// subtitle style settings reach mpv as sub-* properties instead.
/// Single/double tap handling for the player surface: when
/// double-tap seek is enabled the double tap must win over the
/// single tap (exclusive composition), otherwise the single tap
/// toggles the controls immediately, with no waiting.
struct PlayerTapGestures: ViewModifier {
    let doubleTapEnabled: Bool
    let onSingle: () -> Void
    let onDouble: (CGPoint) -> Void

    func body(content: Content) -> some View {
        if doubleTapEnabled {
            content.gesture(
                SpatialTapGesture(count: 2)
                    .onEnded { onDouble($0.location) }
                    .exclusively(before: SpatialTapGesture(count: 1)
                        .onEnded { _ in onSingle() })
            )
        } else {
            content.onTapGesture { onSingle() }
        }
    }
}

extension Color {
    /// Parses "#RRGGBB"; the legacy names from the first subtitle
    /// settings version ("white"/"yellow"/"cyan") still resolve.
    init(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespaces).lowercased()
        switch s {
        case "white": s = "#ffffff"
        case "yellow": s = "#ffff00"
        case "cyan": s = "#00ffff"
        default: break
        }
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        self.init(
            red: Double((v >> 16) & 0xFF) / 255,
            green: Double((v >> 8) & 0xFF) / 255,
            blue: Double(v & 0xFF) / 255
        )
    }

    func hexString() -> String {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}

/// Subtitle outline + shadow: the outline is four zero-blur shadows in
/// the cardinal directions, the shadow one soft drop shadow. Disabled
/// pieces render with a clear color so the chain stays static.
struct SubtitleTextStyle: ViewModifier {
    let outlineOn: Bool
    let outlineColor: Color
    let shadowOn: Bool
    let shadowColor: Color

    func body(content: Content) -> some View {
        content
            .shadow(color: shadowOn ? shadowColor : .clear, radius: shadowOn ? 3 : 0, x: 0, y: shadowOn ? 2 : 0)
            .shadow(color: outlineOn ? outlineColor : .clear, radius: 0, x: outlineOn ? 1.3 : 0, y: 0)
            .shadow(color: outlineOn ? outlineColor : .clear, radius: 0, x: outlineOn ? -1.3 : 0, y: 0)
            .shadow(color: outlineOn ? outlineColor : .clear, radius: 0, x: 0, y: outlineOn ? 1.3 : 0)
            .shadow(color: outlineOn ? outlineColor : .clear, radius: 0, x: 0, y: outlineOn ? -1.3 : 0)
    }
}

/// Colour well with a liquid-glass rim (his call: the subtitle
/// panel's colour discs get glass borders, not the native picker's
/// plain ring). The colour disc sits inside a slightly larger glass
/// circle. Tapping does NOT open any sheet — the settings panel
/// itself flips to its colour sub-page (his 2026-12-01 call: the
/// system colour panel was cancelled, then the palette sheet was
/// still too "full-screen"; selection belongs inside the panel).
struct GlassColorWell: View {
    var color: Binding<Color>
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ZStack {
                Circle()
                    .frame(width: 27, height: 27)
                    .glassEffect(.clear, in: Circle())
                Circle()
                    .fill(color.wrappedValue)
                    .frame(width: 21, height: 21)
            }
            .frame(width: 27, height: 27)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

struct SubtitleOverlay: View {
    @ObservedObject var model: MPVSubtitleModel
    var bottomPadding: CGFloat = 92
    @AppStorage("sub_font_size") private var fontSize: Double = 16
    @AppStorage("sub_bold") private var fontBold: Bool = true
    @AppStorage("sub_color") private var colorName: String = "#FFFFFF"
    @AppStorage("sub_opacity") private var fontOpacity: Double = 1.0
    @AppStorage("sub_outline") private var outlineOn: Bool = true
    @AppStorage("sub_outline_color") private var outlineColorHex: String = "#000000"
    @AppStorage("sub_shadow") private var shadowOn: Bool = true
    @AppStorage("sub_shadow_color") private var shadowColorHex: String = "#000000"

    private var textColor: Color { Color(hexString: colorName).opacity(fontOpacity) }

    var body: some View {
        VStack {
            Spacer()
            VStack(spacing: 4) {
                ForEach(model.parts) { part in
                    if let img = part.image {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 64 * fontSize / 16)
                    } else if let text = part.text?.string, !text.isEmpty {
                        Text(text)
                            .font(.system(size: fontSize, weight: fontBold ? .bold : .regular))
                            .foregroundColor(textColor)
                            .modifier(SubtitleTextStyle(
                                outlineOn: outlineOn,
                                outlineColor: Color(hexString: outlineColorHex),
                                shadowOn: shadowOn,
                                shadowColor: Color(hexString: shadowColorHex)))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.5))
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                }
            }
            .padding(.horizontal, 30)
        }
        .padding(.bottom, bottomPadding)
        .allowsHitTesting(false)
    }
}

/// iOS only lets an app change the system volume through an
/// MPVolumeView's internal slider, so a hidden one lives in the
/// chrome and this helper pokes its slider for the custom UI.
enum SystemVolumeSetter {
    static weak var slider: UISlider?

    static func set(_ value: Float) {
        slider?.value = value
        slider?.sendActions(for: .valueChanged)
    }
}

struct SystemVolumeBridge: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        v.clipsToBounds = true
        findSlider(in: v)
        hideRouteButton(in: v)
        return v
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        if SystemVolumeSetter.slider == nil { findSlider(in: uiView) }
        hideRouteButton(in: uiView)
    }

    /// showsRouteButton is deprecated; hide the route button
    /// subview directly (the view is 1x1 and clipped anyway, this
    /// only exists to drive the system volume slider).
    private func hideRouteButton(in view: MPVolumeView) {
        DispatchQueue.main.async {
            for sub in view.subviews where sub is UIButton {
                sub.isHidden = true
            }
        }
    }

    private func findSlider(in view: MPVolumeView) {
        DispatchQueue.main.async {
            if let s = view.subviews.compactMap({ $0 as? UISlider }).first {
                SystemVolumeSetter.slider = s
            }
        }
    }
}

/// AirPlay route picker for the player's top-left capsule.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = .white
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
