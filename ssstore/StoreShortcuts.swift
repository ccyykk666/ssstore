import AppIntents
import UIKit

enum StoreDestination: String, AppEnum {
    case refresh, updates, downloads, search, favorites, changes
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "操作"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .refresh: "刷新应用", .updates: "可更新", .downloads: "下载",
        .search: "搜索", .favorites: "收藏", .changes: "更新记录",
    ]
}

struct OpenStoreAction: AppIntent {
    static var title: LocalizedStringResource = "打开 ssstore"
    static var openAppWhenRun = true
    @Parameter(title: "操作") var destination: StoreDestination
    @Parameter(title: "Bundle ID") var bundleID: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        for _ in 0..<30 {
            if let tabs = UIApplication.shared.connectedScenes.compactMap({ ($0.delegate as? SSStoreSceneDelegate)?.window?.rootViewController as? NativeTabs }).first {
                tabs.navigate(destination, bundleID: bundleID)
                return .result()
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CocoaError(.userCancelled)
    }
}

struct StoreShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenStoreAction(), phrases: ["打开\(.applicationName)"], shortTitle: "应用管理", systemImageName: "square.stack.3d.up")
    }
}

extension NativeTabs {
    func navigate(_ target: StoreDestination, bundleID: String? = nil) {
        loadViewIfNeeded()
        guard presentedViewController == nil else { return }
        let index: Int
        switch target {
        case .downloads: index = 2
        case .search, .favorites: index = 3
        default: index = 0
        }
        guard let nav = viewControllers?[index] as? UINavigationController else { return }
        selectedIndex = index
        nav.popToRootViewController(animated: false)
        switch target {
        case .updates: apps.showApplications(.updates)
        case .refresh: Task { await model.refreshApps() }
        case .favorites: nav.pushViewController(FavoriteList(model, title: "我的收藏"), animated: false)
        case .changes: nav.pushViewController(ChangeList(model, title: "更新记录"), animated: false)
        case .search:
            if let bundleID, !bundleID.isEmpty {
                nav.pushViewController(NativeSharedProduct(model, bundleID: bundleID, country: store.region), animated: false)
            } else { store.focusSearch() }
        case .downloads: break
        }
    }
}
