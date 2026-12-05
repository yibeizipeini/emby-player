//
//  MPVPlayerCore.swift
//  EmbyPlayer
//
//  Playback engine facade backed by mpv (MPVKit 1.1.0-n9.0.2, LGPL
//  product "MPVKit", libmpv + FFmpeg n9.0.2). This file replaced the
//  KSPlayer 2.3.4 engine in v2.45; PlayerScreen's UI is unchanged and
//  talks to the same-shaped facade it used before:
//
//    MPVPlayerView (+ Coordinator)  ~ the SwiftUI player view
//    MPVPlayerLayer                 ~ owns one mpv handle via the VC
//    MPVPlayer                      ~ rate / content mode / tracks
//    MPVPlayerTrack                 ~ one audio/subtitle/video track
//    MPVSubtitleModel               ~ subtitle list + selection mirror
//
//  Rendering follows MPVKit's Demo-iOS Metal path: the mpv "wid" is a
//  CAMetalLayer, vo=gpu-next, gpu-api=vulkan, gpu-context=moltenvk,
//  hwdec=videotoolbox. Subtitles are rendered natively by mpv
//  (libass for text, native bitmap rendering for PGS/DVB), so
//  MPVSubtitleModel.parts always stays empty and the app's
//  SubtitleOverlay draws nothing; the subtitle style settings are
//  mapped onto mpv sub-* properties instead (see applySubtitleStyle).
//
//  Playback state is synthesized from mpv property observations
//  (pause / paused-for-cache / eof-reached / time-pos / duration)
//  plus the START_FILE / FILE_LOADED / END_FILE events.
//

import AVFoundation
import Foundation
import Libmpv
import SwiftUI
import UIKit

// MARK: - State (same cases and isPlaying semantics as the old engine)

public enum MPVPlayerState: CustomStringConvertible {
    case initialized
    case preparing
    case readyToPlay
    case buffering
    case bufferFinished
    case paused
    case playedToTheEnd
    case error

