import SwiftUI
import Combine
import UpdateCore

@main
struct SSStoreApplication: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var downloads
    @StateObject private var tabs = NativeTabs(model: AppModel())
    @Environment(\.scenePhase) private var phase

    init() {
        StoreRuntime.prepare()
    }

    var body: some Scene {
        WindowGroup {
            StoreTabs(tabs: tabs)
                .onAppear { NativeTabs.current = tabs }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    LogManager.shared.write("[warning] [session] memory pressure")
                }
                .onOpenURL { url in
                    if url.scheme == "ssstore", url.host == "library",
                       let target = StoreDestination(rawValue: url.lastPathComponent), target != .refresh {
                        tabs.navigate(target)
                    } else if let link = AppStoreLink(url: url) {
                        tabs.openStoreLink(link)
                    }
                }
                .onChange(of: phase, initial: true) { old, new in
                    LogManager.shared.write("[info] [session] phase=\(new)")
                    if old == .active && new != .active {
                        downloads.applicationWillResignActive(UIApplication.shared)
                    }
                    if new == .active {
                        downloads.applicationWillEnterForeground(UIApplication.shared)
                        tabs.model.resumeInstallRefreshes()
                    } else if new == .background {
                        StoreRuntime.releaseTransientMemory()
                    }
                }
        }
    }
}
