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
    @AppStorage("appearance_mode") private var appearanceMode = 0

    private var colorScheme: ColorScheme? {
        switch appearanceMode {
        case 1: return .light
        case 2: return .dark
        default: return nil
        }
    }

    var body: some View {
        Group {
            if client.isLoggedIn {
                MainTabView()
            } else {
                LoginView()
            }
        }
        .preferredColorScheme(colorScheme)
    }
}

struct MainTabView: View {
    var body: some View {
        TabView {
            HomeView()
                .tabItem { Label("首页", systemImage: "house.fill") }
            NavigationStack {
                AccountView()
                    .navigationDestination(for: EmbyItem.self) { item in
                        ItemDestination(item: item)
                    }
            }
            .tabItem { Label("资源库", systemImage: "rectangle.stack.fill") }
            NavigationStack {
                SearchView()
                    .navigationDestination(for: EmbyItem.self) { item in
                        ItemDestination(item: item)
                    }
                    .navigationDestination(for: TMDBWork.self) { work in
                        DetailView(tmdbWork: work)
                    }
            }
            .tabItem { Label("搜索", systemImage: "magnifyingglass") }
            NavigationStack {
                SettingsView()
            }
            .tabItem { Label("设置", systemImage: "gearshape.fill") }
        }
    }
}