    public var description: String {
        switch self {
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

    /// Matches the old engine exactly: "playing" only while data is
    /// flowing (buffering counts, paused / readyToPlay do not).
    public var isPlaying: Bool { self == .buffering || self == .bufferFinished }
}

// MARK: - Options

public final class MPVOptions {
    /// Resume position in seconds; applied through mpv's "start"
    /// property when the file is loaded.
    public var startPlayTime: TimeInterval = 0
    /// Kept for shape parity with the old options object. mpv decodes
    /// image subtitles natively the moment a track is selected, so
    /// there is nothing to configure here.
    public var isSeekImageSubtitle: Bool = false
    /// Detail-page precache mode (his ask 2026-12-02): this instance
    /// exists only to buffer the play target ahead of time. It loads
    /// paused, with no audio track and no audio session; PlayerScreen
    /// adopts the very same instance on play so the buffered data
    /// is what actually plays. Cache cap is the full 500 MB like a
    /// normal player (his word 2026-12-02).
    public var precache: Bool = false
    public init() {}
}

// MARK: - Subtitle info / parts / model

public protocol MPVSubtitleInfo: AnyObject, Hashable, Identifiable {
    var subtitleID: String { get }
    var name: String { get }
    var isEnabled: Bool { get set }
}

public extension MPVSubtitleInfo {
    var id: String { subtitleID }
    func hash(into hasher: inout Hasher) {
        hasher.combine(subtitleID)
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.subtitleID == rhs.subtitleID
    }
}

/// One rendered subtitle cue. mpv renders subtitles itself, so the
/// model never produces parts; the type exists so SubtitleOverlay in
/// PlayerScreen keeps its exact shape (it iterates an empty array).
public struct MPVSubtitlePart: Identifiable {
    public let id = UUID()
    public var start: TimeInterval = 0
    public var end: TimeInterval = 0
    public var text: NSAttributedString?
    public var image: UIImage?
    public init() {}
}

public final class MPVSubtitleModel: ObservableObject {
    @Published public private(set) var subtitleInfos: [any MPVSubtitleInfo] = []
    @Published public private(set) var parts: [MPVSubtitlePart] = []

    /// Selection changes drive the engine through the track's
    /// isEnabled setter, exactly like the old subtitle model did.
    /// Track-to-track switches go straight to the new sid in ONE
    /// property write: the old flow first wrote sid=no (tearing
    /// the subtitle pipeline down) and then sid=new (building it
    /// back up), which hitched visibly on every switch (his
    /// 2026-12-02 report). The disable-first path stays for
    /// switches to nil or to a non-mpv (external) subtitle, where
    /// the old mpv track really must be turned off.
    public var selectedSubtitleInfo: (any MPVSubtitleInfo)? {
        didSet {
            if let oldValue, oldValue.subtitleID != selectedSubtitleInfo?.subtitleID,
               !(selectedSubtitleInfo is MPVPlayerTrack) {
                oldValue.isEnabled = false
            }
            selectedSubtitleInfo?.isEnabled = true
        }
    }

    public init() {}

    /// Engine-side sync after the track list or mpv's own subtitle
    /// selection changed. Skips the assignment when the selection is
    /// unchanged so a refresh doesn't re-trigger engine selection.
    func updateInfos(_ infos: [any MPVSubtitleInfo], selectedID: String?) {
        subtitleInfos = infos
        let sel = infos.first { $0.subtitleID == selectedID }
        if sel?.subtitleID != selectedSubtitleInfo?.subtitleID {
            selectedSubtitleInfo = sel
        }
    }
}

/// Display label for an mpv audio codec name, for the audio
/// panel's badge ("ac3" -> "AC3", "truehd" -> "TrueHD").
func mpvVideoCodecLabel(_ codec: String) -> String {
    switch codec.lowercased() {
    case "hevc": return "HEVC"
    case "h264": return "H.264"
    case "av1": return "AV1"
    case "vp9": return "VP9"
    case "mpeg4": return "MPEG-4"
    case "vc1": return "VC-1"
    default: return codec.uppercased()
    }
}

func mpvSubCodecLabel(_ codec: String) -> String {
    switch codec.lowercased() {
    case "subrip": return "SRT"
    case "ass", "ssa": return "ASS"
    case "hdmv_pgs_subtitle", "pgssub": return "PGS"
    case "dvd_subtitle": return "VobSub"
    case "webvtt": return "WebVTT"
    case "mov_text": return "TX3G"
    default: return codec.uppercased()
    }
}

func mpvAudioCodecLabel(_ codec: String) -> String {
    switch codec.lowercased() {
    case "ac3": return "AC3"
    case "eac3": return "EAC3"
    case "dts": return "DTS"
    case "truehd": return "TrueHD"
    case "aac": return "AAC"
    case "flac": return "FLAC"
    case "alac": return "ALAC"
    case "opus": return "Opus"
    case "mp3": return "MP3"
    case "pcm_s16le", "pcm_s24le", "pcm_s32le", "pcm_f32le": return "PCM"
    default: return codec.uppercased()
    }
}

// MARK: - Tracks

public final class MPVPlayerTrack: MPVSubtitleInfo {
    /// mpv's per-file track id (the value aid/sid/vid take).
    public let trackID: Int32
    public let mediaType: AVMediaType
    public let name: String
    public let languageCode: String?
    public let codec: String?
    /// Audio-only detail badge text ("AC3 5.1", "AAC 2.0"):
    /// codec + channel layout, drawn boxed at the row's right
    /// edge in the audio panel. Empty for non-audio tracks.
    public let detail: String
    /// Back-reference used to read and drive the live selection.
    weak var layer: MPVPlayerLayer?

    public var subtitleID: String { "mpv-\(mediaType.rawValue)-\(trackID)" }

    init(trackID: Int32, mediaType: AVMediaType, name: String, languageCode: String?, codec: String?, detail: String = "") {
        self.trackID = trackID
        self.mediaType = mediaType
        self.name = name
        self.languageCode = languageCode
        self.codec = codec
        self.detail = detail
    }

    /// Live selection state, read straight from mpv (aid/sid/vid), so
    /// menus always show the track that is actually playing.
    public var isEnabled: Bool {
        get {
            guard let vc = layer?.viewController else { return false }
            switch mediaType {
            case .audio: return vc.getInt("aid") == Int64(trackID)
            case .subtitle: return vc.getInt("sid") == Int64(trackID)
            case .video: return vc.getInt("vid") == Int64(trackID)
            default: return false
            }
        }
        set {
            guard let vc = layer?.viewController else { return }
            if newValue {
                switch mediaType {
                case .audio: vc.setPropertyInt("aid", Int64(trackID))
                case .subtitle: vc.setPropertyInt("sid", Int64(trackID))
                case .video: vc.setPropertyInt("vid", Int64(trackID))
                default: break
                }
            } else if mediaType == .subtitle, vc.getInt("sid") == Int64(trackID) {
                vc.setPropertyString("sid", "no")
            }
        }
    }
}

// MARK: - Dynamic info (network speed pill)

public struct MPVDynamicInfo {
    /// Cumulative bytes pulled from the stream (stream-pos).
    public var bytesRead: Int64
    /// Download rate computed IN THE LAYER from its own
    /// stream-pos samples (10 s window). The UI used to
    /// difference bytesRead itself once a second and showed
    /// 0 on device even while this counter advanced in the
    /// very same sessions (logs 2026-12-04 22:20/22:24) — the
    /// sampling now lives next to the counter it measures,
    /// and the UI only formats the result.
    public var bytesPerSecond: Int64
}

// MARK: - Dynamic range (measured from the playing stream)

/// What mpv itself reports about the current video's dynamic range.
/// `.unknown` means "no signal yet" (no file / no params), which is
/// deliberately distinct from `.sdr` ("params read, definitely SDR")
/// so the UI can fall back to server metadata only for `.unknown`.
public enum MPVDynamicRange {
    case sdr
    case hdrPQ
    case hlg
    case dolbyVision
    case unknown
}

/// Media-info rows measured by mpv from the actually loaded
/// file; see MPVPlayer.streamProbe().
public struct MPVStreamProbe {
    public var videoText: String?
    public var rangeText: String?
    public var audioTexts: [String] = []
    public var subTexts: [String] = []
    public var hasData: Bool {
        videoText != nil || !audioTexts.isEmpty || !subTexts.isEmpty
    }
}

// MARK: - Player (rate / content mode / tracks facade)

public final class MPVPlayer {
    weak var layer: MPVPlayerLayer?
    private var storedRate: Float = 1.0
    private var storedContentMode: UIView.ContentMode = .scaleAspectFit

    public var playbackRate: Float {
        get { storedRate }
        set {
            storedRate = newValue
            layer?.viewController.setPropertyDouble("speed", Double(newValue))
        }
    }

    /// Maps onto mpv scaling: fit = keepaspect + panscan 0,
    /// fill = keepaspect + panscan 1 (crop), stretch = keepaspect off.
    public var contentMode: UIView.ContentMode {
        get { storedContentMode }
        set {
            storedContentMode = newValue
            applyContentMode()
        }
    }

    func applyContentMode() {
        guard let vc = layer?.viewController else { return }
        switch storedContentMode {
        case .scaleAspectFill:
            vc.setPropertyString("keepaspect", "yes")
            vc.setPropertyDouble("panscan", 1.0)
        case .scaleToFill:
            vc.setPropertyString("keepaspect", "no")
            vc.setPropertyDouble("panscan", 0.0)
        default:
            vc.setPropertyString("keepaspect", "yes")
            vc.setPropertyDouble("panscan", 0.0)
        }
    }

    /// Re-applied on every FILE_LOADED: a fresh file resets mpv's
    /// speed to 1.0 and the UI's rate / scale choices must win.
    func applyRateAndContentMode() {
        if storedRate != 1.0 {
            layer?.viewController.setPropertyDouble("speed", Double(storedRate))
        }
        applyContentMode()
    }

    public var naturalSize: CGSize {
        guard let vc = layer?.viewController else { return .zero }
        let w = vc.getInt("video-params/w")
        let h = vc.getInt("video-params/h")
        if w > 0, h > 0 { return CGSize(width: CGFloat(w), height: CGFloat(h)) }
        return CGSize(width: vc.getDouble("width"), height: vc.getDouble("height"))
    }

    /// Dynamic range of the playing video, measured by mpv.
    /// Dolby Vision is recognised by the container codec tag of the
    /// selected video track (dvh1/dvhe/dvav in track-list codec);
    /// DV carried as RPU side data on a plain "hevc" stream (the
    /// usual MKV case) has no such tag and reads as .hdrPQ here —
    /// callers that know better from server metadata should prefer
    /// their own Dolby Vision verdict over .hdrPQ, but never over
    /// an explicit .dolbyVision from here.
    /// Otherwise the transfer function decides: video-params/gamma
    /// is "pq" for HDR (ST 2084) and "hlg" for HLG; any other value
    /// mpv reports (bt.1886, srgb, ...) means SDR. Property names
    /// follow MPVKit's Demo MPVProperty list.
    public var dynamicRange: MPVDynamicRange {
        guard let vc = layer?.viewController else { return .unknown }
        let videos = tracks(mediaType: .video)
        let selected = videos.first { $0.isEnabled } ?? videos.first
        if let codec = selected?.codec?.lowercased(),
           codec.hasPrefix("dvh1") || codec.hasPrefix("dvhe") || codec.hasPrefix("dvav") {
            return .dolbyVision
        }
        switch vc.getString("video-params/gamma")?.lowercased() {
        case "pq": return .hdrPQ
        case "hlg": return .hlg
        case .some(let gamma) where !gamma.isEmpty: return .sdr
        default: break
        }
        // No transfer info (stream not fully loaded yet): BT.2020
        // primaries are a strong HDR hint, anything else is a guess
        // we refuse to make.
        if vc.getString("video-params/primaries")?.lowercased() == "bt.2020" {
            return .hdrPQ
        }
        return .unknown
    }

    public var dynamicInfo: MPVDynamicInfo? {
        guard let layer else { return nil }
        return MPVDynamicInfo(bytesRead: layer.currentBytesRead,
                              bytesPerSecond: layer.currentBytesPerSecond)
    }

    /// Stream facts measured by mpv from the loaded file (media
    /// info fallback, his pick 2026-12-02: his server returns
    /// MediaSources with NO MediaStreams from every endpoint —
    /// detail, full detail and PlaybackInfo all logged bare — so
    /// the detail page's precache instance, which has the play
    /// target's file open, is the only truthful source left).
    public func streamProbe() -> MPVStreamProbe {
        var probe = MPVStreamProbe()
        let videos = tracks(mediaType: .video)
        if let v = videos.first(where: { $0.isEnabled }) ?? videos.first {
            var parts: [String] = []
            let size = naturalSize
            if size.width > 0, size.height > 0 {
                let w = Int(size.width), h = Int(size.height)
                var res = "\(w)×\(h)"
                if h >= 2000 || w >= 3800 { res += " · 4K" }
                else if h >= 1400 { res += " · 1440p" }
                else if h >= 1000 { res += " · 1080p" }
                else if h >= 700 { res += " · 720p" }
                else { res += " · SD" }
                parts.append(res)
            }
            if let c = v.codec, !c.isEmpty {
                parts.append(mpvVideoCodecLabel(c))
            }
            probe.videoText = parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        switch dynamicRange {
        case .dolbyVision: probe.rangeText = "杜比视界"
        case .hdrPQ: probe.rangeText = "HDR"
        case .hlg: probe.rangeText = "HLG"
        case .sdr: probe.rangeText = "SDR"
        case .unknown: break
        }
        probe.audioTexts = tracks(mediaType: .audio).map { t in
            t.detail.isEmpty ? t.name : "\(t.name)（\(t.detail)）"
        }
        probe.subTexts = tracks(mediaType: .subtitle).map { t in
            guard let c = t.codec, !c.isEmpty else { return t.name }
            return "\(t.name)（\(mpvSubCodecLabel(c))）"
        }
        return probe
    }

    public func tracks(mediaType: AVMediaType) -> [MPVPlayerTrack] {
        layer?.cachedTracks.filter { $0.mediaType == mediaType } ?? []
    }

    public func select(track: MPVPlayerTrack) {
        track.isEnabled = true
    }
}

// MARK: - Metal layer (from MPVKit's Demo-iOS, renamed)

final class MPVMetalLayer: CAMetalLayer {
    // Workaround for a MoltenVK quirk that sets drawableSize to 1x1 to
    // forcefully complete the presentation, causing flicker and the
    // drawableSize possibly staying at 1x1.
    // https://github.com/mpv-player/mpv/pull/13651
    override var drawableSize: CGSize {
        get { return super.drawableSize }
        set {
            if Int(newValue.width) > 1 && Int(newValue.height) > 1 {
                super.drawableSize = newValue
            }
        }
    }

    // Hack for target-colorspace-hint: updating
    // wantsExtendedDynamicRangeContent must run on the main thread to
    // activate the screen's EDR mode.
    override var wantsExtendedDynamicRangeContent: Bool {
        get { return super.wantsExtendedDynamicRangeContent }
        set {
            if Thread.isMainThread {
                super.wantsExtendedDynamicRangeContent = newValue
            } else {
                DispatchQueue.main.sync {
                    super.wantsExtendedDynamicRangeContent = newValue
                }
            }
        }
    }
}

// MARK: - Engine delegate (view controller -> layer, always on main)

protocol MPVEngineDelegate: AnyObject {
    func engineDidStartFile()
    func engineDidLoadFile()
    func engineDidEndFile(reason: mpv_end_file_reason, error: Int32)
    func enginePropertyDidChange(_ name: String)
}

// MARK: - mpv view controller (blueprint: MPVKit Demo-iOS Metal path)

public final class MPVPlayerViewController: UIViewController {
    var metalLayer = MPVMetalLayer()
    private var mpv: OpaquePointer!
    private lazy var eventQueue = DispatchQueue(label: "mpv.engine.events", qos: .userInitiated)
    weak var delegate: MPVEngineDelegate?
    var playUrl: URL?
    var playStartTime: TimeInterval = 0
    // Set by the owning layer before the view loads when this
    // instance is a detail-page precache (see MPVOptions.precache).
    var precacheMode = false
    private var didSetup = false
    private var lastGeometryLog: String?
    private var shuttingDown = false
    private var wasPlayingBeforeBackground = false
    private var lastSubtitleStyleKey: String?

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        metalLayer.frame = view.bounds
        metalLayer.contentsScale = traitCollection.displayScale
        PLog.add(.player, "viewDidLoad precache=\(precacheMode) bounds=\(view.bounds) traitScale=\(traitCollection.displayScale)")
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        view.layer.addSublayer(metalLayer)

        setupMpv()

        if let url = playUrl {
            loadFile(url, start: playStartTime)
        }
    }

    /// Geometry heartbeat for the 2026-12-04 half-screen relapse
    /// (same portrait-strip symptom as 2026-12-02): log every
    /// distinct geometry the layer passes through, so one repro
    /// shows whether view.bounds itself stayed portrait (SwiftUI
    /// embedding never resized us) or the layer lagged behind
    /// correct bounds. Change-only, so it cannot flood the log.
    private func logGeometry(_ tag: String) {
        let line = "\(tag) precache=\(precacheMode) bounds=\(view.bounds) frame=\(metalLayer.frame) drawable=\(metalLayer.drawableSize) scale=\(metalLayer.contentsScale)"
        if line != lastGeometryLog {
            lastGeometryLog = line
            PLog.add(.player, "geometry \(line)")
        }
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        logGeometry("appear")
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Re-derive the scale from the window's screen on every
        // layout instead of trusting the value cached in
        // viewDidLoad: since v2.108 that cache comes from
        // traitCollection, and a stale or wrong scale poisons
        // every drawableSize target computed below.
        let liveScale = view.window?.windowScene?.screen.nativeScale ?? traitCollection.displayScale
        if liveScale > 0, metalLayer.contentsScale != liveScale {
            metalLayer.contentsScale = liveScale
        }
        metalLayer.frame = view.bounds
        if view.bounds.width > 1, view.bounds.height > 1 {
            // Assign only on a REAL change: re-assigning the same
            // drawableSize still invalidates the layer's drawables
            // and forces a swapchain rebuild — a one-frame hitch
            // on every layout pass, foreground returns included.
            let target = CGSize(
                width: view.bounds.width * metalLayer.contentsScale,
                height: view.bounds.height * metalLayer.contentsScale)
            if metalLayer.drawableSize != target {
                metalLayer.drawableSize = target
            }
        }
        logGeometry("layout")
    }

    /// Rotation insurance (his screenshot, 2026-12-02 21:50:
    /// after rotating, the picture stayed squeezed into a
    /// portrait-width strip on the left of the landscape screen
    /// — the metal layer never picked up the new size). During
    /// a size transition, pin the layer to the INCOMING size
    /// alongside the animation, not just whenever layout
    /// happens to pass.
    public override func viewWillTransition(to size: CGSize,
                                            with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        PLog.add(.player, "transition to size=\(size) currentBounds=\(view.bounds)")
        coordinator.animate(alongsideTransition: { _ in
            self.metalLayer.frame = CGRect(origin: .zero, size: size)
            if size.width > 1, size.height > 1 {
                let target = CGSize(
                    width: size.width * self.metalLayer.contentsScale,
                    height: size.height * self.metalLayer.contentsScale)
                if self.metalLayer.drawableSize != target {
                    self.metalLayer.drawableSize = target
                }
            }
        }, completion: { _ in
            self.logGeometry("transitionEnd")
        })
    }

    private func setupMpv() {
        guard !didSetup else { return }
        didSetup = true
        mpv = mpv_create()
        if mpv == nil {
            print("MPVPlayerCore: failed creating mpv context")
            PLog.error(.player, "failed creating mpv context")
            return
        }

        // https://mpv.io/manual/stable/#options
        #if DEBUG
        checkError(mpv_request_log_messages(mpv, "debug"))
        #else
        checkError(mpv_request_log_messages(mpv, "no"))
        #endif
        // mpv reads an int64 holding the layer's address. Put the
        // address in a real Int64 var instead of forming a raw
        // pointer to the layer variable itself (Swift 6 warning).
        var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(metalLayer).toOpaque()))
        checkError(mpv_set_option(mpv, "wid", MPV_FORMAT_INT64, &wid))
        checkError(mpv_set_option_string(mpv, "vo", "gpu-next"))
        checkError(mpv_set_option_string(mpv, "gpu-api", "vulkan"))
        checkError(mpv_set_option_string(mpv, "gpu-context", "moltenvk"))
        checkError(mpv_set_option_string(mpv, "hwdec", "videotoolbox"))
        checkError(mpv_set_option_string(mpv, "subs-match-os-language", "yes"))
        checkError(mpv_set_option_string(mpv, "subs-fallback", "yes"))
        checkError(mpv_set_option_string(mpv, "sub-auto", "fuzzy"))
        // Generous demuxer cache both ways: switching subtitle tracks
        // makes the demuxer re-read around the play position, and with
        // the default cache that stalled playback into
        // paused-for-cache for ~4s twice in his 2026-12-01 log
        // (00:17:48 and 00:25:20). Keeping the already-played range
        // cached lets a track switch resolve locally. Fixed at 500 MB
        // (back cache half): the Settings picker for it was removed
        // at his word on 2026-12-01, 500 is simply the size now.
        let cacheMB = 500
        checkError(mpv_set_option_string(mpv, "cache", "yes"))
        checkError(mpv_set_option_string(mpv, "demuxer-max-bytes", "\(cacheMB)MiB"))
        checkError(mpv_set_option_string(mpv, "demuxer-max-back-bytes", "\(max(50, cacheMB / 2))MiB"))
        // Prefetch the appended next episode into this instance's
        // own demuxer cache (his ask, 2026-12-02): the only cache a
        // later file can actually reuse is this player's, so the
        // next episode is queued on the playlist and mpv buffers
        // its opening while the current episode finishes.
        checkError(mpv_set_option_string(mpv, "prefetch-playlist", "yes"))

        checkError(mpv_initialize(mpv))

        if precacheMode {
            // Precache: never audible, never moving. No audio track
            // (restored on adoption), no audio session (opening a
            // detail page must not cut off his music), paused from
            // the first frame, and cache-pause off so the demuxer
            // keeps filling while paused.
            setPropertyString("aid", "no")
            setPropertyString("cache-pause", "no")
            setPropertyFlag("pause", true)
        } else {
            activateAudioSession()
        }

        mpv_observe_property(mpv, 0, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(mpv, 0, "paused-for-cache", MPV_FORMAT_FLAG)
        mpv_observe_property(mpv, 0, "eof-reached", MPV_FORMAT_FLAG)
        mpv_observe_property(mpv, 0, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(mpv, 0, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(mpv, 0, "track-list", MPV_FORMAT_NODE)
        mpv_observe_property(mpv, 0, "sid", MPV_FORMAT_INT64)
        mpv_set_wakeup_callback(mpv, { ctx in
            guard let ctx else { return }
            let vc = Unmanaged<MPVPlayerViewController>.fromOpaque(ctx).takeUnretainedValue()
            vc.readEvents()
        }, UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()))

        applySubtitleStyle()
        setupNotifications()
    }

    // MARK: Notifications (background black-screen fix + live subtitle style)

    private func setupNotifications() {
        NotificationCenter.default.addObserver(self, selector: #selector(enterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(enterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(userDefaultsDidChange), name: UserDefaults.didChangeNotification, object: nil)
    }

    /// Delayed video teardown while backgrounded (see
    /// enterBackground): quick app switches never pay it.
    private var backgroundTeardown: DispatchWorkItem?
    private var videoTornDown = false

    @objc private func enterBackground() {
        // Pause immediately (audio must not blast inside another
        // app), but DON'T tear the video chain down yet: the
        // vid=no -> vid=auto cycle forces a full video re-init
        // and re-decode on return, which reads as a visible
        // hitch (his report 2026-12-03 00:19 — brief stutter
        // after switching away and back). Quick switches (a
        // peek, a notification reply) return inside the grace
        // window and resume with the chain untouched. Only a
        // real stay in the background pays the teardown, which
        // still guards the long-suspension black screen the
        // vid toggle was originally added for.
        wasPlayingBeforeBackground = !getFlag("pause")
        setPause(true)
        backgroundTeardown?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, UIApplication.shared.applicationState == .background else { return }
            self.videoTornDown = true
            self.setPropertyString("vid", "no")
        }
        backgroundTeardown = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    @objc private func enterForeground() {
        backgroundTeardown?.cancel()
        if videoTornDown {
            videoTornDown = false
            setPropertyString("vid", "auto")
            // Sequence the resume: let the rebuilt video chain
            // configure BEFORE the clock restarts, instead of
            // unpausing in the same tick and dropping frames to
            // catch up (the other half of the return hitch).
            if wasPlayingBeforeBackground {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    self?.setPause(false)
                }
            }
            PLog.add(.player, "foreground resume: video rebuilt")
        } else {
            if wasPlayingBeforeBackground {
                setPause(false)
            }
            PLog.add(.player, "foreground resume: fast path")
        }
    }

    @objc private func userDefaultsDidChange() {
        applySubtitleStyle()
    }

    // MARK: Subtitle style (app settings -> mpv sub-* properties)

    /// The subtitle settings panel writes UserDefaults keys
    /// (sub_font_size / sub_bold / sub_color / sub_opacity /
    /// sub_outline(+color) / sub_shadow(+color)); mirror them onto
    /// mpv. The mapped key string is cached because PLog also writes
    /// UserDefaults constantly and didChange fires for those too.
    func applySubtitleStyle() {
        guard mpv != nil else { return }
        let d = UserDefaults.standard
        let fontSize = (d.object(forKey: "sub_font_size") as? Double) ?? 16
        let bold = (d.object(forKey: "sub_bold") as? Bool) ?? true
        let colorHex = (d.object(forKey: "sub_color") as? String) ?? "#FFFFFF"
        let opacity = (d.object(forKey: "sub_opacity") as? Double) ?? 1.0
        let outline = (d.object(forKey: "sub_outline") as? Bool) ?? true
        let outlineHex = (d.object(forKey: "sub_outline_color") as? String) ?? "#000000"
        let outlineOpacity = (d.object(forKey: "sub_outline_opacity") as? Double) ?? 1.0
        let shadow = (d.object(forKey: "sub_shadow") as? Bool) ?? true
        let shadowHex = (d.object(forKey: "sub_shadow_color") as? String) ?? "#000000"
        let shadowOpacity = (d.object(forKey: "sub_shadow_opacity") as? Double) ?? 1.0
        let key = "\(fontSize)|\(bold)|\(colorHex)|\(opacity)|\(outline)|\(outlineHex)|\(outlineOpacity)|\(shadow)|\(shadowHex)|\(shadowOpacity)"
        guard key != lastSubtitleStyleKey else { return }
        lastSubtitleStyleKey = key

        // mpv's sub-font-size is in ASS points at a 720p reference
        // (default 55); the app's sizes are SwiftUI points where 16 is
        // "standard", so scale by ~3.
        setPropertyDouble("sub-font-size", fontSize * 3.0)
        setPropertyFlag("sub-bold", bold)
        // Without this, ASS tracks keep the style baked into the file
        // (mpv's default override mode is "scale"): the file's own
        // primary colour (often yellow in fansub styles) wins and the
        // panel's colour/size/bold never show. "force" makes the
        // --sub-* values above govern ASS subtitles too.
        setPropertyString("sub-ass-override", "force")
        setPropertyString("sub-color", Self.assColor(colorHex, opacity: opacity))
        setPropertyDouble("sub-border-size", outline ? 2.5 : 0)
        setPropertyString("sub-border-color", Self.assColor(outlineHex, opacity: outlineOpacity))
        setPropertyDouble("sub-shadow-offset", shadow ? 2.0 : 0)
        setPropertyString("sub-shadow-color", Self.assColor(shadowHex, opacity: shadowOpacity))
    }

    /// "#RRGGBB" + opacity -> mpv's "#AARRGGBB" (alpha FIRST, FF =
    /// opaque — mpv's documented colour format; its default
    /// sub-color is "#FFFFFFFF"). The first mpv builds appended the
    /// byte ASS-style instead ("#RRGGBBAA", transparency semantics),
    /// which mpv parses as AARRGGBB: white "#FFFFFF00" became
    /// AA=FF RR=FF GG=FF BB=00 — pure yellow — and black borders
    /// became fully transparent. That is why the panel's colours
    /// never showed and subtitles stayed yellow whatever he picked
    /// (his reports on 2026-11-30 and 2026-12-01).
    private static func assColor(_ hex: String, opacity: Double) -> String {
        let rgb = rgbColor(hex)
        let alpha = Int((min(max(opacity, 0), 1) * 255).rounded())
        return String(format: "#%02X%@", alpha, String(rgb.dropFirst()))
    }

    private static func rgbColor(_ hex: String) -> String {
        var s = hex.trimmingCharacters(in: .whitespaces).uppercased()
        if !s.hasPrefix("#") { s = "#" + s }
        return s.count == 7 ? s : "#FFFFFF"
    }

    /// Play through the silent switch, as the old engine arranged
    /// internally; mpv's avfoundation output rides this session.
    /// Precache instances skip this until PlayerScreen adopts them.
    func activateAudioSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    // MARK: File loading / transport

    func loadFile(_ url: URL, start: TimeInterval) {
        playUrl = url
        playStartTime = start
        // Host only, never the full signed URL (it carries tokens).
        PLog.add(.player, "loadfile host=\(url.host ?? "?") start=\(Int(start))s")
        guard mpv != nil else { return }
        // "start" is a per-file option; setting it as a property right
        // before loadfile applies it to the file being loaded.
        if start > 0.05 {
            setPropertyString("start", String(start))
        } else {
            setPropertyString("start", "none")
        }
        command("playlist-clear")
        command("loadfile", args: [url.absoluteString, "replace"])
    }

    /// Queue a file behind the current one; with prefetch-playlist
    /// mpv buffers its opening into the demuxer cache before the
    /// current file ends, and advances into it at EOF.
    func appendPlaylist(_ url: URL) {
        guard mpv != nil else { return }
        command("loadfile", args: [url.absoluteString, "append"])
    }

    func setPause(_ paused: Bool) {
        setPropertyFlag("pause", paused)
    }

    func seekAbsolute(_ seconds: Double) {
        command("seek", args: [String(seconds), "absolute+exact"])
    }

    func shutdown() {
        NotificationCenter.default.removeObserver(self)
        guard let handle = mpv else { return }
        shuttingDown = true
        mpv_set_wakeup_callback(handle, nil, nil)
        // Destroy on the event queue so a readEvents pass can never be
        // inside mpv_wait_event while the handle goes away. Async,
        // not sync (2026-12-02): shutdown runs on the main thread
        // while the player cover is dismissing, and waiting for the
        // event queue plus the destroy (network stream + 500MB
        // cache teardown) visibly hitched the dismissal. Nothing
        // uses the handle afterwards — the layer drops it either
        // way, and the serial queue still orders the destroy
        // behind any in-flight event pass.
        eventQueue.async {
            self.mpv = nil
            mpv_terminate_destroy(handle)
        }
    }

    // MARK: Track list

    func readTracks() -> [MPVPlayerTrack] {
        guard mpv != nil else { return [] }
        let count = Int(getInt("track-list/count"))
        var result: [MPVPlayerTrack] = []
        var subIndex = 0
        for i in 0..<count {
            let mediaType: AVMediaType
            switch getString("track-list/\(i)/type") ?? "" {
            case "video": mediaType = .video
            case "audio": mediaType = .audio
            case "sub": mediaType = .subtitle
            default: continue
            }
            let id = Int32(getInt("track-list/\(i)/id"))
            let title = getString("track-list/\(i)/title")
            let lang = getString("track-list/\(i)/lang")
            let codec = getString("track-list/\(i)/codec") ?? ""
            // Audio badge rides separately now (it used to be
            // glued into untitled tracks' names in parentheses,
            // and titled tracks showed no codec at all — his
            // "我这个音轨怎么没有 AC3 5.1 小方框", 2026-12-01).
            var audioDetail = ""
            if mediaType == .audio {
                audioDetail = mpvAudioCodecLabel(codec)
                switch getInt("track-list/\(i)/demux-channel-count") {
                case 6: audioDetail += " 5.1"
                case 8: audioDetail += " 7.1"
                case 2: audioDetail += " 2.0"
                case 1: audioDetail += " 1.0"
                default: break
                }
            }
            let name: String
            if let title, !title.isEmpty {
                name = title
            } else if mediaType == .audio {
                name = lang.flatMap { Locale.current.localizedString(forLanguageCode: $0) } ?? lang ?? "音轨"
            } else if mediaType == .subtitle {
                subIndex += 1
                name = lang.flatMap { Locale.current.localizedString(forLanguageCode: $0) } ?? lang ?? "字幕 \(subIndex)"
            } else {
                name = "视频"
            }
            result.append(MPVPlayerTrack(trackID: id, mediaType: mediaType, name: name, languageCode: lang, codec: codec, detail: audioDetail))
        }
        return result
    }

    // MARK: Property helpers

    func getDouble(_ name: String) -> Double {
        guard mpv != nil else { return 0 }
        var data = Double()
        mpv_get_property(mpv, name, MPV_FORMAT_DOUBLE, &data)
        return data
    }

    func getInt(_ name: String) -> Int64 {
        guard mpv != nil else { return 0 }
        var data = Int64()
        mpv_get_property(mpv, name, MPV_FORMAT_INT64, &data)
        return data
    }

    func getString(_ name: String) -> String? {
        guard mpv != nil else { return nil }
        let cstr = mpv_get_property_string(mpv, name)
        let str: String? = cstr == nil ? nil : String(cString: cstr!)
        mpv_free(cstr)
        return str
    }

    func getFlag(_ name: String) -> Bool {
        guard mpv != nil else { return false }
        var data = Int32()
        mpv_get_property(mpv, name, MPV_FORMAT_FLAG, &data)
        return data > 0
    }

    /// End (seconds on the timeline) of the demuxer cache range the
    /// reader currently sits in — what the progress bar shows as the
    /// buffered-ahead edge. Reads demuxer-cache-state through mpv's
    /// node sub-paths (the same mechanism as track-list/count):
    /// cache-end first, then the seekable ranges as a fallback.
    /// Returns pos when nothing is cached past it (or the reads
    /// fail), so the bar simply shows no buffered stretch.
    func bufferedEnd(at pos: Double) -> Double {
        guard mpv != nil else { return pos }
        var best = pos
        // Primary signal: demuxer-cache-duration, a plain top-level
        // double (seconds of cache ahead of the reader). The node
        // sub-path reads below kept coming back empty on his
        // streams, which left the buffered stretch exactly under
        // the played fill — added in v2.63 but never visible
        // (he reported 2026-12-01 he'd never seen it).
        let ahead = getDouble("demuxer-cache-duration")
        if ahead > 0 { best = max(best, pos + ahead) }
        let cacheEnd = getDouble("demuxer-cache-state/cache-end")
        if cacheEnd > best { best = cacheEnd }
        for i in 0..<8 {
            let end = getDouble("demuxer-cache-state/seekable-ranges/\(i)/end")
            if end <= 0 { break }
            let start = getDouble("demuxer-cache-state/seekable-ranges/\(i)/start")
            if start <= pos + 1, end > best { best = end }
        }
        return best
    }

    func setPropertyString(_ name: String, _ value: String) {
        guard mpv != nil else { return }
        mpv_set_property_string(mpv, name, value)
    }

    func setPropertyFlag(_ name: String, _ value: Bool) {
        guard mpv != nil else { return }
        var data: Int32 = value ? 1 : 0
        mpv_set_property(mpv, name, MPV_FORMAT_FLAG, &data)
    }

    func setPropertyInt(_ name: String, _ value: Int64) {
        guard mpv != nil else { return }
        var data = value
        mpv_set_property(mpv, name, MPV_FORMAT_INT64, &data)
    }

    func setPropertyDouble(_ name: String, _ value: Double) {
        guard mpv != nil else { return }
        var data = value
        mpv_set_property(mpv, name, MPV_FORMAT_DOUBLE, &data)
    }

    // MARK: Command plumbing (from MPVKit's Demo-iOS)

    func command(
        _ command: String,
        args: [String?] = [],
        checkForErrors: Bool = true,
        returnValueCallback: ((Int32) -> Void)? = nil
    ) {
        guard mpv != nil else { return }
        var cargs = makeCArgs(command, args).map { $0.flatMap { UnsafePointer<CChar>(strdup($0)) } }
        defer {
            for ptr in cargs where ptr != nil {
                free(UnsafeMutablePointer(mutating: ptr!))
            }
        }
        let returnValue = mpv_command(mpv, &cargs)
        if checkForErrors {
            checkError(returnValue)
        }
        if let cb = returnValueCallback {
            cb(returnValue)
        }
    }

    private func makeCArgs(_ command: String, _ args: [String?]) -> [String?] {
        if !args.isEmpty, args.last == nil {
            fatalError("Command do not need a nil suffix")
        }
        var strArgs = args
        strArgs.insert(command, at: 0)
        strArgs.append(nil)
        return strArgs
    }

    // MARK: Event loop (wakeup callback -> serial queue -> main)

    private func readEvents() {
        eventQueue.async { [weak self] in
            guard let self, self.mpv != nil, !self.shuttingDown else { return }
            while self.mpv != nil, !self.shuttingDown {
                guard let event = mpv_wait_event(self.mpv, 0) else { break }
                let eventID = event.pointee.event_id
                if eventID == MPV_EVENT_NONE {
                    break
                }
                switch eventID {
                case MPV_EVENT_START_FILE:
                    DispatchQueue.main.async { [weak self] in
                        self?.delegate?.engineDidStartFile()
                    }
                case MPV_EVENT_FILE_LOADED:
                    DispatchQueue.main.async { [weak self] in
                        self?.delegate?.engineDidLoadFile()
                    }
                case MPV_EVENT_END_FILE:
                    let endFile = UnsafePointer<mpv_event_end_file>(OpaquePointer(event.pointee.data))?.pointee
                    let reason = endFile?.reason ?? MPV_END_FILE_REASON_ERROR
                    let error = endFile?.error ?? 0
                    DispatchQueue.main.async { [weak self] in
                        self?.delegate?.engineDidEndFile(reason: reason, error: error)
                    }
                case MPV_EVENT_PROPERTY_CHANGE:
                    if let property = UnsafePointer<mpv_event_property>(OpaquePointer(event.pointee.data))?.pointee {
                        let propertyName = String(cString: property.name)
                        DispatchQueue.main.async { [weak self] in
                            self?.delegate?.enginePropertyDidChange(propertyName)
                        }
                    }
                case MPV_EVENT_LOG_MESSAGE:
                    let msg = UnsafeMutablePointer<mpv_event_log_message>(OpaquePointer(event.pointee.data))
                    if let msg {
                        print("[\(String(cString: msg.pointee.prefix))] \(String(cString: msg.pointee.level)): \(String(cString: msg.pointee.text))", terminator: "")
                    }
                default:
                    break
                }
            }
        }
    }

    private func checkError(_ status: CInt) {
        if status < 0 {
            print("MPV API error: \(String(cString: mpv_error_string(status)))")
        }
    }
}

// MARK: - Player layer (state machine + track cache)

public final class MPVPlayerLayer: MPVEngineDelegate {
    public private(set) var url: URL?

    /// 播放器此刻的真实位置（直接读 mpv 的 time-pos）。上报
    /// 进度时用它兜底：自动连播接管预取文件的路径下，onPlay
    /// 回调喂给上报计数器的秒数曾停在 0（2026-12-03 20:42
    /// 实测：退出上报发了、服务器也收了，但位置写的是 0，
    /// 等于没记），不能只信计数器
    public var currentPosition: TimeInterval {
        guard fileLoaded else { return 0 }
        return viewController.getDouble("time-pos")
    }
    public let player: MPVPlayer
    public private(set) var state: MPVPlayerState = .initialized {
        didSet {
            if state != oldValue {
                // State only ever changes on the main queue (engine
                // events are dispatched there; transport calls come
                // from the UI), so this stays synchronous.
                MainActor.assumeIsolated {
                    coordinator?.onStateChanged?(self, state)
                }
            }
        }
    }
    private(set) var options: MPVOptions
    weak var coordinator: MPVPlayerView.Coordinator?
    let viewController: MPVPlayerViewController
    private(set) var cachedTracks: [MPVPlayerTrack] = []
    private(set) var currentBytesRead: Int64 = 0
    private(set) var currentBytesPerSecond: Int64 = 0
    private var speedTimer: Timer?
    private var speedRing: [(at: Date, pos: Int64)] = []

    private var fileLoaded = false
    private(set) var prefetchedURL: URL?
    private var didAutoPickSubtitle = false
    private var pauseFlag = false
    private var cacheFlag = false
    private var endedFlag = false
    private var failedFlag = false
    init(url: URL, options: MPVOptions, coordinator: MPVPlayerView.Coordinator) {
        self.url = url
        self.options = options
        self.coordinator = coordinator
        self.player = MPVPlayer()
        self.viewController = MPVPlayerViewController()
        if options.precache {
            viewController.precacheMode = true
        }
        player.layer = self
        viewController.delegate = self
        viewController.playUrl = url
        viewController.playStartTime = options.startPlayTime
        startSpeedMeter()
    }

    /// Arm the next episode's preload: queue it on mpv's playlist
    /// so its opening is buffered before this file ends. One-shot
    /// per URL; app-driven switches clear the queue again (the
    /// replace path in loadFile runs playlist-clear first).
    public func prefetchNext(url: URL) {
        guard prefetchedURL != url else { return }
        prefetchedURL = url
        viewController.appendPlaylist(url)
        PLog.add(.player, "prefetch next armed")
    }

    @MainActor
    public func set(url: URL, options: MPVOptions) {
        // Adopt, don't reload: mpv already advanced into this file
        // through the prefetched playlist entry, so it is playing
        // (or loading) with its opening buffered. A replace-load
        // here would throw that away and restart cold. Only for
        // from-the-start files — a resume position still takes the
        // normal load path so the start offset is honoured.
        if options.startPlayTime < 1,
           prefetchedURL == url,
           viewController.getString("path") == url.absoluteString {
            self.url = url
            self.options = options
            fileLoaded = true
            didAutoPickSubtitle = false
            endedFlag = false
            failedFlag = false
            cachedTracks = []
            coordinator?.subtitleModel.updateInfos([], selectedID: nil)
            prefetchedURL = nil
            state = .preparing
            recomputeState()
            PLog.add(.player, "adopted prefetched file, no reload")
            return
        }
        prefetchedURL = nil
        self.url = url
        self.options = options
        fileLoaded = false
        didAutoPickSubtitle = false
        endedFlag = false
        failedFlag = false
        cachedTracks = []
        coordinator?.subtitleModel.updateInfos([], selectedID: nil)
        state = .preparing
        startSpeedMeter()
        viewController.loadFile(url, start: options.startPlayTime)
    }

    public func play() {
        pauseFlag = false
        viewController.setPause(false)
        recomputeState()
    }

    public func pause() {
        pauseFlag = true
        viewController.setPause(true)
        recomputeState()
    }

    public func seek(time: TimeInterval, autoPlay: Bool, completion: @escaping (Bool) -> Void) {
        endedFlag = false
        viewController.seekAbsolute(time)
        if autoPlay {
            pauseFlag = false
            viewController.setPause(false)
        }
        recomputeState()
        completion(true)
    }

    public func shutdown() {
        speedTimer?.invalidate()
        speedTimer = nil
        viewController.shutdown()
    }

    // MARK: State synthesis

    private func recomputeState() {
        let newState: MPVPlayerState
        if failedFlag {
            newState = .error
        } else if endedFlag {
            newState = .playedToTheEnd
        } else if !fileLoaded {
            newState = .preparing
        } else if cacheFlag {
            newState = .buffering
        } else if pauseFlag {
            newState = .paused
        } else {
            newState = .bufferFinished
        }
        state = newState
    }

    // MARK: MPVEngineDelegate (all callbacks arrive on the main queue)

    func engineDidStartFile() {
        fileLoaded = false
        didAutoPickSubtitle = false
        endedFlag = false
        failedFlag = false
        state = .preparing
    }

    func engineDidLoadFile() {
        fileLoaded = true
        refreshTracks()
        player.applyRateAndContentMode()
        // The old engine announced .readyToPlay exactly once per file
        // (PlayerScreen reloads tracks on it), then settled into the
        // computed state.
        state = .readyToPlay
        recomputeState()
    }

    func engineDidEndFile(reason: mpv_end_file_reason, error: Int32) {
        switch reason {
        case MPV_END_FILE_REASON_EOF:
            endedFlag = true
            recomputeState()
        case MPV_END_FILE_REASON_ERROR:
            failedFlag = true
            // The one true playback-failure chokepoint: log it as
            // an error, which also auto-uploads both logs to his
            // server (his call 2026-12-02).
            PLog.error(.player, "playback failed, end-file error \(error)")
            recomputeState()
        default:
            // STOP / REDIRECT / QUIT: a replacement loadfile follows or
            // the engine is going away; neither is end-of-playback.
            break
        }
    }

    func enginePropertyDidChange(_ name: String) {
        switch name {
        case "pause":
            pauseFlag = viewController.getFlag("pause")
            recomputeState()
        case "paused-for-cache":
            cacheFlag = viewController.getFlag("paused-for-cache")
            recomputeState()
        case "eof-reached":
            if viewController.getFlag("eof-reached") {
                endedFlag = true
            }
            recomputeState()
        case "time-pos", "duration":
            // Delegate callbacks arrive on the main queue (the view
            // controller dispatches them there), so this stays
            // synchronous; the method itself is a nonisolated
            // protocol witness and cannot be @MainActor.
            let pos = viewController.getDouble("time-pos")
            let dur = viewController.getDouble("duration")
            let buffered = viewController.bufferedEnd(at: pos)
            MainActor.assumeIsolated {
                coordinator?.onPlay?(pos, dur, buffered)
            }
        case "track-list":
            if fileLoaded {
                refreshTracks()
            }
        case "sid":
            syncSubtitleSelection()
        default:
            break
        }
    }

    // MARK: Tracks

    private func refreshTracks() {
        let tracks = viewController.readTracks()
        for track in tracks {
            track.layer = self
        }
        cachedTracks = tracks
        syncSubtitleSelection()
        autoPickSubtitleIfNeeded()
    }

    /// One-shot per file, per the owner's rule: default to a
    /// Simplified Chinese subtitle track, fall back to Traditional
    /// Chinese, and leave mpv's own selection alone when neither
    /// exists. Runs on the first track refresh that has subtitle
    /// tracks; the flag then stays set for the rest of the file, so
    /// a manual pick afterwards is never overridden.
    private func autoPickSubtitleIfNeeded() {
        guard !didAutoPickSubtitle else { return }
        let subs = cachedTracks.filter { $0.mediaType == .subtitle }
        guard !subs.isEmpty else { return }
        didAutoPickSubtitle = true
        func haystack(_ track: MPVPlayerTrack) -> String {
            ((track.languageCode ?? "") + " " + track.name).lowercased()
        }
        // 英文标题 Simplified/Traditional 也要认（磊哥 2026-12-04
        // 实锤：有片的字幕轨就叫这英文名，关键词表里原来没有，
        // 自动选没命中、落回 mpv 默认选了繁体）
        let simplified = ["简体", "簡體", "简中", "簡中", "chs", "zh-hans", "hans", "simplified"]
        let traditional = ["繁体", "繁體", "繁中", "繁中", "cht", "zh-hant", "hant", "traditional"]
        let pick = subs.first { track in simplified.contains { haystack(track).contains($0) } }
            ?? subs.first { track in traditional.contains { haystack(track).contains($0) } }
        if let pick, !pick.isEnabled {
            pick.isEnabled = true
            syncSubtitleSelection()
        }
    }

    /// Mirror mpv's own subtitle selection (auto-selected on load, or
    /// changed by track switches) into the subtitle model so the
    /// panel's checkmark matches what is on screen.
    private func syncSubtitleSelection() {
        let subs = cachedTracks.filter { $0.mediaType == .subtitle }
        let sid = viewController.getInt("sid")
        let selected = subs.first { $0.trackID == Int32(sid) }
        // Callers run on the main queue (delegate dispatch), so
        // this stays synchronous; marking this method @MainActor
        // would cascade isolation errors into its nonisolated
        // delegate-method callers.
        MainActor.assumeIsolated {
            coordinator?.subtitleModel.updateInfos(subs, selectedID: selected?.subtitleID)
        }
    }

    // MARK: Network speed meter

    /// Speed-pill source: "stream-pos", the raw byte position
    /// the stream reader has reached. With the demuxer cache on
    /// (our config), the reader runs ahead of playback, so this
    /// is the download frontier. A 1 s timer IN THIS LAYER
    /// samples it and computes a 10 s windowed rate; the UI
    /// only formats the result. (The UI-side differencing this
    /// replaces showed 0 on device in v2.109/v2.110 while the
    /// counter itself advanced — 2026-12-04 22:20/22:24 logs —
    /// so the sampling moved next to the counter.) Every tick
    /// logs the raw stream-pos and the computed rate, so any
    /// uploaded log audits the pill end to end (his
    /// 2026-12-04 logging-first rule). A sample-to-sample jump
    /// over 100 MB (or any step back) is a seek: the window
    /// restarts from that sample instead of reporting a
    /// phantom rate.
    private func startSpeedMeter() {
        speedTimer?.invalidate()
        speedRing = []
        currentBytesRead = 0
        currentBytesPerSecond = 0
        speedTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.speedMeterTick()
        }
    }

    private func speedMeterTick() {
        let streamPos = viewController.getInt("stream-pos")
        let now = Date()
        if streamPos > 0 {
            currentBytesRead = streamPos
            if let last = speedRing.last {
                let delta = streamPos - last.pos
                if delta < 0 || delta > 100_000_000 {
                    speedRing = []
                }
            }
            speedRing.append((at: now, pos: streamPos))
            speedRing = speedRing.filter { now.timeIntervalSince($0.at) <= 10 }
            if let first = speedRing.first, let last = speedRing.last, speedRing.count >= 2 {
                let span = last.at.timeIntervalSince(first.at)
                if span >= 1.5 {
                    // Exponentially weighted rate (his pick
                    // 2026-12-04 23:11, tightened 2026-12-05
                    // 07:25 after he felt the ~2 s follow lag):
                    // each 1 s interval is weighted by recency —
                    // newest 1.0, each older ×0.5 — so the pill
                    // follows within ~1 s, accepting slightly
                    // livelier digits; the long tail still damps
                    // the worst jitter.
                    var wBytes = 0.0
                    var wTime = 0.0
                    var w = 1.0
                    for i in stride(from: speedRing.count - 1, through: 1, by: -1) {
                        let dt = speedRing[i].at.timeIntervalSince(speedRing[i - 1].at)
                        if dt > 0 {
                            wBytes += w * Double(speedRing[i].pos - speedRing[i - 1].pos)
                            wTime += w * dt
                        }
                        w *= 0.5
                    }
                    if wTime > 0 {
                        currentBytesPerSecond = Int64(wBytes / wTime)
                    }
                }
            }
        }
        PLog.add(.player, "speed t=\(Int(viewController.getDouble("time-pos"))) streamPos=\(streamPos) rate=\(currentBytesPerSecond)")
    }
}

// MARK: - SwiftUI player view + coordinator

public struct MPVPlayerView {
    public private(set) var coordinator: Coordinator
    public let url: URL
    public let options: MPVOptions

