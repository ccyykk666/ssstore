import UIKit
import Symbols
import Combine
import Observation
import ApplePackage
import UpdateCore
import QuickLook
import UniformTypeIdentifiers
import ZIPFoundation

private extension AppRecord {
    func matchesSearchQuery(_ query: String) -> Bool {
        query.isEmpty || installed.name.localizedCaseInsensitiveContains(query) || id.localizedCaseInsensitiveContains(query)
    }
}

@MainActor
final class NativeApps: NativeSearchPage {
    enum Filter { case all, attention, updates, pending, failed }
    var filter = Filter.all
    private var menuKey = ""
    init(_ model: AppModel) { super.init(model, title: "ssstore") }
    func showApplications(_ filter: Filter = .all) {
        self.filter = filter; query = ""; searching = false
        reload()
    }
    override func prepare() {
        prompt = "搜索应用或 Bundle ID"
        leading = [PageTool("设置", "gearshape") { [weak self] in
            guard let self else { return }
            sheet(NativeSettings(model))
        }]
    }
    override func rows() -> [NativeSection] {
        let refreshing = model.isRefreshingApps
        let includeSystem = UserDefaults.standard.bool(forKey: "includeSystemApps")
        let listed = model.records.filter { includeSystem || !$0.installed.isSystem }
        let progress = model.matchProgress.flatMap { $0.scope == model.country ? $0 : nil }
        let revealed = progress.map { Set($0.revealedMatches.map(\.id)) }
        let statistics = progress?.statistics(visibleIDs: Set(listed.map(\.id))) ?? ApplicationMatchStatistics(matches: listed.map { ApplicationMatch(record: $0, scope: model.country) })
        if (filter == .failed && statistics.failures == 0) || (filter == .updates && statistics.updates == 0) { filter = .all }
        let key = "\(model.isChecking)|\(filter)|\(includeSystem)"
        if key != menuKey {
            menuKey = key
            var actions = [PageAction]()
            if model.isChecking {
                actions.append(PageAction("停止刷新", "stop.circle") { [weak self] in self?.model.cancelCheck() })
            }
            actions.append(PageAction("仅显示差异项", "line.3.horizontal.decrease", selected: filter == .attention) { [weak self] in
                guard let self else { return }
                filter = filter == .attention ? .all : .attention
                reload()
            })
            actions.append(PageAction("显示系统应用", "gearshape", selected: includeSystem) { [weak self] in
                UserDefaults.standard.set(!includeSystem, forKey: "includeSystemApps")
                self?.reload()
            })
            trailing = [PageTool("更多", "ellipsis", menu: actions)]
        }
        var summary = [NativeRow(title: "", metrics: [statistics.applications, statistics.updates, statistics.pending, statistics.failures], metricActions: [
            0: { [weak self] in self?.showApplications() },
            1: { [weak self] in self?.showApplications(.updates) },
            2: { [weak self] in self?.showApplications(.pending) },
            3: { [weak self] in self?.showApplications(.failed) }
        ])]
        for warning in [model.scanWarning, model.queryWarning] where !warning.isEmpty { summary.append(NativeRow(title: warning, color: .systemOrange)) }
        let filtered = listed.filter { record in
            let matched = revealed?.contains(record.id) ?? true
            let included: Bool
            switch filter {
            case .all: included = true
            case .attention: included = matched && record.status(country: model.country) != .current
            case .updates: included = matched && [.different, .update].contains(record.status(country: model.country))
            case .pending: included = matched && record.error == nil && record.status(country: model.country) == .unknown
            case .failed: included = matched && record.error != nil
            }
            return included && record.matchesSearchQuery(query)
        }
        if refreshing, listed.isEmpty {
            return [NativeSection(rows: summary), .loading(.app, label: "正在读取应用")]
        }
        let rows = filtered.map { record -> NativeRow in
            let matched = revealed?.contains(record.id) ?? true
            let status = record.status(country: model.country)
            let update = matched && (status == .different || status == .update)
            let tag = update ? "新版本" : (matched && status == .unknown ? "待核对" : "")
            return NativeRow(title: record.installed.name, detail: "本机 \(record.displayedVersion(country: model.country) ?? "未知")　商店 \(record.release.flatMap { $0.matches(scope: self.model.country) ? $0.version : nil } ?? "—")" + (matched && record.error != nil ? "\n查询失败" : ""), icon: model.localIconURL(for: record.installed) ?? record.release?.iconURL, action: { [weak self] in guard let self else { return }; push(NativeAppDetail(model, id: record.id)) }, delete: { [weak self] in self?.model.ignoreApp(record.id) }, deleteTitle: "忽略", badge: tag.isEmpty ? nil : tag, compact: true)
        }
        return [NativeSection(rows: summary), NativeSection(title: "共\(filtered.count)个应用", rows: rows.isEmpty ? [NativeRow(title: "暂无匹配应用")] : rows)]
    }
}

