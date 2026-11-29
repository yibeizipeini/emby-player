import SwiftUI
import UIKit
import KSPlayer

/// Reference box for playback position, written by KSPlayer's onPlay callback
/// (which fires on the main actor from the layer delegate) and read by the
/// progress timer / stop reporting.
final class PlaybackProgressBox {
    var seconds: Double = 0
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
    @State private var now = Date()
    @State private var batteryLevel: Float = -1
    @State private var netSpeedBps: Int64?
    @State private var lastBytesRead: Int64?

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

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            KSVideoPlayerView(coordinator: coordinator,
                              url: client.directStreamURL(item),
                              options: options,
                              title: item.Name)
                .ignoresSafeArea()
            HStack(alignment: .top, spacing: 10) {
                Button {
                    reportStopped()
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(width: 38, height: 38)
                        .glassEffect(.regular, in: Circle())
                }
                .buttonStyle(.plain)
                Text(item.Name)
                    .font(.subheadline).bold()
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .glassEffect(.regular, in: Capsule())
                Spacer()
                statusPill
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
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

    // MARK: status pill (network speed / clock / battery), liquid glass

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
                netSpeedBps = bytes - last
            }
            lastBytesRead = bytes
        }
    }

    private func setupReporting() {
        let box = progress.box
        coordinator.onPlay = { current, _ in
            box.seconds = current
        }
        client.reportPlaying(itemId: item.Id)
    }

    private func reportProgress() {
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
