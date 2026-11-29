import SwiftUI
import UIKit
import AVFoundation
import AVKit
import MediaPlayer
import KSPlayer

/// Reference box for playback position, written by KSPlayer's onPlay callback
/// (which fires on the main actor from the layer delegate) and read by the
/// progress timer / stop reporting.
/// Target for the tap recognizer installed directly on KSPlayer's
/// player view; forwards into the SwiftUI view's state.
final class PlayerTapHandler: NSObject {
    var onTap: (() -> Void)?
    @objc func handleTap() { onTap?() }
}

final class PlaybackProgressBox {
    var seconds: Double = 0
    var total: Double = 0
    var stoppedReported = false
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
    @State private var showOverview = false
    @State private var tapHandler = PlayerTapHandler()
    @State private var playerTapInstalled = false
    @State private var controlsGeneration = 0
    @State private var rate: Float = 1.0
    @State private var audioTracks: [MediaPlayerTrack] = []
    @State private var subtitleTracks: [MediaPlayerTrack] = []
    @State private var subtitleInfos: [any SubtitleInfo] = []

    // Status pill state (network speed / clock / battery).
    @State private var now = Date()
    @State private var batteryLevel: Float = -1
    @State private var netSpeedBps: Int64?
    @State private var lastBytesRead: Int64?
    @State private var speedSamples: [Int64] = []

    init(item: EmbyItem) {
        self.item = item
        // Use the FFmpeg-based player as the primary engine so every container
        // and codec (mkv, ass subtitles, ...) plays locally without transcoding.
        KSOptions.firstPlayerType = KSMEPlayer.self
    }

