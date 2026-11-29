import SwiftUI
import UIKit
import AVFoundation
import AVKit
import MediaPlayer
import KSPlayer

/// Reference box for playback position, written by KSPlayer's onPlay callback
/// (which fires on the main actor from the layer delegate) and read by the
/// progress timer / stop reporting.
final class PlaybackProgressBox {
    var seconds: Double = 0
    var total: Double = 0
    var stoppedReported = false
}

/// In-app playback diagnostic log: no computer needed. Records taps,
/// control visibility, player state and track loads so a controls or
/// subtitle failure can be diagnosed from evidence instead of guesses.
/// Exported from Settings -> 播放诊断.
enum PLog {
    private static let key = "player_debug_log"

    static func add(_ msg: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        var old = UserDefaults.standard.string(forKey: key) ?? ""
        old += "[\(f.string(from: Date()))] \(msg)\n"
        if old.count > 60_000 { old = String(old.suffix(60_000)) }
        UserDefaults.standard.set(old, forKey: key)
    }

    static func text() -> String {
        UserDefaults.standard.string(forKey: key) ?? ""
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

struct PlayerScreen: View {
    @EnvironmentObject var client: EmbyClient
    @Environment(\.dismiss) private var dismiss
    let item: EmbyItem

    @StateObject private var coordinator = KSVideoPlayer.Coordinator()
    @StateObject private var progress = PlaybackProgressBoxWrapper()
    private let progressTimer = Timer.publish(every: 10, on: .main, in: .common).autoconnect()
    private let statusTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    // Custom chrome state: every control is ours, rendered in liquid glass
    // over the bare KSVideoPlayer (video only, no built-in toolbar).
    @State private var playerState: KSPlayerState = .initialized
    @State private var currentTime: Double = 0
    @State private var totalTime: Double = 0
    @State private var sliderValue: Double = 0
    @State private var isSeeking = false
    @State private var showControls = true
    @State private var systemVolume: Float = AVAudioSession.sharedInstance().outputVolume
    @State private var isVolumeDragging = false
    @State private var showOverview = false
    @State private var currentItem: EmbyItem
    @State private var showEpisodes = false
    @State private var episodes: [EmbyItem] = []
    @State private var controlsGeneration = 0
    @State private var lastPokeAt = Date.distantPast
    @State private var rate: Float = 1.0
    @State private var audioTracks: [MediaPlayerTrack] = []
    @State private var subtitleTracks: [MediaPlayerTrack] = []
    @State private var subtitleInfos: [any SubtitleInfo] = []

    // Server-delivered subtitles (WebVTT from Emby, parsed and rendered by
    // us): the deterministic path for text tracks. Image tracks (PGS & co)
    // still go through KSPlayer's model, matched by file stream index.
    @State private var subStreams: [EmbyMediaStream] = []
    @State private var mediaSourceId = ""
    @State private var selectedSubIndex: Int?
    @State private var cues: [SubCue] = []
    @State private var activeCue = ""
    @State private var subLoading = false

    // Status pill state (network speed / clock / battery).
    @State private var now = Date()
    @State private var batteryLevel: Float = -1
    @State private var netSpeedBps: Int64?
    @State private var lastBytesRead: Int64?
    @State private var speedSamples: [Int64] = []

    init(item: EmbyItem) {
        self.item = item
        _currentItem = State(initialValue: item)
        // Use the FFmpeg-based player as the primary engine so every container
        // and codec (mkv, ass subtitles, ...) plays locally without transcoding.
        KSOptions.firstPlayerType = KSMEPlayer.self
    }

    private var options: KSOptions {
        let o = KSOptions()
        // Resume where the user left off; KSPlayer seeks inside the file itself.
        o.startPlayTime = Double(currentItem.resumeTicks) / 10_000_000
        return o
    }

    private var isPlaying: Bool { coordinator.state.isPlaying }
    private var isBuffering: Bool {
        playerState == .buffering || playerState == .preparing || playerState == .initialized
    }
    private var isEnded: Bool { playerState == .playedToTheEnd }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            KSVideoPlayer(coordinator: coordinator,
                          url: client.directStreamURL(currentItem),
                          options: options)
                .onStateChanged { _, state in
                    playerState = state
                    PLog.add("播放器状态 \(stateZH(state))")
                    if state == .readyToPlay {
                        reloadTracks()
                        reloadTracksSoon()
                    }
                }
                .onTapGesture { PLog.add("点击到达播放器层"); toggleControls() }
                .ignoresSafeArea()
                .id(currentItem.Id)
            SubtitleOverlay(model: coordinator.subtitleModel,
                            bottomPadding: (showControls || !isPlaying) ? 106 : 28)
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.25), value: showControls)
            if !activeCue.isEmpty {
                VStack {
                    Spacer()
                    Text(activeCue)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.5))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .padding(.horizontal, 30)
                }
                .padding(.bottom, (showControls || !isPlaying) ? 106 : 28)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
            if !showControls {
                // Tap-to-show lives on this plain SwiftUI layer above the
                // player: it is never swapped out from under the gesture
                // system, unlike the player's own render view, which
                // KSPlayer replaces whenever its output rebuilds (why
                // gestures attached to the player kept dying).
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { PLog.add("点击到达透明唤出层"); pokeControls() }
            }
            if isBuffering && !isEnded {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.4)
            }
            if playerState == .error {
                Text("播放出错，请返回重试")
                    .font(.headline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .frame(height: 44)
                    .glassEffect(.regular, in: Capsule())
            }
            if showControls || !isPlaying {
                chrome
                    .transition(.opacity)
            }
            if showEpisodes {
                episodePanel
                    .transition(.move(edge: .trailing))
                    .zIndex(10)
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
                PLog.add("自动隐藏计时被取消（不隐藏）")
                return
            }
            if isPlaying && !isSeeking {
                PLog.add("自动隐藏计时到点，隐藏控件")
                withAnimation { showControls = false }
            }
        }
        .onAppear {
            PLog.add("进入播放页 条目=\(currentItem.Id) 类型=\(typeZH(currentItem.type))")
            UIDevice.current.isBatteryMonitoringEnabled = true
            refreshStatus()
            setupReporting()
            Task { await loadSubStreams() }
            systemVolume = AVAudioSession.sharedInstance().outputVolume
            AppOrientation.set(.landscape, rotateTo: .landscape)
        }
        .onReceive(progressTimer) { _ in reportProgress() }
        .onReceive(statusTimer) { _ in refreshStatus() }
        .onDisappear {
            reportStopped()
            AppOrientation.set(.portrait, rotateTo: .portrait)
        }
        .sheet(isPresented: $showOverview) { overviewSheet }
    }

    // MARK: - Liquid-glass chrome

    private var chrome: some View {
        ZStack {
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
                            PLog.add("按关闭按钮，退出播放")
                            dismiss()
                            reportStopped()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 34, height: 34)
                                .glassEffect(.regular, in: Circle())
                                // The one chrome button that had no explicit
                                // hit shape: with glassEffect the tap could
                                // miss it entirely (his 2026-11-29 report:
                                // top-left X dead while play/menu worked).
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        HStack {
                            AirPlayButton()
                                .frame(width: 22, height: 22)
                        }
                        .frame(width: 34, height: 34)
                        .glassEffect(.regular, in: Circle())
                        Spacer()
                        volumeCapsule
                    }
                    statusText
                        .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            HStack(spacing: 22) {
                skipButton(icon: "gobackward.15", seconds: -15)
                Button {
                    togglePlay()
                } label: {
                    Image(systemName: isEnded ? "arrow.counterclockwise" : (isPlaying ? "pause.fill" : "play.fill"))
                        .font(.system(size: 19))
                        .foregroundColor(.white)
                        .frame(width: 46, height: 46)
                        .glassEffect(.regular, in: Circle())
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

    private var volumeCapsule: some View {
        HStack(spacing: 7) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.75))
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.28))
                        .frame(height: 4)
                    Capsule()
                        .fill(Color.white)
                        .frame(width: w * CGFloat(systemVolume), height: 4)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 11, height: 11)
                        .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                        .offset(x: w * CGFloat(systemVolume) - 5.5)
                }
                .frame(height: 20)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            isVolumeDragging = true
                            pokeControls()
                            let f = Float(min(max(v.location.x / max(w, 1), 0), 1))
                            systemVolume = f
                            SystemVolumeSetter.set(f)
                        }
                        .onEnded { _ in isVolumeDragging = false }
                )
            }
            .frame(width: 92, height: 20)
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 11))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .glassEffect(.regular.tint(.black.opacity(0.25)), in: Capsule())
        .background {
            // Hidden system volume view: the bridge that lets the
            // custom slider actually change the system volume.
            SystemVolumeBridge()
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
        }
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume)) { v in
            if !isVolumeDragging { systemVolume = v }
        }
    }

    private var bottomArea: some View {
        VStack(spacing: 10) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if let sn = currentItem.SeriesName, !sn.isEmpty {
                        Text(currentItem.Name)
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
                }
                .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                Spacer()
                HStack(spacing: 10) {
                    if currentItem.type == "Episode", currentItem.SeriesId != nil {
                        episodeButton
                    }
                    rateMenu
                    audioMenu
                    subtitleMenu
                    if currentItem.Overview?.isEmpty == false {
                        moreMenu
                    }
                }
            }
            HStack(spacing: 10) {
                Text(formatTime(sliderValue))
                    .font(.caption).bold().monospacedDigit()
                    .foregroundColor(.white)
                    .frame(width: 42)
                    .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                GeometryReader { geo in
                    let w = geo.size.width
                    let frac = CGFloat(min(max(sliderValue / max(totalTime, 1), 0), 1))
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.28))
                            .frame(height: isSeeking ? 6 : 4)
                        Capsule()
                            .fill(Color.white)
                            .frame(width: w * frac, height: isSeeking ? 6 : 4)
                        Circle()
                            .fill(Color.white)
                            .frame(width: isSeeking ? 15 : 11, height: isSeeking ? 15 : 11)
                            .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                            .offset(x: w * frac - (isSeeking ? 7.5 : 5.5))
                        if isSeeking {
                            Text(formatTime(sliderValue))
                                .font(.caption).bold().monospacedDigit()
                                .foregroundColor(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .glassEffect(.regular.tint(.black.opacity(0.35)), in: Capsule())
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
                                seek(to: sliderValue)
                                isSeeking = false
                                pokeControls()
                            }
                    )
                }
                .frame(height: 24)
                Text("-" + formatTime(max(totalTime - sliderValue, 0)))
                    .font(.caption).bold().monospacedDigit()
                    .foregroundColor(.white)
                    .frame(width: 42)
                    .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
            }
        }
    }

    private var moreMenu: some View {
        Menu {
            Button {
                showOverview = true
            } label: {
                Label("简介", systemImage: "text.alignleft")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline)
                .foregroundColor(.white)
                .frame(width: 34, height: 34)
                .glassEffect(.regular.tint(.black.opacity(0.25)), in: Circle())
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
                    Button("完成") { showOverview = false }
                }
            }
        }
    }

    private var rateMenu: some View {
        Menu {
            ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { r in
                Button {
                    rate = Float(r)
                    coordinator.playerLayer?.player.playbackRate = Float(r)
                    pokeControls()
                } label: {
                    if Float(r) == rate {
                        Label(rateText(r) + "×", systemImage: "checkmark")
                    } else {
                        Text(rateText(r) + "×")
                    }
                }
            }
        } label: {
            Text(rateText(Double(rate)) + "×")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 11)
                .frame(height: 34)
                .glassEffect(.regular.tint(.black.opacity(0.25)), in: Capsule())
        }
    }

    private var audioMenu: some View {
        Menu {
            if audioTracks.isEmpty {
                Button("无可选音轨") {}
                    .disabled(true)
            }
            ForEach(Array(audioTracks.enumerated()), id: \.offset) { _, track in
                Button {
                    coordinator.playerLayer?.player.select(track: track)
                    reloadTracksSoon()
                } label: {
                    if track.isEnabled {
                        Label(track.name, systemImage: "checkmark")
                    } else {
                        Text(track.name)
                    }
                }
            }
        } label: {
            Image(systemName: "waveform")
                .font(.subheadline)
                .foregroundColor(.white)
                .frame(width: 34, height: 34)
                .glassEffect(.regular.tint(.black.opacity(0.25)), in: Circle())
        }
    }

    private var subtitleMenu: some View {
        Menu {
            Button {
                clearSubtitle()
            } label: {
                if selectedSubIndex == nil {
                    Label("关闭", systemImage: "checkmark")
                } else {
                    Text("关闭")
                }
            }
            if subLoading {
                Button("字幕加载中…") {}
                    .disabled(true)
            }
            if subStreams.isEmpty && !subLoading {
                Button("无可选字幕") {}
                    .disabled(true)
            }
            ForEach(Array(subStreams.enumerated()), id: \.offset) { _, stream in
                Button {
                    selectSubtitle(stream: stream)
                } label: {
                    if selectedSubIndex == stream.Index {
                        Label(streamLabel(stream), systemImage: "checkmark")
                    } else {
                        Text(streamLabel(stream))
                    }
                }
            }
        } label: {
            Image(systemName: "captions.bubble")
                .font(.subheadline)
                .foregroundColor(.white)
                .frame(width: 34, height: 34)
                .glassEffect(.regular.tint(.black.opacity(0.25)), in: Circle())
        }
    }

    // MARK: - Server-delivered subtitles

    private func streamLabel(_ s: EmbyMediaStream) -> String {
        if let d = s.DisplayTitle, !d.isEmpty { return d }
        var parts = [langName(s.Language)]
        if s.IsForced == true { parts.append("强制") }
        if s.IsExternal == true { parts.append("外挂") }
        if s.IsDefault == true { parts.append("默认") }
        return parts.joined(separator: " · ")
    }

    private func langName(_ code: String?) -> String {
        switch (code ?? "").lowercased() {
        case "chi", "zho", "chs", "cht", "zh": return "中文"
        case "eng", "en": return "英文"
        case "jpn", "ja": return "日文"
        case "kor", "ko": return "韩文"
        case "": return "字幕"
        default: return code ?? "字幕"
        }
    }

    private func loadSubStreams() async {
        selectedSubIndex = nil
        cues = []
        activeCue = ""
        coordinator.subtitleModel.selectedSubtitleInfo = nil
        guard let detail = try? await client.fetchItemDetail(id: currentItem.Id),
              let src = detail.MediaSources?.first else {
            subStreams = []
            return
        }
        mediaSourceId = src.Id ?? currentItem.Id
        subStreams = (src.MediaStreams ?? []).filter { $0.type == "Subtitle" }
        PLog.add("服务器字幕流 共\(subStreams.count)条 [\(subStreams.map { "\($0.Index ?? -1):\($0.Codec ?? "?")" }.joined(separator: ","))]")
        // Auto-pick: the default-flagged stream, else a Chinese one.
        let auto = subStreams.first { $0.IsDefault == true }
            ?? subStreams.first { ["chi", "zho", "chs", "cht", "zh"].contains(($0.Language ?? "").lowercased()) }
        if let auto {
            selectSubtitle(stream: auto)
        }
    }

    private func selectSubtitle(stream: EmbyMediaStream) {
        guard let idx = stream.Index else { return }
        selectedSubIndex = idx
        activeCue = ""
        let codec = (stream.Codec ?? "").lowercased()
        let isImage = codec.contains("pgs") || codec.contains("dvd_subtitle") || codec.contains("dvb_subtitle")
        if isImage {
            cues = []
            if let info = coordinator.subtitleModel.subtitleInfos.first(where: { $0.subtitleID == String(idx) }) {
                coordinator.subtitleModel.selectedSubtitleInfo = info
                if let track = info as? MediaPlayerTrack {
                    coordinator.playerLayer?.player.select(track: track)
                }
            }
            PLog.add("选择字幕（图片轨走内核） \(streamLabel(stream))")
            pokeControls()
            return
        }
        coordinator.subtitleModel.selectedSubtitleInfo = nil
        subLoading = true
        PLog.add("选择字幕（文字轨服务器直供） \(streamLabel(stream))")
        let itemId = currentItem.Id
        let msid = mediaSourceId
        Task {
            let text = await client.subtitleVTT(itemId: itemId, mediaSourceId: msid, streamIndex: idx)
            subLoading = false
            if let text {
                cues = parseVTT(text)
                PLog.add("字幕直供加载完成 句数=\(cues.count)")
            } else {
                cues = []
                PLog.add("字幕直供加载失败")
            }
        }
        pokeControls()
    }

    private func clearSubtitle() {
        selectedSubIndex = nil
        cues = []
        activeCue = ""
        coordinator.subtitleModel.selectedSubtitleInfo = nil
        PLog.add("关闭字幕")
        pokeControls()
    }

    // MARK: - Episode picker

    private var episodeButton: some View {
        Button {
            openEpisodePicker()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "list.bullet")
                Text("选集")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 11)
            .frame(height: 34)
            .glassEffect(.regular.tint(.black.opacity(0.25)), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func openEpisodePicker() {
        pokeControls()
        withAnimation(.easeInOut(duration: 0.28)) { showEpisodes = true }
        if episodes.isEmpty, let sid = currentItem.SeriesId {
            Task {
                if let eps = try? await client.fetchEpisodes(seriesId: sid) {
                    episodes = eps
                }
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
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 28, height: 28)
                                .glassEffect(.regular, in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    if episodes.isEmpty {
                        Spacer()
                        VStack(spacing: 10) {
                            ProgressView().tint(.white)
                            Text("加载剧集…")
                                .font(.footnote)
                                .foregroundColor(.white.opacity(0.6))
                        }
                        .frame(maxWidth: .infinity)
                        Spacer()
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
                .frame(width: min(max(geo.size.width * 0.44, 320), 500))
                .frame(maxHeight: .infinity)
                .background(Color(red: 0.07, green: 0.07, blue: 0.09).opacity(0.94))
            }
        }
    }

    private func episodeRow(_ ep: EmbyItem) -> some View {
        let isCurrent = ep.Id == currentItem.Id
        return Button {
            switchEpisode(ep)
        } label: {
            HStack(spacing: 12) {
                episodeThumb(ep)
                VStack(alignment: .leading, spacing: 3) {
                    Text(episodeRowTitle(ep))
                        .font(.subheadline).bold()
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(episodeRowSub(ep))
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.55))
                        .lineLimit(1)
                    if let ov = ep.Overview, !ov.isEmpty {
                        Text(ov)
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.55))
                            .lineLimit(2)
                    }
                }
                Spacer()
                if isCurrent {
                    Text("播放中")
                        .font(.caption2).bold()
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.red)
                        .clipShape(Capsule())
                } else if ep.UserData?.Played == true {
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

    private func episodeThumb(_ ep: EmbyItem) -> some View {
        AsyncImage(url: client.imageURL(ep, maxHeight: 160)) { phase in
            switch phase {
            case .success(let img):
                img.resizable().scaledToFill()
            default:
                ZStack {
                    Color.white.opacity(0.12)
                    Image(systemName: "play.rectangle")
                        .foregroundColor(.white.opacity(0.5))
                }
            }
        }
        .frame(width: 104, height: 58)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func episodeRowTitle(_ ep: EmbyItem) -> String {
        if let n = ep.IndexNumber {
            return "第\(n)集 · \(ep.Name)"
        }
        return ep.Name
    }

    private func episodeRowSub(_ ep: EmbyItem) -> String {
        var parts: [String] = []
        if let ticks = ep.RunTimeTicks, ticks > 0 {
            parts.append(formatTime(Double(ticks) / 10_000_000))
        }
        if ep.UserData?.Played == true {
            parts.append("已看完")
        } else if let pct = ep.UserData?.PlayedPercentage, pct > 0 {
            parts.append("已看 \(Int(pct))%")
        }
        return parts.joined(separator: " · ")
    }

    private func closeEpisodePanel() {
        withAnimation(.easeInOut(duration: 0.25)) { showEpisodes = false }
    }

    private func switchEpisode(_ ep: EmbyItem) {
        closeEpisodePanel()
        guard ep.Id != currentItem.Id else { return }
        PLog.add("选集切换 \(currentItem.Id) -> \(ep.Id) \(ep.Name)")
        // Report the old episode's stop BEFORE currentItem changes:
        // reportStopped reads currentItem.
        reportStopped()
        let box = progress.box
        box.seconds = 0
        box.total = 0
        box.stoppedReported = false
        audioTracks = []
        subtitleTracks = []
        subtitleInfos = []
        playerState = .initialized
        currentTime = 0
        totalTime = 0
        sliderValue = 0
        currentItem = ep
        setupReporting()
        Task { await loadSubStreams() }
        pokeControls()
    }

    // MARK: - Controls plumbing

    private func skipButton(icon: String, seconds: Double) -> some View {
        Button {
            seek(to: min(max(currentTime + seconds, 0), max(totalTime, 0)))
            pokeControls()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundColor(.white)
                .frame(width: 34, height: 34)
                .glassEffect(.regular, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    private func togglePlay() {
        PLog.add("按播放/暂停 isPlaying=\(isPlaying) isEnded=\(isEnded)")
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

    private func toggleControls() {
        PLog.add("toggleControls showControls=\(showControls) isPlaying=\(isPlaying)")
        if showControls && isPlaying {
            withAnimation { showControls = false }
            PLog.add("控件隐藏")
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
            PLog.add("pokeControls 控件显示")
            controlsGeneration += 1
        }
    }

    private func typeZH(_ t: String) -> String {
        switch t {
        case "Movie": return "电影"
        case "Episode": return "剧集单集"
        case "Series": return "剧集"
        default: return t
        }
    }

    private func stateZH(_ s: KSPlayerState) -> String {
        switch s {
        case .initialized: return "初始化"
        case .preparing: return "准备中"
        case .readyToPlay: return "可以播放"
        case .buffering: return "缓冲中"
        case .bufferFinished: return "缓冲完成"
        case .paused: return "已暂停"
        case .playedToTheEnd: return "播放结束"
        case .error: return "播放出错"
        default: return "\(s)"
        }
    }

    private func reloadTracks() {
        guard let player = coordinator.playerLayer?.player else {
            PLog.add("轨道刷新跳过：player 为空")
            return
        }
        audioTracks = player.tracks(mediaType: .audio)
        subtitleTracks = player.tracks(mediaType: .subtitle)
        subtitleInfos = coordinator.subtitleModel.subtitleInfos
        PLog.add("轨道刷新 音轨=\(audioTracks.count) 字幕轨=\(subtitleTracks.count) 字幕信息=\(subtitleInfos.count) [\(subtitleInfos.map { $0.name }.joined(separator: ","))]")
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
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                Image(systemName: "arrow.down")
                    .font(.caption2).bold()
                Text(speedText)
            }
            Text(clockText)
            HStack(spacing: 3) {
                Image(systemName: batteryIcon)
                Text(batteryText)
            }
        }
        .font(.caption2).bold()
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
        if let info = coordinator.playerLayer?.player.dynamicInfo {
            let bytes = Int64(info.bytesRead)
            if let last = lastBytesRead, bytes >= last {
                speedSamples.append(bytes - last)
                if speedSamples.count > 5 { speedSamples.removeFirst() }
                netSpeedBps = speedSamples.reduce(0, +) / Int64(speedSamples.count)
            }
            lastBytesRead = bytes
        }
    }

    // MARK: - Emby playback reporting

    private func setupReporting() {
        let box = progress.box
        coordinator.onPlay = { current, total in
            box.seconds = current
            box.total = total
            currentTime = current
            totalTime = total
            if !isSeeking {
                sliderValue = current
            }
            if !cues.isEmpty {
                let hit = cues.first { current >= $0.start && current <= $0.end }
                let txt = hit?.text ?? ""
                if txt != activeCue { activeCue = txt }
            } else if !activeCue.isEmpty {
                activeCue = ""
            }
        }
        client.reportPlaying(itemId: currentItem.Id)
    }

    private func reportProgress() {
        if audioTracks.isEmpty && subtitleTracks.isEmpty {
            reloadTracks()
        }
        let sel = coordinator.subtitleModel.selectedSubtitleInfo
        PLog.add("字幕状态 直供选中=\(selectedSubIndex.map(String.init) ?? "无") 直供句数=\(cues.count) 当前句=\(activeCue.isEmpty ? "无" : "有") 内核选中=\(sel?.name ?? "无") 内核句数=\(coordinator.subtitleModel.parts.count)")
        let ticks = Int64(max(0, progress.box.seconds) * 10_000_000)
        client.reportProgress(itemId: currentItem.Id,
                              positionTicks: ticks,
                              isPaused: !coordinator.state.isPlaying)
    }

    private func reportStopped() {
        let box = progress.box
        guard !box.stoppedReported else { return }
        box.stoppedReported = true
        let ticks = Int64(max(0, box.seconds) * 10_000_000)
        client.reportStopped(itemId: currentItem.Id, positionTicks: ticks)
    }
}

/// One parsed WebVTT cue for the server-delivered subtitle path.
struct SubCue {
    let start: Double
    let end: Double
    let text: String
}

func parseVTT(_ raw: String) -> [SubCue] {
    var out: [SubCue] = []
    let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
    for block in normalized.components(separatedBy: "\n\n") {
        let lines = block.components(separatedBy: "\n")
        guard let arrow = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
        let times = lines[arrow].components(separatedBy: "-->")
        guard times.count == 2, let s = vttTime(times[0]), let e = vttTime(times[1]) else { continue }
        let text = lines[(arrow + 1)...]
            .map { cleanVTTText($0) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        if !text.isEmpty {
            out.append(SubCue(start: s, end: e, text: text))
        }
    }
    return out.sorted { $0.start < $1.start }
}

private func vttTime(_ raw: String) -> Double? {
    let token = raw.trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? ""
    let nums = token.components(separatedBy: ":").compactMap { Double($0) }
    if nums.count == 3 { return nums[0] * 3600 + nums[1] * 60 + nums[2] }
    if nums.count == 2 { return nums[0] * 60 + nums[1] }
    return nil
}

private func cleanVTTText(_ s: String) -> String {
    var out = ""
    var inTag = false
    for ch in s {
        if ch == "<" { inTag = true }
        else if ch == ">" { inTag = false }
        else if !inTag { out.append(ch) }
    }
    return out
        .replacingOccurrences(of: "&amp;", with: "&")
        .replacingOccurrences(of: "&lt;", with: "<")
        .replacingOccurrences(of: "&gt;", with: ">")
        .trimmingCharacters(in: .whitespaces)
}

/// @StateObject needs an ObservableObject; this thin wrapper just holds the box.
final class PlaybackProgressBoxWrapper: ObservableObject {
    let box = PlaybackProgressBox()
}


/// Renders the current subtitle parts from KSPlayer's subtitle model.
/// The bare KSVideoPlayer has no subtitle rendering of its own (the full
/// KSVideoPlayerView overlays a subtitle view); without this, selecting
/// a subtitle track could never show anything.
struct SubtitleOverlay: View {
    @ObservedObject var model: SubtitleModel
    var bottomPadding: CGFloat = 92

    var body: some View {
        VStack {
            Spacer()
            VStack(spacing: 4) {
                ForEach(model.parts) { part in
                    if let img = part.image {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 64)
                    } else if let text = part.text?.string, !text.isEmpty {
                        Text(text)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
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
        v.showsRouteButton = false
        v.clipsToBounds = true
        findSlider(in: v)
        return v
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        if SystemVolumeSetter.slider == nil { findSlider(in: uiView) }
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
