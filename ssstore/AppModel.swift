import Foundation
import Combine
import WidgetKit
import UIKit
import UpdateCore

@MainActor
final class AppModel: ObservableObject {
    @Published var records: [AppRecord] = []
    @Published var busy = false { didSet { if !busy { scheduleLoopbackStop() } } }
    @Published var activity = ""
    @Published private(set) var installationBackgroundNotice: String?
    @Published var isChecking = false
    @Published private(set) var isRefreshingApps = false
    private(set) var refreshCompleted = false
    @Published private(set) var matchProgress: ApplicationMatchProgress?
    @Published var message: String?
    @Published var scannedAt: Date?
    @Published var inventoryOrigin = "尚未读取"
    @Published var hasPairing = false
    @Published var scanWarning = ""
    @Published var queryWarning = ""
    @Published private(set) var ignoredApps: IgnoredApplications
    @Published var inspectionReceipts: [String: InspectionReceipt] = [:]
    @Published var country: String { didSet { UserDefaults.standard.set(country, forKey: "country") } }
    @Published var host: String { didSet { UserDefaults.standard.set(host, forKey: "host") } }
    @Published var port: String { didSet { UserDefaults.standard.set(port, forKey: "port") } }
    @Published private(set) var pairingConnection: PairingConnection {
        didSet { UserDefaults.standard.set(pairingConnection.rawValue, forKey: "pairingConnection") }
    }
    private var checkTask: Task<Bool, Never>?
    private var revealTask: Task<Void, Never>?
    private var revealTaskID: UUID?
    private var pendingInstallRefreshes: [String: InstallRefresh] = [:]
    private var installRefreshTask: Task<Void, Never>?
    private var nextLookupAt = Date.distantPast
    private let storage: URL
    let iconsDirectory: URL
    let pairingURL: URL
    private let inspectionReceiptsURL: URL
    let pairingController = OnDevicePairingController()
    @Published var autoConnect = UserDefaults.standard.bool(forKey: "automaticLoopback") {
        didSet { UserDefaults.standard.set(autoConnect, forKey: "automaticLoopback"); scheduleLoopbackStop() }
    }
    @Published var autoDisconnect = UserDefaults.standard.bool(forKey: "automaticDisconnect") {
        didSet { UserDefaults.standard.set(autoDisconnect, forKey: "automaticDisconnect"); scheduleLoopbackStop() }
    }
    private var automaticStop: Task<Void, Never>?
    let pairingLoopback = PairingLoopbackController()

