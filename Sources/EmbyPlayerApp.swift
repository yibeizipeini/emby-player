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

enum AppTab { case home, library, calendar, settings }

/// Floating bottom bar (his 2026-12-05 reference screenshot):
/// the system Tab(role: .search) rendered Search as a fifth tab
/// INSIDE the capsule on his phone, not as the separate round
/// button he wants. So the bar is hand-rolled: a glass capsule
/// with four tabs (首页 / 资源库 / 日历 / 设置) and, separated
/// by a gap, a round glass search button at the right edge.
/// The bar is attached to each tab's ROOT view via a bottom
/// safe-area inset, so pushed pages cover it exactly like the
/// system tab bar (no bar floating over detail pages).
struct FloatingTabBar: View {
    var selection: AppTab
    var onTab: (AppTab) -> Void
    var onSearch: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(spacing: 0) {
                barButton(tab: .home, title: "首页", icon: "house.fill")
                barButton(tab: .library, title: "资源库", icon: "rectangle.stack.fill")
                barButton(tab: .calendar, title: "追剧日历", icon: "calendar")
                barButton(tab: .settings, title: "设置", icon: "gearshape.fill")
            }
            // Same fixed height as the search circle (56) so the
            // capsule and the round button read as one set (his
            // 2026-12-05 note: sizes didn't match).
            .frame(height: 56)
            .glassEffect(.regular, in: Capsule())
            Button {
                onSearch()
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(Color(UIColor.label))
                    .frame(width: 56, height: 56)
                    .glassEffect(.regular, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private func barButton(tab: AppTab, title: String, icon: String) -> some View {
        let active = selection == tab
        return Button {
            onTab(tab)
        } label: {
            VStack(spacing: 2) {
                // 四个系统图标的字形盒高低不一（house 显高、
                // stack 显低），直接堆会看着没对齐（他
                // 2026-12-05 截图指的）：图标统一放进等高盒子
                // 居中，四列再等宽分布
                Image(systemName: icon)
                    .font(.system(size: 21, weight: .semibold))
                    .frame(height: 24)
                Text(title)
                    .font(.caption2)
                    .fontWeight(active ? .bold : .regular)
            }
            .foregroundColor(active ? Color.accentColor : Color(UIColor.label).opacity(0.75))
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension View {
    func floatingTabBar(selection: AppTab,
                        onTab: @escaping (AppTab) -> Void,
                        onSearch: @escaping () -> Void) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            FloatingTabBar(selection: selection, onTab: onTab, onSearch: onSearch)
        }
    }
}

struct MainTabView: View {
    @State private var selection: AppTab = .home
    @State private var visited: Set<AppTab> = [.home]
    @State private var showSearch = false

    private func pick(_ tab: AppTab) {
        selection = tab
        visited.insert(tab)
    }

    var body: some View {
        ZStack {
            if visited.contains(.home) {
                HomeView(tabSelection: selection,
                         onTab: { pick($0) },
                         onSearch: { showSearch = true })
                    .opacity(selection == .home ? 1 : 0)
                    .allowsHitTesting(selection == .home)
            }
            if visited.contains(.library) {
                NavigationStack {
                    AccountView()
                        .floatingTabBar(selection: selection,
                                        onTab: { pick($0) },
                                        onSearch: { showSearch = true })
                        .navigationDestination(for: EmbyItem.self) { item in
                            ItemDestination(item: item)
                        }
                }
                .opacity(selection == .library ? 1 : 0)
                .allowsHitTesting(selection == .library)
            }
            if visited.contains(.calendar) {
                NavigationStack {
                    FollowCalendarView()
                        .floatingTabBar(selection: selection,
                                        onTab: { pick($0) },
                                        onSearch: { showSearch = true })
                        .navigationDestination(for: EmbyItem.self) { item in
                            ItemDestination(item: item)
                        }
                        .navigationDestination(for: TMDBWork.self) { work in
                            DetailView(tmdbWork: work)
                        }
                }
                .opacity(selection == .calendar ? 1 : 0)
                .allowsHitTesting(selection == .calendar)
            }
            if visited.contains(.settings) {
                NavigationStack {
                    SettingsView()
                        .floatingTabBar(selection: selection,
                                        onTab: { pick($0) },
                                        onSearch: { showSearch = true })
                }
                .opacity(selection == .settings ? 1 : 0)
                .allowsHitTesting(selection == .settings)
            }
        }
        .fullScreenCover(isPresented: $showSearch) {
            NavigationStack {
                SearchView()
                    .navigationDestination(for: EmbyItem.self) { item in
                        ItemDestination(item: item)
                    }
                    .navigationDestination(for: TMDBWork.self) { work in
                        DetailView(tmdbWork: work)
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { showSearch = false } label: {
                                Image(systemName: "xmark")
                                    .font(.body.bold())
                            }
                        }
                    }
            }
        }
    }
}
