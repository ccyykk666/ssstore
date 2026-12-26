//
//  AppPackageArchive.swift
//  Asspp
//
//  Created by luca on 15.09.2025.
//

import ApplePackage
import Foundation
import OrderedCollections

@MainActor
@Observable
class AppPackageArchive {
    @ObservationIgnored let accountIdentifier: String?
    @ObservationIgnored let region: String
    var package: AppStore.AppPackage
    typealias VersionIdentifier = String

    @ObservationIgnored private var _versionIdentifiers: Persist<[VersionIdentifier]>
    @ObservationIgnored private var _versionItems: Persist<OrderedDictionary<VersionIdentifier, StoreHistorySupport.Metadata>>
    @ObservationIgnored private var indexFetchedAt: Persist<TimeInterval>
    @ObservationIgnored private var catalogFetchedAt: Persist<TimeInterval>

    var versionIdentifiers: [VersionIdentifier] {
        get { access(keyPath: \.versionIdentifiers); return _versionIdentifiers.wrappedValue }
        set { withMutation(keyPath: \.versionIdentifiers) { _versionIdentifiers.wrappedValue = newValue } }
    }
    var versionItems: OrderedDictionary<VersionIdentifier, StoreHistorySupport.Metadata> {
        get { access(keyPath: \.versionItems); return _versionItems.wrappedValue }
        set { withMutation(keyPath: \.versionItems) { _versionItems.wrappedValue = newValue } }
    }

    var isVersionItemsFullyLoaded: Bool {
        StoreHistorySupport.missingIdentifiers(versionIdentifiers, loaded: Set(versionItems.keys)).isEmpty
    }
    var error: String?
    var shouldDismiss = false
    var isLoadingIndex = false
    var isLoadingEarlierVersions = false
    var canLoadEarlierVersions = true
    var loadingIDs: Set<String> = []
    var metadataErrors: [String: String] = [:]
    private var webHistory: [String: StoreHistorySupport.Metadata]?
    var loading: Bool { isLoadingIndex || !loadingIDs.isEmpty }

    @ObservationIgnored private var indexTask: Task<Void, Never>?
    @ObservationIgnored private var metadataTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var queued: [String] = []
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var requestsPaused = false

    init(accountID: String?, region: String, package: AppStore.AppPackage) {
        accountIdentifier = accountID
        self.region = region
        self.package = package
        let key = [package.id, package.software.bundleID.lowercased(), region, (package.entityType ?? .iPhone).rawValue]
            .joined().lowercased()
        let cache = StoreHistoryCacheStorage()
        _versionItems = Persist(key: "\(key).versions", defaultValue: [:], engine: cache)
        _versionIdentifiers = Persist(key: "\(key).versionNumbers", defaultValue: [], engine: cache)
        indexFetchedAt = Persist(key: "\(key).versionIndexFetchedAt", defaultValue: 0, engine: cache)
        catalogFetchedAt = Persist(key: "\(key).catalogHistoryFetchedAt", defaultValue: 0, engine: cache)
    }

    func package(for externalVersion: String) -> AppStore.AppPackage? {
        guard let metadata = versionItems[externalVersion] else { return nil }
        var pkg = package
        pkg.software.version = metadata.displayVersion
        if let artwork = metadata.artworkURL { pkg.software.artworkUrl = artwork.absoluteString }
        pkg.externalVersionID = externalVersion
        return pkg
    }

    var historyMetadata: OrderedDictionary<VersionIdentifier, StoreHistorySupport.Metadata> {
        let items = versionItems
        guard let webHistory, !webHistory.isEmpty else { return items }
        let counts = Dictionary(grouping: items.values, by: \.displayVersion).mapValues(\.count)
        return items.mapValues { entry in
            let version = entry.displayVersion
            guard counts[version] == 1 else { return entry }
            return entry.fillingMissingFields(from: webHistory[version])
        }
    }

    var publicVersions: [StoreHistorySupport.Metadata] {
        guard versionIdentifiers.isEmpty, let webHistory else { return [] }
        return webHistory.values.sorted { first, second in
            let firstDate = first.releaseDate ?? .distantPast
            let secondDate = second.releaseDate ?? .distantPast
            if firstDate != secondDate { return firstDate > secondDate }
            return first.displayVersion.compare(second.displayVersion, options: .numeric) == .orderedDescending
        }
    }

    private var fullIndexIsFresh: Bool {
        indexFetchedAt.wrappedValue > 0 &&
        (0..<900).contains(Date().timeIntervalSince1970 - indexFetchedAt.wrappedValue)
    }

