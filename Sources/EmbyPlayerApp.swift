import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppOrientation.mask
    }
}

/// App-wide orientation gate: browsing stays portrait, the player
/// switches the app to landscape while it is on screen.
enum AppOrientation {
    static var mask: UIInterfaceOrientationMask = .portrait

    static func set(_ newMask: UIInterfaceOrientationMask, rotateTo orientation: UIInterfaceOrientationMask) {
        mask = newMask
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation))
    }
}

@main
struct EmbyPlayerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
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