    init() {
        let prefs = UserDefaults.standard
        let initialCountry = StoreQueryPolicy.initialScope(saved: prefs.string(forKey: "country"),
                                                           migrated: prefs.bool(forKey: "chinaUSFallbackMigration"))
        country = initialCountry
        prefs.set(initialCountry, forKey: "country")
        prefs.set(true, forKey: "chinaUSFallbackMigration")
        pairingConnection = prefs.string(forKey: "pairingConnection").flatMap(PairingConnection.init(rawValue:)) ?? .thirdParty
        host = prefs.string(forKey: "host") ?? PairingLoopback.peerAddress
        // Migrate the removed classic transport without retaining its default port.
        let savedPort = prefs.string(forKey: "pairingMode") == "传统 Lockdown" ? nil : prefs.string(forKey: "port")
        let initialPort = savedPort ?? String(PairingLoopback.port)
        port = initialPort
        prefs.set("Remote Pairing", forKey: "pairingMode")
        prefs.set(initialPort, forKey: "port")
        ignoredApps = prefs.data(forKey: "ignoredApplications")
            .flatMap { try? JSONDecoder().decode(IgnoredApplications.self, from: $0) } ?? IgnoredApplications()
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ssstore", isDirectory: true)
        storage = folder.appendingPathComponent("inventory.json")
        iconsDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ssstore-icons", isDirectory: true)
        pairingURL = folder.appendingPathComponent("device-pairing.plist")
        inspectionReceiptsURL = folder.appendingPathComponent("inspection-receipts.json")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: storage.path) {
                let saved = try JSONDecoder().decode(SavedInventory.self, from: Data(contentsOf: storage))
                ignoredApps.captureMetadata(from: saved.records.map(\.installed))
                records = ignoredApps.visible(saved.records)
                scannedAt = saved.scannedAt
                inventoryOrigin = saved.origin
                updateWidget()
            }
            hasPairing = FileManager.default.fileExists(atPath: pairingURL.path)
            if hasPairing {
                do { _ = try PairingRecord.kind(of: Data(contentsOf: pairingURL)) }
                catch { hasPairing = false; message = error.localizedDescription }
            }
            if let data = try? Data(contentsOf: inspectionReceiptsURL) {
                let saved = (try? JSONDecoder().decode([String: InspectionReceipt].self, from: data)) ?? [:]
                inspectionReceipts = saved.filter { InspectionOperation(rawValue: String($0.key.split(separator: "|", maxSplits: 1).first ?? "")) != nil }
            }
        } catch { message = "读取本地记录失败：\(error.localizedDescription)" }
        if ignoredApps.names.keys.contains(where: { ignoredApps.applications?[$0]?.localIconKey == nil }),
           let data = try? Data(contentsOf: folder.appendingPathComponent("device-inventory.json")),
           let apps = try? InventoryParser.parse(data) {
            ignoredApps.captureMetadata(from: apps)
        }
        saveIgnoredApps()
    }

    var canChangePairingConnection: Bool { !busy && !pairingController.isActive }

    private func scheduleLoopbackStop() {
        automaticStop?.cancel()
        automaticStop = nil
        guard let session = pairingLoopback.automaticConnectionDate,
              autoConnect, autoDisconnect, pairingConnection == .builtIn else { return }
        automaticStop = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            guard let self, canChangePairingConnection,
                  pairingLoopback.automaticConnectionDate == session,
                  autoConnect, autoDisconnect, pairingConnection == .builtIn else { return }
            automaticStop = nil
            do { try await setPairingLoopbackEnabled(false) }
            catch { message = error.localizedDescription }
        }
    }

    func selectPairingConnection(_ connection: PairingConnection) async throws {
        guard canChangePairingConnection, connection != pairingConnection else { return }
        busy = true
        defer { busy = false }
        switch connection {
        case .thirdParty: try await pairingLoopback.disconnect()
        case .builtIn: await pairingLoopback.refreshStatus()
        }
        pairingConnection = connection
    }

    func setPairingLoopbackEnabled(_ enabled: Bool) async throws {
        guard pairingConnection == .builtIn, canChangePairingConnection else { return }
        busy = true
        defer { busy = false }
        if !enabled { try await pairingLoopback.disconnect() }
        else { try await pairingLoopback.connect() }
    }

    private func pairingEndpoint(forVerification: Bool = false) async throws -> (address: String, port: UInt16) {
        if pairingConnection == .builtIn {
            automaticStop?.cancel()
            // Delayed installation checks must not displace a VPN the user switched back to.
            try await pairingLoopback.requireConnection(allowStart: autoConnect && !forVerification)
            return (PairingLoopback.peerAddress, PairingLoopback.port)
        }
        guard let number = UInt16(port), number > 0 else {
            throw NSError(domain: "ssstore.Pairing", code: 1, userInfo: [NSLocalizedDescriptionKey: "端口应在 1 到 65535 之间。"])
        }
        return (host.trimmingCharacters(in: .whitespacesAndNewlines), number)
    }

    // The device bridge blocks its caller. Queue completion after its main-queue
    // progress and inventory callbacks so they cannot overwrite the final state.
    private func runDeviceOperation<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try operation() }
                DispatchQueue.main.async { continuation.resume(with: result) }
            }
        }
    }

    func checkPairing() async throws {
        guard canChangePairingConnection else { throw CocoaError(.userCancelled) }
        busy = true
        defer { busy = false }
        let path = pairingURL.path
        _ = try PairingRecord.kind(of: Data(contentsOf: pairingURL))
        let (address, number) = try await pairingEndpoint()
        let folder = iconsDirectory.path
        let identifier = Bundle.main.bundleIdentifier
        _ = try await runDeviceOperation {
            try DeviceScanner.scan(pairingPath: path, host: address, port: number, bundleID: identifier,
                iconsDirectory: folder, ignoredBundleIDs: [], inventory: { _ in }, progress: { _ in }, warning: { _ in })
        }
    }

    @discardableResult
    func scan() async -> Bool {
        guard !busy else { return false }
        guard hasPairing else { message = "请先创建或导入 Remote Pairing 配对文件。"; return false }
        busy = true
        let trace = OperationTrace("inventory")
        activity = "正在读取应用…"
        defer { busy = false; activity = "" }
        let path = pairingURL.path
        let iconsPath = iconsDirectory.path
        let previousRecords = records
        let ignoredBundleIDs = Array(ignoredApps.bundleIDs)
        scanWarning = ""
        do {
            let (address, number) = try await pairingEndpoint()
            let data = try await runDeviceOperation {
                try DeviceScanner.scan(pairingPath: path, host: address, port: number, bundleID: nil,
                    iconsDirectory: iconsPath, ignoredBundleIDs: ignoredBundleIDs, inventory: { data in
                        DispatchQueue.main.async {
                            do {
                                let apps = try InventoryParser.parse(data)
                                self.merge(apps, origin: "本机读取")
                            }
                            catch { self.message = error.localizedDescription }
                        }
                    }, progress: { text in
                        DispatchQueue.main.async { self.activity = text }
                    }, warning: { text in
                        DispatchQueue.main.async {
                            self.scanWarning += (self.scanWarning.isEmpty ? "" : "\n") + text
                        }
                    })
            }
            // The final inventory includes InstallationProxy's version metadata.
            // Merge it before starting version queries, even if a UI callback is queued.
            let apps = try InventoryParser.parse(data)
            merge(apps, origin: "本机读取", complete: true)
            trace.finish("count=\(apps.count) warnings=\(!scanWarning.isEmpty)")
        } catch { trace.finish("failed", error: error); records = previousRecords; message = error.localizedDescription; return false }
        return true
    }

    /// One action owns the full read-then-lookup lifecycle. A failed device read
    /// never starts a query against an old inventory.
    func refreshApps() async {
        guard !busy, !isRefreshingApps else { return }
        let trace = OperationTrace("refreshApps")
        defer { trace.finish(refreshCompleted ? "completed" : "incomplete") }
        refreshCompleted = false
        isRefreshingApps = true
        stopRevealingMatches()
        matchProgress = ApplicationMatchProgress(scope: country)
        defer { isRefreshingApps = false }
        guard await scan() else { matchProgress = nil; return }
        // System apps are read with the inventory and have no store lookup.
        recordMatches(records.filter { $0.installed.isSystem }, scope: country)
        checkUpdates()
        let finished = await checkTask?.value ?? !records.isEmpty
        // The counters and badges reveal progressively after the last response.
        await revealTask?.value
        guard finished, !Task.isCancelled, let progress = matchProgress,
              progress.scope == country, !progress.hasUnrevealed else { return }
        refreshCompleted = Set(progress.matches.map(\.id)) == Set(records.map(\.id))
    }

    func inspect(_ operation: InspectionOperation, bundleID: String = "", path: String = "/",
                 source: String? = nil, localConfigurationTraits: UITraitCollection? = nil) async throws -> (InspectionResult, URL) {
        func failure(_ text: String) -> NSError { NSError(domain: "ssstore.Inspection", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }
        let traits = operation == .configuration ? localConfigurationTraits : nil
        guard !busy else { throw failure("请等待当前操作完成。") }
        guard traits != nil || hasPairing else { throw failure("请先创建或导入配对文件。") }
        guard !operation.requiresApp || !bundleID.isEmpty else { throw failure("请先选择应用。") }
        let trace = OperationTrace("inspection \(operation.rawValue)")
        busy = true; activity = "正在读取：\(operation.title)…"
        defer { busy = false; activity = "" }
        let pairingPath = pairingURL.path
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ssstore-inspection", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        let key = operation.rawValue + "|" + bundleID + (traits == nil ? "" : "|local")
        do {
            var result: InspectionResult
            if let traits {
                result = InspectionResult(value: localDisplayConfiguration(traits))
            } else {
                let (address, number) = try await pairingEndpoint()
                let data = try await runDeviceOperation {
                    let options: [String: Any] = ["bundleID": bundleID, "path": path, "source": source ?? operation.rawValue]
                    return try DeviceInspector.run(pairingPath: pairingPath, host: address, port: number,
                        operation: operation.rawValue, options: options, outputDirectory: folder.path)
                }
                result = try JSONDecoder().decode(InspectionResult.self, from: data)
            }
            result.capturedAt = ISO8601DateFormatter().string(from: Date())
            result.operation = operation.rawValue
            result.bundleID = bundleID.isEmpty ? nil : bundleID
            result.requestedPath = operation.isBrowser || operation.isFileHelper ? path : nil
            if result.value == .null && result.files.isEmpty && result.entries.isEmpty && result.message == nil {
                result.message = "设备未返回数据。"
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let reportURL = folder.appendingPathComponent("\(operation.rawValue)-report.json")
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(result).write(to: reportURL, options: [.atomic, .completeFileProtection])
            inspectionReceipts[key] = InspectionReceipt(success: true, message: "调用成功", reportPath: reportURL.path)
            saveInspectionReceipts()
            trace.finish("entries=\(result.entries.count) files=\(result.files.count)")
            return (result, reportURL)
        } catch {
            trace.finish("failed", error: error)
            logger.warning("Device inspection failed operation=\(operation.rawValue) bundle=\(bundleID) source=\(source ?? operation.rawValue): \(DiagnosticLog.errorDetails(error))")
            inspectionReceipts[key] = InspectionReceipt(success: false, message: error.localizedDescription)
            saveInspectionReceipts()
            throw error
        }
    }

    private func localDisplayConfiguration(_ traits: UITraitCollection) -> InspectionValue {
        let appearance: String
        switch traits.userInterfaceStyle {
        case .light: appearance = "浅色"
        case .dark: appearance = "深色"
        default: appearance = "未指定"
        }
        let sizeNames: [UIContentSizeCategory: String] = [
            .extraSmall: "特小", .small: "小", .medium: "中", .large: "大（默认）",
            .extraLarge: "特大", .extraExtraLarge: "超大", .extraExtraExtraLarge: "最大",
            .accessibilityMedium: "辅助功能 1 级", .accessibilityLarge: "辅助功能 2 级",
            .accessibilityExtraLarge: "辅助功能 3 级", .accessibilityExtraExtraLarge: "辅助功能 4 级",
            .accessibilityExtraExtraExtraLarge: "辅助功能 5 级",
        ]
        return .object([
            "来源": .string("本机"),
            "当前界面外观": .string(appearance),
            "当前界面文字大小": .string(sizeNames[traits.preferredContentSizeCategory] ?? "未指定"),
            "减弱动态效果": .bool(UIAccessibility.isReduceMotionEnabled),
            "降低透明度": .bool(UIAccessibility.isReduceTransparencyEnabled),
            "增强对比度": .bool(UIAccessibility.isDarkerSystemColorsEnabled),
            "粗体文本": .bool(UIAccessibility.isBoldTextEnabled),
            "灰度显示": .bool(UIAccessibility.isGrayscaleEnabled),
        ])
    }

    private func saveInspectionReceipts() {
        do { try JSONEncoder().encode(inspectionReceipts).write(to: inspectionReceiptsURL, options: [.atomic, .completeFileProtection]) }
        catch { message = "保存接口调用记录失败：\(error.localizedDescription)" }
    }

    func localIconURL(for app: InstalledApp) -> URL? {
        LocalAppIcon.url(for: app, in: iconsDirectory)
    }

    func discardMissingInspectionPaths() {
        let missing = inspectionReceipts.filter { _, receipt in
            receipt.reportPath.map { !FileManager.default.fileExists(atPath: $0) } ?? false
        }
        guard !missing.isEmpty else { return }
        for key in missing.keys { inspectionReceipts[key]?.reportPath = nil }
        saveInspectionReceipts()
    }

    func installPackage(_ package: PackageManifest,
                        progress: @escaping @MainActor (String, Double) -> Void) async throws {
        let app = package.package.software
        try await installFile(package.targetLocation, bundleID: app.bundleID, name: app.name,
                              refresh: InstallRefresh(package: package), progress: progress)
    }

    func installImported(_ file: IPAFile, progress: @escaping @MainActor (String, Double) -> Void) async throws {
        let refresh = InstallRefresh(version: file.version, build: file.build == "—" ? nil : file.build)
        try await installFile(file.url, bundleID: file.bundle, name: file.name, refresh: refresh, progress: progress)
    }

    private func installFile(_ url: URL, bundleID: String, name: String, refresh: InstallRefresh,
                             progress: @escaping @MainActor (String, Double) -> Void) async throws {
        func failure(_ text: String) -> NSError {
            NSError(domain: "ssstore.Installation", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
        }
        guard !busy else { throw failure("请等待当前操作完成。") }
        guard hasPairing else { throw failure("请先在设置中完成配对。") }
        busy = true
        activity = "正在连接设备…"
        installationBackgroundNotice = nil
        let execution = InstallBackgroundExecution()
        let cancellation = InstallationCancellation()
        var succeeded = false
        let idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            execution.finish(success: succeeded)
            installationBackgroundNotice = nil
            UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
            busy = false; activity = ""
            resumeInstallRefreshes()
        }
        let pairingPath = pairingURL.path
        let (address, number) = try await pairingEndpoint()
        let continued = try await execution.beginPairing(id: UUID(), name: name) { [weak self] in
            cancellation.cancel()
            self?.installationBackgroundNotice = "后台任务已停止，正在结束当前操作…"
        }
        if !continued { installationBackgroundNotice = "后台执行时间有限，请保持 App 在前台。" }
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await runDeviceOperation {
                try DeviceInstaller.install(pairingPath: pairingPath, host: address, port: number,
                    packagePath: url.path, bundleID: bundleID, isCancelled: { cancellation.isCancelled }) { stage, fraction in
                        DispatchQueue.main.async {
                            guard !cancellation.isCancelled else { return }
                            self.activity = stage
                            execution.update(completed: Int64(min(1, max(0, fraction)) * 1000), name: name,
                                subtitle: stage + "　\(Int(min(1, max(0, fraction)) * 100))%")
                            progress(stage, fraction)
                        }
                    }
            }
        } onCancel: { cancellation.cancel() }
        succeeded = true
        if await readInstalledApp(bundleID, matching: refresh) {
            pendingInstallRefreshes.removeValue(forKey: bundleID)
        } else {
            pendingInstallRefreshes[bundleID] = refresh
        }
    }

    func verifyCompatibleInstall(_ package: PackageManifest, build: String) {
        guard hasPairing else { return }
        pendingInstallRefreshes[package.package.software.bundleID] = InstallRefresh(package: package, build: build)
        resumeInstallRefreshes()
    }

    func resumeInstallRefreshes() {
        guard installRefreshTask == nil, !pendingInstallRefreshes.isEmpty else { return }
        installRefreshTask = Task {
            defer { installRefreshTask = nil }
            for delay in [0, 2, 4, 8, 12, 16] {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard UIApplication.shared.applicationState == .active, hasPairing else { return }
                pendingInstallRefreshes = pendingInstallRefreshes.filter { $0.value.expiration > Date() }
                guard !pendingInstallRefreshes.isEmpty else { return }
                guard !busy else { continue }
                for (bundleID, refresh) in pendingInstallRefreshes {
                    guard !busy, UIApplication.shared.applicationState == .active else { break }
                    busy = true
                    let updated = await readInstalledApp(bundleID, matching: refresh, delayed: true)
                    busy = false
                    if updated, pendingInstallRefreshes[bundleID]?.id == refresh.id {
                        pendingInstallRefreshes.removeValue(forKey: bundleID)
                    }
                }
            }
        }
    }

    private func readInstalledApp(_ bundleID: String, matching refresh: InstallRefresh, delayed: Bool = false) async -> Bool {
        let path = pairingURL.path
        let iconsPath = iconsDirectory.path
        do {
            let (address, number) = try await pairingEndpoint(forVerification: delayed)
            let data = try await runDeviceOperation {
                try DeviceScanner.scan(pairingPath: path, host: address, port: number, bundleID: bundleID,
                    iconsDirectory: iconsPath, ignoredBundleIDs: [], inventory: { _ in },
                    progress: { _ in }, warning: { _ in })
            }
            guard var app = try InventoryParser.parse(data).first(where: { $0.id == bundleID }),
                  app.version == refresh.version, refresh.build == nil || app.build == refresh.build else { return false }
            if let build = app.build, refresh.metadataBuild == build {
                app.externalVersionID = app.externalVersionID ?? refresh.externalVersionID
                app.storeID = app.storeID ?? refresh.storeID
            }
            if ignoredApps.bundleIDs.contains(app.id) {
                ignoredApps.captureMetadata(from: [app])
                saveIgnoredApps()
                return true
            }
            let index = records.firstIndex(where: { $0.id == app.id })
            var record = index.map { records[$0] } ?? AppRecord(installed: app)
            if localIconURL(for: app) == nil { app.localIconKey = record.installed.localIconKey }
            record.installed = app
            if let index { records[index] = record }
            else {
                records = (records + [record]).sorted { $0.installed.name.localizedStandardCompare($1.installed.name) == .orderedAscending }
            }
            recordMatches([record], scope: country)
            persist()
            return true
        } catch {
            logger.debug("Post-install refresh failed for \(bundleID): \(StoreDiagnostics.errorSummary(error))")
            return false
        }
    }

    func importPairing(from url: URL) {
        guard !busy else { return }
        do {
            let data = try readSelectedFile(url)
            _ = try savePairing(data)
        } catch { message = "导入配对失败：\(error.localizedDescription)" }
    }

    func createPairingOnDevice() {
        guard !busy else { return }
        guard #available(iOS 27.0, *) else {
            message = "创建配对需要 iOS 27 或更高版本，请导入配对文件。"
            return
        }
        busy = true
        activity = "正在配对，请在配对页面完成操作…"
        pairingController.start { [weak self] result in
            guard let self else { return }
            defer { busy = false; activity = "" }
            if case .success(let data) = result {
                do {
                    _ = try savePairing(data)
                    pairingController.reportSaveResult(nil)
                } catch { pairingController.reportSaveResult(error) }
            }
        }
    }

    private func savePairing(_ data: Data) throws -> PairingRecordKind {
        let kind = try PairingRecord.kind(of: data)
        try data.write(to: pairingURL, options: [.atomic, .completeFileProtection])
        var protectedURL = pairingURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try protectedURL.setResourceValues(values)
        hasPairing = true
        return kind
    }

    func pairingDataForExport() throws -> Data {
        let data = try Data(contentsOf: pairingURL)
        _ = try PairingRecord.kind(of: data)
        return data
    }

    func removePairing() {
        guard !busy else { return }
        do {
            if FileManager.default.fileExists(atPath: pairingURL.path) { try FileManager.default.removeItem(at: pairingURL) }
            hasPairing = false
        } catch { message = error.localizedDescription }
    }

    private func readSelectedFile(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try Data(contentsOf: url)
    }

    private func merge(_ apps: [InstalledApp], origin: String, complete: Bool = false) {
        let previousIgnored = ignoredApps
        if complete { ignoredApps.reconcileInstalledApps(apps) }
        else { ignoredApps.captureMetadata(from: apps) }
        if ignoredApps != previousIgnored { saveIgnoredApps() }
        let previous = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        records = ignoredApps.visible(apps.map { app in
            var record = previous[app.id] ?? AppRecord(installed: app)
            record.installed = app
            return record
        })
        guard complete else { return }
        scannedAt = Date()
        inventoryOrigin = origin
        persist()
    }

    func ignoreApp(_ id: String) {
        guard !busy, let record = records.first(where: { $0.id == id }) else { return }
        ignoredApps.ignore(record.installed, iconURL: record.release?.iconURL)
        saveIgnoredApps()
        records = ignoredApps.visible(records)
        queryWarning = ""
        persist()
    }

    func restoreApp(_ id: String) {
        guard !busy, ignoredApps.visibleBundleIDs.contains(id) else { return }
        let record = AppRecord(installed: ignoredApps.application(for: id))
        ignoredApps.restore(id)
        saveIgnoredApps()
        records = (records + [record]).sorted { $0.installed.name.localizedStandardCompare($1.installed.name) == .orderedAscending }
        recordMatches([record], scope: country)
        persist()
    }

    private func saveIgnoredApps() {
        do { UserDefaults.standard.set(try JSONEncoder().encode(ignoredApps), forKey: "ignoredApplications") }
        catch { message = "保存忽略名单失败：\(error.localizedDescription)" }
    }

    private func checkUpdates() {
        guard !busy else { return }
        let pending = records.filter { !$0.installed.isSystem }
        guard !pending.isEmpty else {
            if records.isEmpty { message = "请先读取应用。" }
            return
        }
        let ids = Set(pending.map(\.id))
        let region = country
        let batches = AppleLookup.batches(bundleIDs: pending.map(\.effectiveBundleID))
        var knownStoreIDs: [String: String] = [:]
        for record in pending {
            if let storeID = record.release?.storeID ?? (record.lookupBundleID == nil ? record.installed.storeID : nil) {
                knownStoreIDs[record.effectiveBundleID] = storeID
            }
        }
        busy = true
        isChecking = true
        queryWarning = ""
        checkTask = Task {
            var warning: String?
            var succeeded = true
            defer {
                queryWarning = warning ?? ""
                busy = false; isChecking = false; activity = ""; checkTask = nil; persist()
            }
            for bundles in batches {
                if Task.isCancelled { return false }
                // Throttle batches rather than sleeping once per app.
                let wait = nextLookupAt.timeIntervalSinceNow
                if wait > 0 { do { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) } catch { return false } }
                if Task.isCancelled { return false }
                nextLookupAt = Date().addingTimeInterval(3.2)
                let bundleIDs = Set(bundles)
                do {
                    let batch = try await AppleLookup.fetchForScope(bundleIDs: bundles, scope: region, knownStoreIDs: knownStoreIDs)
                    if Task.isCancelled { return false }
                    if !batch.errors.isEmpty { succeeded = false }
                    warning = batch.catalogWarning ?? warning
                    applyLookup(ids: ids, bundles: bundleIDs, scope: region) { record in
                        let key = record.effectiveBundleID
                        if let release = batch.releases[key] {
                            record.release = release
                            record.error = nil
                        } else {
                            // Keep the previous release visible when lookup fails.
                            record.error = batch.errors[key] ?? StoreQueryPolicy.notFoundMessage(scope: region)
                        }
                    }
                    persist()
                    if batch.stopAfterBatch {
                        message = "美国商店请求受限，已停止查询并保留中国大陆结果。请稍后重试。"
                        return false
                    }
                } catch is CancellationError { return false }
                catch {
                    if Task.isCancelled { return false }
                    succeeded = false
                    applyLookup(ids: ids, bundles: bundleIDs, scope: region) { $0.error = error.localizedDescription }
                    // A rate-limit response should end the batch instead of hammering the service.
                    if case LookupError.http(429) = error {
                        message = "Apple 请求受限，已停止查询并保留结果。请稍后重试。"
                        return false
                    }
                }
            }
            return succeeded && !Task.isCancelled
        }
    }

    private func applyLookup(ids: Set<String>, bundles: Set<String>, scope: String, update: (inout AppRecord) -> Void) {
        var updated = records
        var matched: [AppRecord] = []
        for index in updated.indices where ids.contains(updated[index].id) && bundles.contains(updated[index].effectiveBundleID) {
            update(&updated[index])
            updated[index].checkedAt = Date()
            matched.append(updated[index])
        }
        records = updated
        recordMatches(matched, scope: scope)
    }

    private func recordMatches(_ records: [AppRecord], scope: String) {
        guard var progress = matchProgress, progress.scope == scope else { return }
        for record in records { progress.complete(record) }
        matchProgress = progress
        revealMatches()
    }

    private func stopRevealingMatches() {
        revealTask?.cancel()
        revealTask = nil
        revealTaskID = nil
    }

    private func revealMatches() {
        guard revealTask == nil, let progress = matchProgress, progress.hasUnrevealed else { return }
        let session = progress.id
        let taskID = UUID()
        revealTaskID = taskID
        revealTask = Task {
            defer {
                if revealTaskID == taskID { revealTask = nil; revealTaskID = nil }
            }
            while !Task.isCancelled {
                guard let progress = matchProgress, progress.id == session, progress.hasUnrevealed else { return }
                do { try await Task.sleep(for: .milliseconds(24)) } catch { return }
                guard !Task.isCancelled, revealTaskID == taskID,
                      var next = matchProgress, next.id == session else { return }
                next.revealNext(hidingSystemApps: !UserDefaults.standard.bool(forKey: "includeSystemApps"))
                // One transaction publishes one prefix: application count, update
                // count, pending count, failures, and row badges change together.
                matchProgress = next
            }
        }
    }

    func cancelCheck() {
        checkTask?.cancel()
    }

    private func updateWidget() {
        if let url = WidgetCounts.location {
            let count = records.filter { !$0.installed.isSystem && ApplicationMatch(record: $0, scope: country).outcome == .update }.count
            if (try? String(contentsOf: url, encoding: .utf8)) != String(count) {
                try? String(count).write(to: url, atomically: true, encoding: .utf8)
                WidgetCenter.shared.reloadTimelines(ofKind: "StoreOverview")
            }
        }
    }

    private func persist() {
        updateWidget()
        do {
            let saved = SavedInventory(records: records, scannedAt: scannedAt, origin: inventoryOrigin)
            try JSONEncoder().encode(saved).write(to: storage, options: [.atomic, .completeFileProtection])
        } catch { message = "保存记录失败：\(error.localizedDescription)" }
    }
}

private struct SavedInventory: Codable {
    var records: [AppRecord]
    var scannedAt: Date?
    var origin: String
}

private struct InstallRefresh {
    let id = UUID()
    let version: String
    let build: String?
    var metadataBuild: String?
    var externalVersionID: String?
    var storeID: String?
    let expiration = Date().addingTimeInterval(300)

    init(version: String, build: String?) {
        self.version = version
        self.build = build
    }

    init(package: PackageManifest, build: String? = nil) {
        let app = package.package.software
        version = app.version
        self.build = build
        if let store = (try? PropertyListSerialization.propertyList(from: package.iTunesMetadata, format: nil)) as? [String: Any],
           store["softwareVersionBundleId"] as? String == app.bundleID,
           store["bundleShortVersionString"] as? String == app.version {
            metadataBuild = store["bundleVersion"] as? String
            externalVersionID = store["softwareVersionExternalIdentifier"].map { StoreProtocol.string($0) }
            storeID = store["itemId"].map { StoreProtocol.string($0) }
        }
    }
}

private final class InstallationCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}


