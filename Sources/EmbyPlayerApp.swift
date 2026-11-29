import SwiftUI

@main
struct EmbyPlayerApp: App {
    @StateObject private var client = EmbyClient()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(client)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var client: EmbyClient

    var body: some View {
        if client.isLoggedIn {
            HomeView()
        } else {
            LoginView()
        }
    }
}