    public init(coordinator: Coordinator, url: URL, options: MPVOptions) {
        self.coordinator = coordinator
        self.url = url
        self.options = options
    }
}

/// Holds a detail page's probe coordinator: the hidden
/// instance loads the play target so DetailView's media-info
/// section can read real track data from it. Since the
/// 2026-12-03 option-1 decision it is NEVER handed to
/// PlayerScreen — playback always uses a fresh instance.
@MainActor
public final class PrecacheBox {
    public let coordinator = MPVPlayerView.Coordinator()
    public var targetId: String?
    public init() {}
}

extension MPVPlayerView: UIViewControllerRepresentable {
    public func makeCoordinator() -> Coordinator {
        coordinator
    }

    public func makeUIViewController(context: Context) -> MPVPlayerViewController {
        context.coordinator.makeView(url: url, options: options)
    }

    public func updateUIViewController(_ uiViewController: MPVPlayerViewController, context: Context) {
        if context.coordinator.playerLayer?.url != url {
            _ = context.coordinator.makeView(url: url, options: options)
        }
    }

    public static func dismantleUIViewController(_ uiViewController: MPVPlayerViewController, coordinator: Coordinator) {
        coordinator.resetPlayer()
    }

    @MainActor
    public func onStateChanged(_ handler: @escaping (MPVPlayerLayer, MPVPlayerState) -> Void) -> Self {
        coordinator.onStateChanged = handler
        return self
    }

    @MainActor
    public final class Coordinator: ObservableObject {
        public var state: MPVPlayerState {
            playerLayer?.state ?? .initialized
        }
        public var subtitleModel = MPVSubtitleModel()
        public var playerLayer: MPVPlayerLayer?
        public var onPlay: ((TimeInterval, TimeInterval, TimeInterval) -> Void)?
        public var onStateChanged: ((MPVPlayerLayer, MPVPlayerState) -> Void)?

        public init() {}

        public func makeView(url: URL, options: MPVOptions) -> MPVPlayerViewController {
            if let playerLayer {
                if playerLayer.url == url {
                    return playerLayer.viewController
                }
                playerLayer.set(url: url, options: options)
                return playerLayer.viewController
            }
            let layer = MPVPlayerLayer(url: url, options: options, coordinator: self)
            playerLayer = layer
            return layer.viewController
        }

        public func resetPlayer() {
            onStateChanged = nil
            onPlay = nil
            playerLayer?.shutdown()
            playerLayer = nil
            subtitleModel.selectedSubtitleInfo = nil
        }
    }
}