    func loadHistory(force: Bool = false) {
        guard !isLoadingIndex else { return }
        started = true
        canLoadEarlierVersions = !fullIndexIsFresh
        if !force, !versionIdentifiers.isEmpty,
           webHistory != nil || versionIdentifiers.prefix(25).allSatisfy({
               versionItems[$0]?.releaseDate != nil && versionItems[$0]?.releaseNotes != nil
           }),
           (0..<900).contains(Date().timeIntervalSince1970 - catalogFetchedAt.wrappedValue) {
            requestsPaused = false
            return
        }
        cancelHistoryLoading()
        started = true
        requestsPaused = false
        error = nil
        shouldDismiss = false
        isLoadingIndex = true
        let session = generation
        let requestedPackage = package
        let requestedRegion = region
        let platform = package.entityType == .appleTV ? "appletv" : (package.entityType == .iPad ? "ipad" : "iphone")
        indexTask = Task {
            defer { finishIndex(session: session) }
            do {
                let index = try await StoreCatalogHistoryService.history(appID: requestedPackage.software.id,
                    bundleID: requestedPackage.software.bundleID, region: requestedRegion, platform: platform) {
                        logger.info("\($0)")
                    }
                try Task.checkCancellation()
                guard generation == session else { return }
                var retained = versionItems
                for (key, value) in index.metadata {
                    retained[key] = value.fillingMissingFields(from: retained[key])
                    metadataErrors.removeValue(forKey: key)
                }
                versionItems = retained
                // Apple's public endpoint returns newest-first, with exact
                // external IDs. Preserve older cached IDs after these rows.
                versionIdentifiers = StoreHistorySupport.uniqueIdentifiers(index.identifiers + versionIdentifiers)
                queued.removeAll { retained[$0] != nil }
                catalogFetchedAt.wrappedValue = Date().timeIntervalSince1970
                canLoadEarlierVersions = !fullIndexIsFresh
                // Do not start authenticated requests just to display recent
                // versions. Older versions are requested only on demand.
                if index.identifiers.contains(where: { retained[$0]?.releaseDate == nil || retained[$0]?.releaseNotes == nil }) {
                    await loadPageHistory(appID: requestedPackage.software.id, bundleID: requestedPackage.software.bundleID,
                                          region: requestedRegion, platform: platform, session: session)
                }
            } catch {
                guard generation == session, !Task.isCancelled else { return }
                logger.info("Store history catalog unavailable: app=\(requestedPackage.software.id) region=\(requestedRegion) platform=\(platform) \(StoreDiagnostics.errorSummary(error)); trying Apple page and account history")
                async let publicHistory: Void = loadPageHistory(appID: requestedPackage.software.id, bundleID: requestedPackage.software.bundleID,
                                                                region: requestedRegion, platform: platform, session: session)
                do { try await fetchFullIndex(session: session) }
                catch { handleIndexError(error, session: session) }
                await publicHistory
            }
        }
    }

    private func loadPageHistory(appID: Int64, bundleID: String, region: String, platform: String, session: UUID) async {
        do {
            let history = try await StoreCatalogHistoryService.pageHistory(appID: appID, bundleID: bundleID, region: region, platform: platform)
            guard generation == session, !Task.isCancelled else { return }
            webHistory = history
            logger.info("Store history page: app=\(appID) region=\(region) versions=\(history.count)")
        } catch {
            guard generation == session, !Task.isCancelled else { return }
            logger.info("Store history page unavailable: app=\(appID) region=\(region) \(StoreDiagnostics.errorSummary(error))")
        }
    }

    func loadEarlierVersions() {
        guard !isLoadingIndex else { return }
        if fullIndexIsFresh { canLoadEarlierVersions = false; populateNextVersionItems(); return }
        cancelHistoryLoading()
        started = true
        requestsPaused = false
        error = nil
        shouldDismiss = false
        isLoadingIndex = true
        isLoadingEarlierVersions = true
        let session = generation
        indexTask = Task {
            defer { finishIndex(session: session) }
            do { try await fetchFullIndex(session: session) }
            catch { handleIndexError(error, session: session) }
        }
    }

    private func finishIndex(session: UUID) {
        guard generation == session else { return }
        isLoadingIndex = false
        isLoadingEarlierVersions = false
        indexTask = nil
        startPendingMetadata()
    }

    private func handleIndexError(_ error: Error, session: UUID) {
        guard generation == session, !Task.isCancelled, !(error is CancellationError) else { return }
        requestsPaused = true
        queued = []
        if case ApplePackageError.licenseRequired = error { shouldDismiss = true }
        self.error = Self.historyErrorMessage(error)
    }

