import SwiftUI
import AVKit

struct PlayerScreen: View {
    @EnvironmentObject var client: EmbyClient
    @Environment(\.dismiss) private var dismiss
    let item: EmbyItem

    @State private var player: AVPlayer?
    private let progressTimer = Timer.publish(every: 10, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if let player {
                VideoPlayer(player: player)
                    .ignoresSafeArea()
            } else {
                ProgressView().tint(.white)
            }
            Button {
                stopAndDismiss()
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
        .onAppear { startPlayback() }
        .onReceive(progressTimer) { _ in reportProgress() }
        .onDisappear { reportStopped() }
    }

    private func startPlayback() {
        let url = client.streamURL(item)
        let p = AVPlayer(url: url)
        player = p
        client.reportPlaying(itemId: item.Id)
        p.play()
    }

    private func reportProgress() {
        guard let player else { return }
        let paused = player.rate == 0
        client.reportProgress(itemId: item.Id,
                              positionTicks: absoluteTicks(),
                              isPaused: paused)
    }

    private func reportStopped() {
        client.reportStopped(itemId: item.Id, positionTicks: absoluteTicks())
    }

    /// HLS stream may start at the resume offset; the server counts position from the
    /// item start when StartTimeTicks is used, and currentTime() on the player is
    /// relative to the playlist start, so add the resume offset back.
    private func absoluteTicks() -> Int64 {
        guard let player else { return item.resumeTicks }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite, seconds >= 0 else { return item.resumeTicks }
        return item.resumeTicks + Int64(seconds * 10_000_000)
    }

    private func stopAndDismiss() {
        player?.pause()
        reportStopped()
        dismiss()
    }
}
