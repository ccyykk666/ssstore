import UIKit
import Observation
import ApplePackage
import UpdateCore
import UserNotifications

struct StoreFavorite: Codable, Identifiable {
    let region: String
    let bundle: String
    let name: String
    let artwork: String
    var version: String
    var unread = false
    var id: String { region + "/" + bundle }
}

@MainActor @Observable
final class AppLibrary {
    var batchIDs = Set<UUID>()
    private var skipped = UserDefaults.standard.dictionary(forKey: "skippedReleases") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(skipped, forKey: "skippedReleases") }
    }
    func isSkipped(_ record: AppRecord) -> Bool {
        guard let release = record.release, let version = release.externalVersionID else { return false }
        return skipped[record.id] == release.country + "/" + version
    }
    func toggleSkip(_ record: AppRecord) {
        guard let release = record.release, let version = release.externalVersionID else { return }
        skipped[record.id] = isSkipped(record) ? nil : release.country + "/" + version
    }

    var autoConnect = UserDefaults.standard.bool(forKey: "automaticLoopback") {
        didSet { UserDefaults.standard.set(autoConnect, forKey: "automaticLoopback") }
    }
    var autoDisconnect = UserDefaults.standard.bool(forKey: "automaticDisconnect") {
        didSet { UserDefaults.standard.set(autoDisconnect, forKey: "automaticDisconnect") }
    }
    var notify = UserDefaults.standard.bool(forKey: "notifyFavorites") {
        didSet { UserDefaults.standard.set(notify, forKey: "notifyFavorites") }
    }
    var changes: [InstallationChange] = AppLibrary.load("installationChanges") {
        didSet { save(changes, "installationChanges") }
    }
    var favorites: [StoreFavorite] = AppLibrary.load("storeFavorites") {
        didSet { save(favorites, "storeFavorites") }
    }
    private(set) var checking = false
    private(set) var failed = Set<String>()

    private static func load<T: Decodable>(_ key: String) -> [T] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([T].self, from: data)) ?? []
    }

    private func save<T: Encodable>(_ list: [T], _ key: String) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
    }

    func record(_ events: [InstallationChange]) {
        guard !events.isEmpty else { return }
        changes = Array((events + changes).prefix(500))
    }

    func refreshFavorites(known: [StoreRelease] = []) {
        guard !checking, !favorites.isEmpty else { return }
        checking = true
        failed.removeAll()
        Task {
            defer { checking = false }
            for (region, items) in Dictionary(grouping: favorites, by: \.region) {
                let country = region.lowercased()
                var releases = Dictionary(known.filter { $0.country == country }.map { ($0.bundleID, $0) },
                                          uniquingKeysWith: { first, _ in first })
                let missing = items.map(\.bundle).filter { releases[$0] == nil }
                for ids in AppleLookup.batches(bundleIDs: missing) {
                    do {
                        let batch = try await AppleLookup.fetchBatch(bundleIDs: ids, country: country)
                        releases.merge(batch.releases) { _, new in new }
                        if batch.stopAfterBatch { break }
                    } catch { break }
                }
                for item in items {
                    guard let i = favorites.firstIndex(where: { $0.id == item.id }) else { continue }
                    guard let release = releases[item.bundle] else { failed.insert(item.id); continue }
                    guard release.version != favorites[i].version else { continue }
                    favorites[i].version = release.version
                    if let version = release.externalVersionID, skipped[item.bundle] == country + "/" + version { continue }
                    favorites[i].unread = true
                    if notify {
                        let content = UNMutableNotificationContent()
                        content.title = item.name
                        content.body = "版本 " + release.version
                        content.categoryIdentifier = "favorite-update"
                        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: item.id, content: content, trigger: nil))
                    }
                }
            }
        }
    }
}

@MainActor
final class ChangeList: NativeSearchPage {
    override func rows() -> [NativeSection] {
        let changes = model.library.changes.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.bundleID.localizedCaseInsensitiveContains(query) }
        let days = Dictionary(grouping: changes) { Calendar.current.startOfDay(for: $0.date) }
        contentUnavailableConfiguration = days.isEmpty ? UIContentUnavailableConfiguration.emptyState("暂无记录", symbol: "clock") : nil
        return days.keys.sorted(by: >).map { day in
            NativeSection(title: day.formatted(date: .long, time: .omitted), rows: (days[day] ?? []).map { change in
                let text: String
                switch (change.before, change.after) {
                case let (a?, b?): text = "\(a) → \(b)"
                case let (nil, b?): text = "新安装　\(b)"
                default: text = "已卸载"
                }
                return NativeRow(title: change.name, detail: text, badge: change.date.formatted(date: .omitted, time: .shortened))
            })
        }
    }
}