    private var options: KSOptions {
        let o = KSOptions()
        // Resume where the user left off; KSPlayer seeks inside the file itself.
        o.startPlayTime = Double(item.resumeTicks) / 10_000_000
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
                          url: client.directStreamURL(item),
                          options: options)
                .onStateChanged { _, state in
                    playerState = state
                    if state == .readyToPlay { reloadTracks(); setupPlayerTap() }
                }
                .ignoresSafeArea()
            // Taps are handled by a recognizer installed directly on
            // KSPlayer's player view (see setupPlayerTap): every overlay
            // approach loses hit-testing against that UIKit subtree.
            SubtitleOverlay(model: coordinator.subtitleModel,
                            bottomPadding: (showControls || !isPlaying) ? 106 : 28)
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.25), value: showControls)
            if isBuffering && !isEnded {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.4)
            }
            if playerState == .error {
                Text("播放出錯，請返回重試")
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
        }
        .task(id: controlsGeneration) {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if isPlaying && !isSeeking {
                withAnimation { showControls = false }
            }
        }
        .onAppear {
            UIDevice.current.isBatteryMonitoringEnabled = true
            refreshStatus()
            setupReporting()
        }
        .onReceive(progressTimer) { _ in reportProgress() }
        .onReceive(statusTimer) { _ in refreshStatus() }
        .onDisappear { reportStopped() }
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
                            reportStopped()
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.subheadline)
                                .foregroundColor(.white)
                                .frame(width: 34, height: 34)
                        }
                        .buttonStyle(.glass)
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

            HStack(spacing: 26) {
                skipButton(icon: "gobackward.15", seconds: -15)
                Button {
                    togglePlay()
                } label: {
                    Image(systemName: isEnded ? "arrow.counterclockwise" : (isPlaying ? "pause.fill" : "play.fill"))
                        .font(.system(size: 24))
                        .foregroundColor(.white)
                        .frame(width: 58, height: 58)
                }
                .buttonStyle(.glass)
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
            VolumeView()
                .frame(width: 118, height: 26)
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 11))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .glassEffect(.regular.tint(.black.opacity(0.25)), in: Capsule())
    }

    private var bottomArea: some View {
        VStack(spacing: 10) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if let sn = item.SeriesName, !sn.isEmpty {
                        Text(item.Name)
                            .font(.caption).bold()
                            .foregroundColor(.white.opacity(0.75))
                            .lineLimit(1)
                        Text(sn)
                            .font(.headline).bold()
                            .foregroundColor(.white)
                            .lineLimit(1)
                    } else {
                        Text(item.Name)
                            .font(.headline).bold()
                            .foregroundColor(.white)
                            .lineLimit(1)
                    }
                }
                .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                Spacer()
                HStack(spacing: 10) {
                    rateMenu
                    audioMenu
                    subtitleMenu
                    if item.Overview?.isEmpty == false {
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
                Text(item.Overview ?? "")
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
                Button("無可選音軌") {}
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
                coordinator.subtitleModel.selectedSubtitleInfo = nil
            } label: {
                if coordinator.subtitleModel.selectedSubtitleInfo == nil {
                    Label("关闭", systemImage: "checkmark")
                } else {
                    Text("关闭")
                }
            }
            ForEach(subtitleInfos, id: \.subtitleID) { info in
                Button {
                    coordinator.subtitleModel.selectedSubtitleInfo = info
                } label: {
                    if coordinator.subtitleModel.selectedSubtitleInfo?.subtitleID == info.subtitleID {
                        Label(info.name, systemImage: "checkmark")
                    } else {
                        Text(info.name)
                    }
                }
            }
            if subtitleInfos.isEmpty {
                Button("無可選字幕") {}
                    .disabled(true)
            }
        } label: {
            Image(systemName: "captions.bubble")
                .font(.subheadline)
                .foregroundColor(.white)
                .frame(width: 34, height: 34)
                .glassEffect(.regular.tint(.black.opacity(0.25)), in: Circle())
        }
    }

    // MARK: - Controls plumbing

    private func skipButton(icon: String, seconds: Double) -> some View {
        Button {
            seek(to: min(max(currentTime + seconds, 0), max(totalTime, 0)))
            pokeControls()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 19))
                .foregroundColor(.white)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.glass)
    }

    private func togglePlay() {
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
        if showControls && isPlaying {
            withAnimation { showControls = false }
        } else {
            pokeControls()
        }
    }

    private func pokeControls() {
        withAnimation { showControls = true }
        controlsGeneration += 1
    }

    /// The only reliable way to own taps: KSPlayer's player view carries
    /// its own full-screen tap/double-tap recognizers (on controllerView)
    /// that swallow every tap, and overlays lose hit-testing against that
    /// UIKit subtree. So disable theirs and install our recognizer on the
    /// player view itself; recognizers receive touches from the whole
    /// subtree, so a tap anywhere on the video lands here.
    private func setupPlayerTap() {
        // The bare KSVideoPlayer's on-screen view IS the player's own
        // video view (Coordinator.makeView returns player.view directly);
        // there is no VideoPlayerView wrapper in this path, which is why
        // the earlier cast-based attempt never installed anything.
        guard !playerTapInstalled,
              let v = coordinator.playerLayer?.player.view else { return }
        playerTapInstalled = true
        tapHandler.onTap = { toggleControls() }
        let tap = UITapGestureRecognizer(target: tapHandler,
                                         action: #selector(PlayerTapHandler.handleTap))
        tap.cancelsTouchesInView = false
        v.addGestureRecognizer(tap)
    }

    private func reloadTracks() {
        guard let player = coordinator.playerLayer?.player else { return }
        audioTracks = player.tracks(mediaType: .audio)
        subtitleTracks = player.tracks(mediaType: .subtitle)
        subtitleInfos = coordinator.subtitleModel.subtitleInfos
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
        }
        client.reportPlaying(itemId: item.Id)
    }

    private func reportProgress() {
        setupPlayerTap()
        if audioTracks.isEmpty && subtitleTracks.isEmpty {
            reloadTracks()
        }
        let ticks = Int64(max(0, progress.box.seconds) * 10_000_000)
        client.reportProgress(itemId: item.Id,
                              positionTicks: ticks,
                              isPaused: !coordinator.state.isPlaying)
    }

    private func reportStopped() {
        let box = progress.box
        guard !box.stoppedReported else { return }
        box.stoppedReported = true
        let ticks = Int64(max(0, box.seconds) * 10_000_000)
        client.reportStopped(itemId: item.Id, positionTicks: ticks)
    }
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

/// System volume slider for the player's top-right capsule.
struct VolumeView: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView()
        v.showsRouteButton = false
        v.tintColor = .white
        return v
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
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
