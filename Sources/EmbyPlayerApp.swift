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
            .compactMap({ $0 as? UIWindowScene }).first else {
            PLog.add(.player, "orientation set mask=\(newMask.rawValue) rotateTo=\(orientation.rawValue) NO SCENE")
            return
        }
        // Logged unconditionally (2026-12-04, his standing rule:
        // logging is built in BEFORE problems, not bolted on after)
        // — the 2026-12-04 half-screen relapse lives somewhere in
        // this geometry-update path, and the scene's own report of
        // its bounds is half the evidence.
        PLog.add(.player, "orientation set mask=\(newMask.rawValue) rotateTo=\(orientation.rawValue) sceneBounds=\(scene.screen.bounds) sceneOrientation=\(scene.effectiveGeometry.interfaceOrientation.rawValue)")
        scene.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation))
    }
}

@main
struct EmbyPlayerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var client = EmbyClient()

    init() {
        PLog.add(.player, "app launched")
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(client)
        }
    }
}

/// Global capsule notifications for actions that don't belong to
/// one screen — the long-press marking actions (标记已观看 /
/// 清除播放进度 / 移出继续观看 / 标记已观看到这集) report their
/// real server result here (he asked 2026-12-03 22:37: marking
/// needs success/failure capsules, clearing progress the same).
/// Before this, those actions used try? and failed silently.
/// Style matches the per-screen toasts: green check, red X
/// (his colour rule 2026-12-03), auto-hide after 2 seconds.
/// show() is callable from any context; it hops to the main
/// queue itself.
final class ToastCenter: ObservableObject {
    static let shared = ToastCenter()
    @Published var text: String?
    @Published var ok = true
    private var generation = 0

    func show(_ text: String, ok: Bool = true) {
        DispatchQueue.main.async {
            self.ok = ok
            withAnimation(.easeOut(duration: 0.25)) { self.text = text }
            self.generation += 1
            let gen = self.generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard self.generation == gen else { return }
                withAnimation(.easeOut(duration: 0.25)) { self.text = nil }
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var client: EmbyClient
    @AppStorage("appearance_mode") private var appearanceMode = 0
    @StateObject private var toastCenter = ToastCenter.shared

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
        .overlay(alignment: .top) {
            if let text = toastCenter.text {
                HStack(spacing: 6) {
                    Image(systemName: toastCenter.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundColor(toastCenter.ok ? .green : .red)
                    Text(text)
                        .font(.subheadline).bold()
                }
                .foregroundColor(Color(UIColor.label))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .glassEffect(.regular, in: Capsule())
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }
}

struct MainTabView: View {
    var body: some View {
        // iOS 26 Tab API (his 2026-12-05 layout): four regular
        // tabs — 首页 / 资源库 / 日历 / 设置 — and Search leaves
        // the tab row for the system's separate search button at
        // the trailing edge of the tab bar (Tab role .search).
        TabView {
            Tab("首页", systemImage: "house.fill") {
                HomeView()
            }
            Tab("资源库", systemImage: "rectangle.stack.fill") {
                NavigationStack {
                    AccountView()
                        .navigationDestination(for: EmbyItem.self) { item in
                            ItemDestination(item: item)
                        }
                }
            }
            Tab("日历", systemImage: "calendar") {
                NavigationStack {
                    FollowCalendarView()
                        .navigationDestination(for: EmbyItem.self) { item in
                            ItemDestination(item: item)
                        }
                        .navigationDestination(for: TMDBWork.self) { work in
                            DetailView(tmdbWork: work)
                        }
                }
            }
            Tab("设置", systemImage: "gearshape.fill") {
                NavigationStack {
                    SettingsView()
                }
            }
            Tab(role: .search) {
                NavigationStack {
                    SearchView()
                        .navigationDestination(for: EmbyItem.self) { item in
                            ItemDestination(item: item)
                        }
                        .navigationDestination(for: TMDBWork.self) { work in
                            DetailView(tmdbWork: work)
                        }
                }
            }
        }
    }
}