extension UIContentUnavailableConfiguration {
    static func emptyState(_ title: String, symbol: String) -> Self {
        var state = Self.empty()
        state.text = title
        state.image = UIImage(systemName: symbol)
        return state
    }
}

@MainActor
final class FavoriteList: NativeSearchPage {
    override func rows() -> [NativeSection] {
        let library = model.library
        let refresh = UIBarButtonItem(systemItem: .refresh, primaryAction: UIAction { _ in library.refreshFavorites() })
        refresh.isEnabled = !library.checking && !library.favorites.isEmpty
        navigationItem.rightBarButtonItem = refresh
        let items = library.favorites.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.bundle.localizedCaseInsensitiveContains(query) }
        contentUnavailableConfiguration = items.isEmpty ? UIContentUnavailableConfiguration.emptyState("暂无收藏", symbol: "star") : nil
        let rows = items.map { item in
            NativeRow(title: item.name, detail: "\(item.region)　\(item.version)", icon: URL(string: item.artwork), action: { [weak self] in
                guard let self else { return }
                if let i = library.favorites.firstIndex(where: { $0.id == item.id }) { library.favorites[i].unread = false }
                push(NativeSharedProduct(model, bundleID: item.bundle, country: item.region))
            }, delete: { library.favorites.removeAll { $0.id == item.id } }, deleteTitle: "取消收藏",
            badge: library.failed.contains(item.id) ? "查询失败" : (item.unread ? "新版本" : nil), compact: true)
        }
        return [NativeSection(title: library.checking ? "正在检查更新…" : "", rows: rows)]
    }
}

@MainActor
final class AccountDownloads: NativeSearchPage {
    var accountID = ""
    private var onlyUninstalled = false
    override func rows() -> [NativeSection] {
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: onlyUninstalled ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"), primaryAction: UIAction(title: "仅显示未安装") { [weak self] _ in
            self?.onlyUninstalled.toggle()
            self?.reload()
        })
        let installed = Set(model.records.map(\.id)).union(model.ignoredApps.bundleIDs)
        let items = Downloads.this.manifests.filter {
            let app = $0.package.software
            return $0.account.id == accountID && (!onlyUninstalled || !installed.contains(app.bundleID)) &&
                (query.isEmpty || app.name.localizedCaseInsensitiveContains(query) || app.bundleID.localizedCaseInsensitiveContains(query))
        }.sorted { $0.creation > $1.creation }
        contentUnavailableConfiguration = items.isEmpty ? UIContentUnavailableConfiguration.emptyState("暂无下载记录", symbol: "arrow.down.circle") : nil
        return [NativeSection(rows: items.map { item in
            NativeRow(title: item.package.software.name, detail: item.state.status.title, icon: URL(string: item.package.software.artworkUrl),
                      action: { [weak self] in guard let self else { return }; push(NativePackage(model, package: item)) },
                      badge: item.package.software.version, compact: true)
        })]
    }
}

