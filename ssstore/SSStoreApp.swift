import UIKit
import UserNotifications
import UpdateCore

@main
final class SSStoreApplication: AppDelegate {
    override func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        StoreRuntime.prepare()
        UNUserNotificationCenter.current().delegate = FavoriteNotifications.shared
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
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = NativeTabs(model: AppModel())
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
            (window?.rootViewController as? NativeTabs)?.navigate(target)
            return
        }
        guard let link = AppStoreLink(url: url) else { return }
        (window?.rootViewController as? NativeTabs)?.openStoreLink(link)
    }
    func sceneWillResignActive(_ scene: UIScene) {
        (UIApplication.shared.delegate as? AppDelegate)?.applicationWillResignActive(UIApplication.shared)
    }
    func sceneWillEnterForeground(_ scene: UIScene) {
        (UIApplication.shared.delegate as? AppDelegate)?.applicationWillEnterForeground(UIApplication.shared)
    }
    func sceneDidBecomeActive(_ scene: UIScene) {
        (window?.rootViewController as? NativeTabs)?.model.resumeInstallRefreshes()
    }
    func sceneDidEnterBackground(_ scene: UIScene) { StoreRuntime.releaseTransientMemory() }
}

private final class FavoriteNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = FavoriteNotifications()
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.content.categoryIdentifier == "favorite-update" ? [.banner, .list] : [])
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        guard response.notification.request.content.categoryIdentifier == "favorite-update" else { completionHandler(); return }
        DispatchQueue.main.async {
            let scene = UIApplication.shared.connectedScenes.compactMap { $0.delegate as? SSStoreSceneDelegate }.first
            (scene?.window?.rootViewController as? NativeTabs)?.navigate(.favorites)
            completionHandler()
        }
    }
}