@MainActor
final class NativeAppDetail: NativePage {
    let id: String
    init(_ model: AppModel, id: String) { self.id = id; super.init(model, title: "版本详情") }
    override func rows() -> [NativeSection] {
        guard let record = model.records.first(where: { $0.id == id }) else { return [] }
        let app = record.installed
        let version = record.displayedVersion(country: model.country)
        var fields = [
            NativeRow(title: app.name, icon: model.localIconURL(for: app)),
            NativeRow(title: "本机版本", detail: version ?? "未知"),
        ]
        if let original = app.version, original != version {
            fields.append(NativeRow(title: "原始版本", detail: original))
        }
        fields += [
            NativeRow(title: "构建号", detail: app.build ?? "未提供"),
            NativeRow(title: "构建 SDK", detail: app.buildSDKDescription ?? "未提供"),
            NativeRow(title: "Bundle ID", detail: record.id),
            link("应用数据") { [weak self] in
                guard let self else { return }
                push(NativeData(model, bundle: id))
            },
        ]

        var store: [NativeRow] = []
        if let release = record.release {
            store += [
                NativeRow(title: "最新版本", detail: release.version),
                NativeRow(title: "更新时间", detail: release.releasedAt ?? "未提供"),
                NativeRow(title: "最低系统版本", detail: release.minimumOS ?? "未提供"),
            ]
        }
        store.append(link("商店页") { [weak self] in self?.openStore(for: record) })

        var result = [
            NativeSection(rows: fields),
            NativeSection(title: "商店", rows: store),
            NativeSection(title: "更新说明", rows: [NativeRow(title: record.release?.notes ?? "暂无更新说明")]),
        ]
        if let error = record.error { result.append(NativeSection(rows: [NativeRow(title: error, color: .systemOrange)])) }
        return result
    }

    private func openStore(for record: AppRecord) {
        guard isCurrent else { return }
        let region = (record.release?.country ?? (model.country == StoreQueryPolicy.chinaThenUS ? "cn" : model.country)).uppercased()
        push(NativeSharedProduct(model, bundleID: record.effectiveBundleID, country: region))
    }
}

@MainActor
final class NativeStoreSearch: NativeSearchPage {
    var region = UserDefaults.standard.string(forKey: "searchRegion") ?? "US"
    var entity = EntityType.iPhone
    var results: [AppStore.AppPackage] = []
    var request: Task<Void, Never>?
    var generation = UUID()
    var error: String?
    var loading = false
    private var menuKey = ""
    init(_ model: AppModel) { super.init(model, title: "搜索") }
    override func prepare() {
        prompt = "关键词、Bundle ID 或链接"
    }
    override func rows() -> [NativeSection] {
        let regions = AppStore.this.possibleRegions.sorted()
        if let first = regions.first, !regions.contains(region) {
            region = first
            UserDefaults.standard.set(first, forKey: "searchRegion")
            reset()
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let includeSystem = UserDefaults.standard.bool(forKey: "includeSystemApps")
        let localResults = term.isEmpty ? [] : model.records.filter {
            (includeSystem || !$0.installed.isSystem) && $0.matchesSearchQuery(term)
        }
        let key = ([region, entity.rawValue] + regions).joined(separator: "|")
        if key != menuKey {
            menuKey = key
            trailing = []
            if !regions.isEmpty {
                trailing.append(PageTool(region, "globe", menu: regions.map { code in
                    PageAction(StoreRegionNames.name(code) + "  " + code, selected: code == region) { [weak self] in
                        self?.region = code
                        UserDefaults.standard.set(code, forKey: "searchRegion")
                        self?.reset()
                        self?.reload()
                    }
                }))
            }
            trailing.append(PageTool("平台", entity.iconName, menu: EntityType.allCases.map { type in
                PageAction(type.rawValue, selected: type == entity) { [weak self] in
                    self?.entity = type; self?.reset(); self?.reload()
                }
            }))
        }
        var sections: [NativeSection] = []
        if !localResults.isEmpty {
            sections.append(NativeSection(title: "本机应用", rows: localResults.map { record in
                NativeRow(title: record.installed.name, detail: record.id,
                          icon: model.localIconURL(for: record.installed) ?? record.release?.iconURL,
                          action: { [weak self] in
                              guard let self else { return }
                              push(NativeAppDetail(model, id: record.id))
                          }, compact: true)
            }))
        }
        if let error { sections.append(NativeSection(rows: [NativeRow(title: error, color: .systemRed)])) }
        if loading {
            sections.append(.loading(.app, label: "正在搜索"))
        } else if !results.isEmpty {
            sections.append(NativeSection(title: "\(results.count) 个结果", rows: results.map { package in NativeRow(title: package.software.name, detail: package.software.sellerName, icon: URL(string: package.software.artworkUrl), action: { [weak self] in guard let self else { return }; push(NativeProduct(model, package: package, region: region)) }, compact: true) }))
        }
        return sections
    }
    override func queryChanged() { reset(); scheduleReload() }
    override func submit() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { reset(); reload(); return }
        if let link = AppStoreLink.parse(term) {
            reset()
            searching = false; push(NativeSharedProduct(model, link: link))
            return
        }
        reset(); let id = generation; let country = region; let type = entity
        loading = true; reload()
        request = Task { [weak self] in
            defer { if let self, generation == id { request = nil } }
            do {
                var apps = try await ApplePackage.Searcher.search(term: term, countryCode: country, limit: 32, entityType: type)
                try Task.checkCancellation()
                if term.contains("."), !term.contains(where: \.isWhitespace),
                   let app = try? await ApplePackage.Lookup.lookup(bundleID: term, countryCode: country, entityType: type) {
                    apps.removeAll { $0.bundleID == app.bundleID }
                    apps.insert(app, at: 0)
                }
                try Task.checkCancellation()
                guard let self, generation == id else { return }
                results = apps.map { AppStore.AppPackage(software: $0, entityType: type) }; loading = false; reload()
            } catch { guard let self, !Task.isCancelled, generation == id else { return }; self.error = error.localizedDescription; loading = false; reload() }
        }
    }
    func reset() { request?.cancel(); request = nil; generation = UUID(); results = []; error = nil; loading = false }
}
