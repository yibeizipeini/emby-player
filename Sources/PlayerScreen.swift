import SwiftUI
import UIKit
import AVFoundation
import KSPlayer

/// Reference box for playback position, written by KSPlayer's onPlay callback
/// (which fires on the main actor from the layer delegate) and read by the
/// progress timer / stop reporting.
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
    @State private var controlsGeneration = 0
    @State private var rate: Float = 1.0
    @State private var audioTracks: [MediaPlayerTrack] = []
    @State private var subtitleTracks: [MediaPlayerTrack] = []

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
                    if state == .readyToPlay { reloadTracks(); disablePlayerGestures() }
                }
                .ignoresSafeArea()
            // Tap catcher above the video, present only while the chrome is
            // hidden: KSPlayer's player view carries its own full-screen tap
            // recognizer (on its controllerView) that swallows every tap,
            // and a purely drawn SwiftUI layer cannot win hit-testing
            // against that real UIKit subview. A real UIView catcher can.
            if !showControls && isPlaying {
                TapCatcherView { toggleControls() }
                    .ignoresSafeArea()
            }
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
    }

    // MARK: - Liquid-glass chrome

    private var chrome: some View {
        GlassEffectContainer(spacing: 16) {
        ZStack {
            VStack {
                HStack(alignment: .top, spacing: 10) {
                    Button {
                        reportStopped()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.headline)
                            .foregroundColor(.white)
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.glass)
                    Spacer()
                    statusPill
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            HStack(spacing: 34) {
                skipButton(icon: "gobackward.15", seconds: -15)
                Button {
                    togglePlay()
                } label: {
                    Image(systemName: isEnded ? "arrow.counterclockwise" : (isPlaying ? "pause.fill" : "play.fill"))
                        .font(.system(size: 30))
                        .foregroundColor(.white)
                        .frame(width: 68, height: 68)
                }
                .buttonStyle(.glass)
                skipButton(icon: "goforward.15", seconds: 15)
            }

            VStack {
                Spacer()
                bottomBar
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text(item.Name)
                    .font(.subheadline).bold()
                    .foregroundColor(.white)
                    .lineLimit(1)
                Spacer()
                rateMenu
                tracksMenu
            }
            HStack(spacing: 12) {
                Text(formatTime(sliderValue))
                    .font(.caption).bold()
                    .foregroundColor(.white)
                    .frame(width: 54)
                Slider(value: $sliderValue, in: 0...max(totalTime, 1)) { editing in
                    if editing {
                        isSeeking = true
                        pokeControls()
                    } else {
                        seek(to: sliderValue)
                        isSeeking = false
                        pokeControls()
                    }
                }
                .tint(.white)
                Text("-" + formatTime(max(totalTime - sliderValue, 0)))
                    .font(.caption).bold()
                    .foregroundColor(.white)
                    .frame(width: 54)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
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
                .font(.subheadline).bold()
                .foregroundColor(.white)
                .frame(width: 46, height: 30)
        }
    }

    private var tracksMenu: some View {
        Menu {
            if !audioTracks.isEmpty {
                Section("音訊") {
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
                }
            }
            if !subtitleTracks.isEmpty {
                Section("字幕") {
                    ForEach(Array(subtitleTracks.enumerated()), id: \.offset) { _, track in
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
                }
            }
            if audioTracks.isEmpty && subtitleTracks.isEmpty {
                Button("無可選音軌/字幕") {}
                    .disabled(true)
            }
        } label: {
            Image(systemName: "captions.bubble")
                .font(.subheadline)
                .foregroundColor(.white)
                .frame(width: 38, height: 30)
        }
    }

    // MARK: - Controls plumbing

    private func skipButton(icon: String, seconds: Double) -> some View {
        Button {
            seek(to: min(max(currentTime + seconds, 0), max(totalTime, 0)))
            pokeControls()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundColor(.white)
                .frame(width: 52, height: 52)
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

    /// KSPlayer's player view installs its own full-screen tap and
    /// double-tap recognizers (on controllerView) whose only job is
    /// toggling the player's internal mask; they swallow every tap that
    /// reaches the video. Turn them off: our catcher view owns taps now.
    private func disablePlayerGestures() {
        guard let v = coordinator.playerLayer?.player.view as? VideoPlayerView else { return }
        v.tapGesture.isEnabled = false
        v.doubleTapGesture.isEnabled = false
    }

    private func reloadTracks() {
        guard let player = coordinator.playerLayer?.player else { return }
        audioTracks = player.tracks(mediaType: .audio)
        subtitleTracks = player.tracks(mediaType: .subtitle)
    }

    private func reloadTracksSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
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

    private var statusPill: some View {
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
        .font(.caption).bold()
        .foregroundColor(.white)
        .padding(.horizontal, 12)
        .frame(height: 38)
        .glassEffect(.regular, in: Capsule())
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


/// A real-UIView tap catcher. Purely drawn SwiftUI layers (Color.clear)
/// cannot win hit-testing against the player view's UIKit subviews, so
/// the tap that re-opens the chrome rides on an actual UIView with its
/// own recognizer, placed above the video only while chrome is hidden.
struct TapCatcherView: UIViewRepresentable {
    var onTap: () -> Void

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.handleTap))
        v.addGestureRecognizer(tap)
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onTap = onTap
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    final class Coordinator: NSObject {
        var onTap: () -> Void
        init(onTap: @escaping () -> Void) { self.onTap = onTap }
        @objc func handleTap() { onTap() }
    }
}