    private func fetchFullIndex(session: UUID) async throws {
        guard let accountIdentifier else { throw AppStore.AuthenticationError.accountNotFound }
        isLoadingEarlierVersions = true
        let requestedPackage = package
        let index = try await AppStore.this.withAccount(id: accountIdentifier) { account in
            try await StoreDownloadService.versionIndex(account: &account.account, package: requestedPackage)
        }
        try Task.checkCancellation()
        guard generation == session else { return }
        let complete = StoreHistorySupport.uniqueIdentifiers(Array(index.identifiers.reversed()))
        let valid = Set(complete)
        var retained = versionItems
        for key in Array(retained.keys) where !valid.contains(key) { retained.removeValue(forKey: key) }
        for (key, value) in index.metadata where valid.contains(key) {
            retained[key] = retained[key]?.fillingMissingFields(from: value) ?? value
        }
        let recent = versionIdentifiers.filter { valid.contains($0) && retained[$0]?.releaseDate != nil }
        versionItems = retained
        versionIdentifiers = StoreHistorySupport.uniqueIdentifiers(recent + complete)
        queued.removeAll { !valid.contains($0) }
        indexFetchedAt.wrappedValue = Date().timeIntervalSince1970
        canLoadEarlierVersions = false
        metadataErrors = [:]
        populateNextVersionItems()
    }

    func populateNextVersionItems(count: Int = 8) {
        guard started, !requestsPaused else { return }
        let allMissing = StoreHistorySupport.missingIdentifiers(versionIdentifiers, loaded: Set(versionItems.keys))
        if allMissing.isEmpty, canLoadEarlierVersions, !isLoadingIndex { loadEarlierVersions(); return }
        let missing = allMissing.filter { metadataErrors[$0] == nil && !loadingIDs.contains($0) && !queued.contains($0) }
        enqueue(Array(missing.prefix(count)))
    }

    func populateVersionItem(for versionID: String, retry: Bool = false) {
        guard started, versionIdentifiers.contains(versionID), versionItems[versionID] == nil else { return }
        if retry {
            metadataErrors.removeValue(forKey: versionID)
            queued.removeAll { $0 == versionID }
            requestsPaused = false
        }
        guard metadataErrors[versionID] == nil, !requestsPaused else { return }
        enqueue([versionID], priority: retry)
    }

    private func enqueue(_ identifiers: [String], priority: Bool = false) {
        let added = identifiers.filter { versionItems[$0] == nil && !loadingIDs.contains($0) && !queued.contains($0) }
        if priority { queued.insert(contentsOf: added, at: 0) } else { queued.append(contentsOf: added) }
        startPendingMetadata()
    }

    private func startPendingMetadata() {
        guard let accountIdentifier, !requestsPaused, !isLoadingIndex else { return }
        while metadataTasks.count < 2, !queued.isEmpty {
            let version = queued.removeFirst()
            guard versionItems[version] == nil else { continue }
            let requestedPackage = package
            let session = generation
            loadingIDs.insert(version)
            metadataTasks[version] = Task {
                defer {
                    if generation == session {
                        metadataTasks.removeValue(forKey: version)
                        loadingIDs.remove(version)
                        startPendingMetadata()
                    }
                }
                do {
                    let metadata = try await AppStore.this.historyMetadata(accountID: accountIdentifier,
                        package: requestedPackage, versionID: version)
                    try Task.checkCancellation()
                    guard generation == session else { return }
                    versionItems[version] = metadata
                    metadataErrors.removeValue(forKey: version)
                } catch is CancellationError {
                } catch {
                    guard generation == session, !Task.isCancelled else { return }
                    let description = Self.historyErrorMessage(error)
                    metadataErrors[version] = description
                    if Self.shouldPause(error) {
                        requestsPaused = true
                        queued = []
                        self.error = description
                    }
                }
            }
        }
    }

    private static func historyErrorMessage(_ error: Error) -> String {
        if case ApplePackageError.licenseRequired = error {
            return "Apple 要求当前账户先获取此应用。请在对应地区的 App Store 获取后，再试着加载更早版本。"
        }
        return error.localizedDescription
    }

    private static func shouldPause(_ error: Error) -> Bool {
        if case ApplePackageError.licenseRequired = error { return true }
        guard let error = error as? StoreDownloadError else { return false }
        switch error {
        case let .response(status), let .emptyResponse(status), let .serviceResponse(status, _, _):
            return [401, 403, 429].contains(status)
        case .rejected, .actionRequired: return true
        default: return false
        }
    }

    func cancelHistoryLoading() {
        generation = UUID()
        started = false
        indexTask?.cancel()
        indexTask = nil
        for task in metadataTasks.values { task.cancel() }
        metadataTasks = [:]
        loadingIDs = []
        queued = []
        isLoadingIndex = false
        isLoadingEarlierVersions = false
    }
}

extension AppPackageArchive {
    var version: String { package.software.version }
    var releaseDate: Date? { package.releaseDate }
    var releaseNotes: String? { package.software.releaseNotes }
    var formattedPrice: String? { package.software.formattedPrice }
    var price: Double? { package.software.price }
    var downloadOutput: DownloadOutput? {
        get { package.downloadOutput }
        set { package.downloadOutput = newValue }
    }
}
