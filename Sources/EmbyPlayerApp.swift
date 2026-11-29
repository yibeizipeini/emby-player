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
            MainTabView()
        } else {
            LoginView()
        }
    }
}

struct MainTabView: View {
    var body: some View {
        TabView {
            HomeView()
                .tabItem { Label("首頁", systemImage: "house.fill") }
            NavigationStack {
                LibrariesView()
                    .navigationDestination(for: EmbyItem.self) { item in
                        ItemDestination(item: item)
                    }
            }
            .tabItem { Label("資源庫", systemImage: "rectangle.stack.fill") }
            NavigationStack {
                SearchView()
                    .navigationDestination(for: EmbyItem.self) { item in
                        ItemDestination(item: item)
                    }
            }
            .tabItem { Label("搜索", systemImage: "magnifyingglass") }
            NavigationStack {
                SettingsView()
            }
            .tabItem { Label("設置", systemImage: "gearshape.fill") }
        }
    }
}