@MainActor
final class BatchUpdates: NativePage {
    private var selected = Set<String>()
    private var results = [String: String]()
    private var chosen = [String: String]()
    private var installing = false
    private var packages: [PackageManifest] {
        get { Downloads.this.manifests.filter { model.library.batchIDs.contains($0.id) } }
        set { model.library.batchIDs = Set(newValue.map(\.id)) }
    }
    private var candidates: [AppRecord] {
        model.records.filter { record in
            guard record.effectiveBundleID == record.id, !record.installed.isSystem, !model.library.isSkipped(record), let release = record.release,
                  record.status(country: model.country) == .different else { return false }
            return VersionOrder.status(installed: record.installed.version, latest: release.version) == .update
        }
    }
    private func account(for record: AppRecord) -> String? {
        let region = record.release?.country.uppercased() ?? ""
        let ids = AppStore.this.eligibleAccounts(for: region).map(\.id)
        if let id = chosen[record.id], ids.contains(id) { return id }
        if let item = Downloads.this.manifests.first(where: { $0.completed && $0.package.id == record.effectiveBundleID && ids.contains($0.account.id) }) {
            return item.account.id
        }
        return ids.count == 1 ? ids.first : nil
    }
    override func rows() -> [NativeSection] {
        let apps = candidates
        let eligible = Set(apps.filter { account(for: $0) != nil }.map(\.id))
        let selection = selected.intersection(eligible)
        let all = !eligible.isEmpty && selection == eligible
        let toggle = UIBarButtonItem(title: all ? "取消全选" : "全选", primaryAction: UIAction { [weak self] _ in
            self?.selected = all ? [] : eligible
            self?.reload()
        })
        toggle.isEnabled = !working && !eligible.isEmpty
        navigationItem.rightBarButtonItem = toggle
        let ready = packages.filter { item in
            item.completed && Downloads.this.manifests.contains(item) &&
                apps.contains { $0.id == item.package.id && $0.release?.version == item.package.software.version }
        }
        contentUnavailableConfiguration = apps.isEmpty && ready.isEmpty ? UIContentUnavailableConfiguration.emptyState("暂无可更新应用", symbol: "checkmark.circle") : nil
        var controls = [NativeRow]()
        if !apps.isEmpty {
            controls.append(NativeRow(title: working ? (installing ? "正在安装…" : "正在加入下载…") : "下载所选（\(selection.count)）",
                color: selection.isEmpty || working ? .secondaryLabel : .systemBlue,
                action: selection.isEmpty || working ? nil : { [weak self] in self?.enqueue(apps.filter { selection.contains($0.id) }) }))
        }
        if !ready.isEmpty && !working && model.hasPairing {
            controls.append(link("安装已下载（\(ready.count)）") { [weak self] in self?.install(ready) })
        }
        let rows = apps.map { record in
            let id = record.id
            let accountID = account(for: record)
            let state = packages.first { $0.package.id == record.id }?.state
            let subtitle = state?.error ?? state?.status.title ?? accountID ?? "选择账户"
            let version = (record.installed.version ?? "") + " → " + (record.release?.version ?? "")
            return NativeRow(title: record.installed.name, detail: version + "\n" + (results[id] ?? subtitle),
                icon: model.localIconURL(for: record.installed) ?? record.release?.iconURL, action: { [weak self] in
                    guard let self, !working else { return }
                    if selected.remove(id) != nil { reload(); return }
                    let accounts = AppStore.this.eligibleAccounts(for: record.release?.country.uppercased() ?? "")
                    guard !accounts.isEmpty else { alert("请先添加此地区的账户。"); return }
                    if accounts.count == 1 { selected.insert(id); reload(); return }
                    push(NativeChoices(model, title: "选择账户", items: accounts.map { ($0.id, $0.account.email) }) { [weak self] key in
                        self?.chosen[id] = key
                        self?.selected.insert(id)
                    })
                }, compact: true, checked: selection.contains(id))
        }
        return apps.isEmpty && controls.isEmpty ? [] : [NativeSection(rows: controls), NativeSection(rows: rows)]
    }

    private func enqueue(_ records: [AppRecord]) {
        run { [self] in
            for record in records {
                guard navigationController?.topViewController === self else { break }
                guard let id = account(for: record), let release = record.release else { continue }
                results[record.id] = "正在请求下载…"
                reload()
                do {
                    let app = try await ApplePackage.Lookup.lookup(bundleID: record.effectiveBundleID, countryCode: release.country.uppercased())
                    guard app.bundleID == record.effectiveBundleID, app.version == release.version,
                          release.storeID == nil || String(app.id) == release.storeID else { throw StoreDownloadError.invalidPackage }
                    let item = try await Downloads.this.startDownload(for: AppStore.AppPackage(software: app), accountID: id)
                    packages.removeAll { $0.package.id == item.package.id }
                    packages.append(item)
                    if item.state.status == .paused || item.state.status == .failed {
                        Downloads.this.performDownloadAction(for: item, action: .resume)
                    }
                    selected.remove(record.id)
                    results[record.id] = nil
                } catch { results[record.id] = error.localizedDescription }
                reload()
            }
        }
    }
    private func install(_ items: [PackageManifest]) {
        installing = true
        run { [self] in
            defer { installing = false }
            for item in items {
                guard navigationController?.topViewController === self, !model.busy else { break }
                let id = item.package.id
                guard candidates.contains(where: { $0.id == id && $0.release?.version == item.package.software.version }) else { continue }
                do {
                    try await model.installPackage(item) { [weak self] stage, _ in self?.results[id] = stage }
                    packages.removeAll { $0.id == item.id }
                    results[id] = "已安装"
                } catch { results[id] = error.localizedDescription }
                reload()
            }
        }
    }
}
