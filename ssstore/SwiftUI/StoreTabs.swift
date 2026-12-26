import SwiftUI
import UpdateCore

@MainActor
final class NativeTabs: ObservableObject {
    static weak var current: NativeTabs?
    let model: AppModel
    let apps: NativeApps
    let store: NativeStoreSearch
    let routes: [PagePath<NativePage>]
    @Published var selected = 0
    init(model: AppModel) {
        self.model = model
        let home = NativeApps(model)
        let search = NativeStoreSearch(model)
        apps = home
        store = search
        let roots: [NativePage] = [home, NativeData(model), NativeDownloads(model), search]
        routes = roots.map { PagePath($0) }
    }
    func openStoreLink(_ link: AppStoreLink) {
        routes[selected].top.modal = nil
        selected = 3
        store.searching = false
        routes[3].path = [NativeSharedProduct(model, link: link)]
    }

    func navigate(_ target: StoreDestination, bundleID: String? = nil) {
        guard routes[selected].top.modal == nil else { return }
        switch target {
        case .downloads: selected = 2
        case .search: selected = 3
        default: selected = 0
        }
        let route = routes[selected]
        route.path = []
        switch target {
        case .updates: apps.showApplications(.updates)
        case .refresh: Task { await model.refreshApps() }
        case .search:
            if let bundleID, !bundleID.isEmpty {
                route.path = [NativeSharedProduct(model, bundleID: bundleID, country: store.region)]
            } else { store.searching = true }
        case .downloads: break
        }
    }
}

struct StoreTabs: View {
    @ObservedObject var tabs: NativeTabs
    private func stack(_ index: Int) -> some View {
        let route = tabs.routes[index]
        return StoreStack(route: route) { page in StoreScreen(page: page, route: route) }
    }
    var body: some View {
        TabView(selection: Binding(get: { tabs.selected }, set: { index in
            if index == 0 {
                tabs.routes[0].path = []
                tabs.apps.showApplications()
            } else if index == 3 && tabs.selected == 3 {
                tabs.routes[3].path = []
                tabs.store.searching = true
            }
            tabs.selected = index
        })) {
            stack(0).tabItem { Label("应用", systemImage: "square.stack.3d.up") }.tag(0)
            stack(1).tabItem { Label("数据", systemImage: "chart.bar.xaxis") }.tag(1)
            stack(2).tabItem { Label("下载", systemImage: "arrow.down.circle") }.tag(2)
                .badge(Downloads.this.downloadingTaskCount)
            stack(3).tabItem { Label("搜索", systemImage: "magnifyingglass") }.tag(3)
        }
    }
}
