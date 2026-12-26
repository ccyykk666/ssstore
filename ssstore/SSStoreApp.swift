import SwiftUI
import UIKit
import UpdateCore

@main
final class SSStoreApplication: AppDelegate {
    override func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        StoreRuntime.prepare()
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Default", sessionRole: session.role)
        configuration.delegateClass = SSStoreSceneDelegate.self
        return configuration
    }
}

@MainActor
final class SSStoreSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private(set) var tabs: NativeTabs?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        let tabs = NativeTabs(model: AppModel())
        self.tabs = tabs
        window.rootViewController = UIHostingController(rootView: StoreTabs(tabs: tabs))
        self.window = window
        window.makeKeyAndVisible()
        if let url = connectionOptions.urlContexts.first?.url { open(url) }
    }
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        if let url = URLContexts.first?.url { open(url) }
    }
    private func open(_ url: URL) {
        if url.scheme == "ssstore", url.host == "library",
           let target = StoreDestination(rawValue: url.lastPathComponent), target != .refresh {
            tabs?.navigate(target)
            return
        }
        guard let link = AppStoreLink(url: url) else { return }
        tabs?.openStoreLink(link)
    }
    func sceneWillResignActive(_ scene: UIScene) {
        (UIApplication.shared.delegate as? AppDelegate)?.applicationWillResignActive(UIApplication.shared)
    }
    func sceneWillEnterForeground(_ scene: UIScene) {
        (UIApplication.shared.delegate as? AppDelegate)?.applicationWillEnterForeground(UIApplication.shared)
    }
    func sceneDidBecomeActive(_ scene: UIScene) {
        tabs?.model.resumeInstallRefreshes()
    }
    func sceneDidEnterBackground(_ scene: UIScene) { StoreRuntime.releaseTransientMemory() }
}
