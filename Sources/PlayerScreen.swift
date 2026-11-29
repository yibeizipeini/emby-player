import SwiftUI
import KSPlayer
import KSPlayerUI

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

    init(item: EmbyItem) {
        self.item = item
        // Use the FFmpeg-based player as the only engine so every container
        // and codec (mkv, ass subtitles, ...) plays locally without transcoding.
        // (playerTypes is nonisolated, unlike the MainActor firstPlayerType.)
        KSOptions.playerTypes = [KSMEPlayer.self]
    }

    private var options: KSOptions {
        let o = KSOptions()
        o.playerTypes = [KSMEPlayer.self]
        // Resume where the user left off; KSPlayer seeks inside the file itself.
        o.startPlayTime = Double(item.resumeTicks) / 10_000_000
        return o
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            KSVideoPlayerView(coordinator: coordinator,
                              url: client.directStreamURL(item),
                              options: options,
                              title: item.Name)
                .ignoresSafeArea()
            Button {
                reportStopped()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .glassEffect(.regular, in: Circle())
                    .padding()
            }
            .buttonStyle(.plain)
        }
        .onAppear { setupReporting() }
        .onReceive(progressTimer) { _ in reportProgress() }
        .onDisappear { reportStopped() }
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
