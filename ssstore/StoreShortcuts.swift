import AppIntents
import UIKit

enum StoreDestination: String, AppEnum {
    case refresh, updates, downloads, search
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "操作"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .refresh: "刷新应用", .updates: "可更新", .downloads: "下载",
        .search: "搜索",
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
            if let tabs = UIApplication.shared.connectedScenes.compactMap({ ($0.delegate as? SSStoreSceneDelegate)?.tabs }).first {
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
