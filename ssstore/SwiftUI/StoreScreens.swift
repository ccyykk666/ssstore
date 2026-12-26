import UIKit
import Combine
import Observation
import ApplePackage
import UpdateCore
import QuickLook
import UniformTypeIdentifiers
import ZIPFoundation

@MainActor
final class NativeProduct: NativePage {
    private var prewarm: Task<Void, Never>?
    let package: AppStore.AppPackage
    let region: String
    var accountID: String?
    init(_ model: AppModel, package: AppStore.AppPackage, region: String) {
        self.package = package; self.region = region
        accountID = AppStore.this.eligibleAccounts(for: region).first?.id
        super.init(model, title: package.software.name)
    }
    override func appeared() {
        prewarm = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            guard let self, let id = self.accountID,
                  let account = AppStore.this.accounts.first(where: { $0.id == id }) else { return }
            let guid = ApplePackage.Configuration.deviceIdentifier
            if await KBSyncStore.shared.cached(guid: guid, dsid: account.account.directoryServicesIdentifier) == nil {
                _ = try? await KBSyncStore.shared.generate(guid: guid, dsid: account.account.directoryServicesIdentifier)
            }
        }
    }
    override func disappeared() {
        prewarm?.cancel(); prewarm = nil
    }
    override func rows() -> [NativeSection] {
        let accounts = AppStore.this.eligibleAccounts(for: region)
        if !accounts.contains(where: { $0.id == accountID }) { accountID = accounts.first?.id }
        let app = package.software
        let descriptionRow = NativeRow(title: app.description, isDescription: true)
        var header = [NativeRow(title: app.name, detail: app.sellerName, icon: URL(string: app.artworkUrl), badge: app.formattedPrice ?? "—", productHeader: true), descriptionRow]
        header.append(link("版本 \(app.version)") { [weak self] in guard let self else { return }; push(NativeHistory(model, archive: AppPackageArchive(accountID: accountID, region: region, package: package))) })
        header.append(working ? NativeRow(title: "正在请求下载…") : link("下载") { [weak self] in self?.download() })
        let releaseNotes: NativeRow?
        if let notes = app.releaseNotes, !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            releaseNotes = NativeRow(title: notes)
        } else {
            releaseNotes = nil
        }
        var sections = Self.productSections(header: header, notes: releaseNotes, app: app)
        if accounts.count > 1 {
            sections.append(NativeSection(rows: [NativeRow(title: "下载账户", detail: accountID ?? "", action: { [weak self] in
                guard let self else { return }
                push(NativeChoices(model, title: "下载账户", items: accounts.map { ($0.id, $0.account.email) }) { [weak self] id in self?.accountID = id })
            })]))
        }
        if accountID == nil { sections.append(NativeSection(rows: [NativeRow(title: "请添加此地区的账户。", color: .systemOrange)])) }
        return sections
    }

    static func productSections(header: [NativeRow], notes: NativeRow?, app: ApplePackage.Software?) -> [NativeSection] {
        let fields: [(String, String?)] = [
            ("Bundle ID", app?.bundleID), ("开发者", app?.sellerName), ("类别", app?.primaryGenreName),
            ("兼容性", app.map { $0.minimumOsVersion + "+" }),
        ]
        var details = fields.map { title, detail in
            detail.map { NativeRow(title: title, detail: $0) } ?? .placeholder(.detail)
        }
        if let size = app?.fileSizeBytes.flatMap(Int64.init) {
            details.append(NativeRow(title: "大小", detail: ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))
        }
        var sections = [NativeSection(rows: header)]
        if let notes { sections.append(NativeSection(title: "新功能", rows: [notes])) }
        sections.append(NativeSection(title: "详情", rows: details))
        return sections
    }

    func download() {
        guard let accountID else { alert("请先添加此地区账户。"); return }
        run { [self] in
            let request = try await Downloads.this.startDownload(for: package, accountID: accountID)
            push(NativePackage(model, package: request))
        }
    }
}

@MainActor
final class NativeHistory: NativePage {
    private static let dateFormatters: [DateFormatter] = ["MM/dd", "yyyy/MM/dd"].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = format
        return formatter
    }
    let archive: AppPackageArchive
    private static func dateBadge(for date: Date?) -> String? {
        guard let date else { return nil }
        let thisYear = Calendar(identifier: .gregorian).isDate(date, equalTo: Date(), toGranularity: .year)
        return dateFormatters[thisYear ? 0 : 1].string(from: date)
    }
    init(_ model: AppModel, archive: AppPackageArchive) { self.archive = archive; super.init(model, title: "版本历史") }
    override func appeared() {
        archive.loadHistory()
        reload()
    }
    override func disappeared() {
        if !(route?.top is NativeHistoryVersion) { archive.cancelHistoryLoading() }
    }
    override func rows() -> [NativeSection] {
        trailing = [PageTool("更多", "ellipsis", menu: [
            PageAction("加载更多", "list.bullet.below.rectangle") { [weak self] in self?.archive.populateNextVersionItems() },
            PageAction("刷新", "arrow.clockwise") { [weak self] in self?.archive.loadHistory(force: true) }
        ])]
        var rows: [NativeRow] = []
        if let error = archive.error { rows.append(NativeRow(title: error, color: .systemOrange)) }
        let metadata = archive.historyMetadata
        let icons = archive.localVersionIcons(model)
        for key in archive.versionIdentifiers {
            if let package = archive.package(for: key) {
                rows.append(NativeRow(title: package.software.version, color: .systemBlue, action: { [weak self] in
                    guard let self else { return }
                    push(NativeHistoryVersion(model, archive: archive, package: package, versionID: key))
                }, badge: Self.dateBadge(for: metadata[key]?.releaseDate)))
            } else if archive.loadingIDs.contains(key) {
                rows.append(.placeholder(.detail, label: "正在加载版本信息"))
            } else {
                rows.append(NativeRow(title: key, detail: archive.metadataErrors[key] ?? "点按加载", action: { [weak self] in self?.archive.populateVersionItem(for: key, retry: true) }))
            }
            rows[rows.count - 1].icon = icons[key] ?? metadata[key]?.artworkURL
            rows[rows.count - 1].displayKey = key
            rows[rows.count - 1].onDisplay = { [weak self] in self?.archive.populateVersionItem(for: key) }
        }
        rows += archive.publicVersions.map { entry in
            NativeRow(title: entry.displayVersion, color: .systemBlue, action: { [weak self] in
                guard let self else { return }
                push(NativeText(model, title: "版本 \(entry.displayVersion)", text: entry.releaseNotes ?? "暂无更新日志"))
            }, badge: Self.dateBadge(for: entry.releaseDate))
        }
        if archive.isLoadingIndex { return [.loading(.line, label: "正在加载历史版本", after: rows)] }
        if archive.canLoadEarlierVersions { rows.append(link("加载更早版本") { [weak self] in self?.archive.loadEarlierVersions() }) }
        return [NativeSection(rows: rows)]
    }
}

@MainActor
private final class NativeHistoryVersion: NativePage {
    private let archive: AppPackageArchive
    private let package: AppStore.AppPackage
    private let versionID: String

    init(_ model: AppModel, archive: AppPackageArchive, package: AppStore.AppPackage, versionID: String) {
        self.archive = archive
        self.package = package
        self.versionID = versionID
        super.init(model, title: "版本 \(package.software.version)")
    }

    override func appeared() {
        if archive.historyMetadata[versionID]?.releaseNotes == nil { archive.loadHistory() }
    }

    override func disappeared() {
        if !(route?.top is NativeHistory) { archive.cancelHistoryLoading() }
    }

    override func rows() -> [NativeSection] {
        let notes: NativeSection
        if let text = archive.historyMetadata[versionID]?.releaseNotes {
            notes = NativeSection(title: "新功能", rows: [NativeRow(title: text)])
        } else if archive.isLoadingIndex {
            notes = NativeSection(title: "新功能", rows: [.placeholder(.paragraph, label: "正在加载更新日志")])
        } else {
            notes = NativeSection(title: "新功能", rows: [NativeRow(title: "暂无更新日志")])
        }
        let local = model.records.first { $0.id == package.id }?.installed
        let icon = archive.localVersionIcons(model)[versionID] ?? archive.historyMetadata[versionID]?.artworkURL
        var comparison = [NativeRow(title: "所选版本", detail: package.software.version, icon: icon)]
        if let version = local?.version { comparison.insert(NativeRow(title: "本机版本", detail: version), at: 0) }
        comparison.append(NativeRow(title: "商店版本", detail: archive.package.software.version))
        if let date = archive.historyMetadata[versionID]?.releaseDate {
            comparison.append(NativeRow(title: "发布时间", detail: date.formatted(date: .long, time: .omitted)))
        }
        return [
            NativeSection(rows: comparison),
            notes,
            NativeSection(rows: [working ? NativeRow(title: "正在请求下载…") : link("下载") { [weak self] in self?.download() }]),
        ]
    }

    private func download() {
        guard let accountID = archive.accountIdentifier else { alert("请先选择账户。"); return }
        confirm("下载 \(package.software.version)？") { [weak self] in
            self?.run { [weak self] in
                guard let self else { return }
                archive.cancelHistoryLoading()
                let request = try await Downloads.this.startDownload(for: package, accountID: accountID)
                if isCurrent { push(NativePackage(model, package: request)) }
            }
        }
    }
}

@MainActor
final class NativeAccounts: NativePage {
    init(_ model: AppModel) { super.init(model, title: "账户") }
    override func prepare() {
        trailing = [PageTool("添加账户", "plus") { [weak self] in
            guard let self else { return }
            sheet(NativeAddAccount(model))
        }]
    }
    override func rows() -> [NativeSection] {
        [NativeSection(title: "Apple ID", rows: AppStore.this.accounts.map { account in NativeRow(title: account.account.email, detail: ApplePackage.Configuration.countryCode(for: StoreProtocol.storefrontIdentifier(account.account.store)) ?? account.account.store, action: { [weak self] in guard let self else { return }; push(NativeAccountDetail(model, id: account.id)) }) })]
    }
}

@MainActor
final class NativeAccountDetail: NativePage {
    let id: String
    private var rotationStatus = "轮换密码令牌"
    init(_ model: AppModel, id: String) { self.id = id; super.init(model, title: "账户详情") }
    override func rows() -> [NativeSection] {
        guard let user = AppStore.this.accounts.first(where: { $0.id == id }) else { return [] }
        return [NativeSection(rows: [
            NativeRow(title: user.account.email),
            NativeRow(title: "地区", detail: user.account.store),
            link("下载记录") { [weak self] in
                guard let self else { return }
                let page = AccountDownloads(model, title: "下载记录")
                page.accountID = id
                push(page)
            },
            NativeRow(title: "Directory Services ID", detail: user.account.directoryServicesIdentifier),
            NativeRow(title: "密码令牌", detail: "••••••••"),
            NativeRow(title: working ? "正在轮换密码令牌…" : rotationStatus, color: .systemBlue,
                action: working ? nil : { [weak self] in self?.rotateToken() }),
            NativeRow(title: "删除账户", color: .systemRed, action: working ? nil : { [weak self] in
                self?.confirm("删除账户？") { [weak self] in
                    guard let self else { return }
                    AppStore.this.delete(id: id)
                    pop()
                }
            }),
        ])]
    }
    private func rotateToken() {
        guard !working, let account = AppStore.this.accounts.first(where: { $0.id == id }) else { return }
        run { [self] in
            var session: ApplePackage.Authenticator?
            do {
                let attempt = try await AppStore.this.makeAuthenticationSession(cookies: account.account.cookie)
                session = attempt
                _ = try await AppStore.this.authenticate(email: account.id, password: account.account.password,
                    code: "", using: attempt, replacing: account)
                rotationStatus = "已更新"
            } catch ApplePackage.AuthenticationError.verificationCodeRequired {
                rotationStatus = "轮换密码令牌"
                presentVerification(for: account, session: session)
            } catch {
                rotationStatus = "更新失败：\(error.localizedDescription)"
                if session == nil {
                    logger.error("account rotation setup failed: \(StoreDiagnostics.authenticationErrorSummary(error))")
                }
                guard !(error is AppStore.AuthenticationError), !(error is AppStore.AccountStorageError),
                      !(error is ApplePackage.AuthenticationRedirectError), !(error is CancellationError) else { return }
                presentVerification(for: account, session: nil)
            }
        }
    }

    private func presentVerification(for account: AppStore.UserAccount, session: ApplePackage.Authenticator?) {
        guard isCurrent, modal == nil else { return }
        let page = NativeAddAccount(model, replacing: account, challengeSession: session) { [weak self] in
            self?.rotationStatus = "已更新"
            self?.reload()
        }
        sheet(page)
    }
}

@MainActor
final class NativeAddAccount: NativePage {
    @Published var email = ""
    @Published var password = ""
    @Published var code = ""
    var lockedEmail: Bool { original != nil }
    var close: (() -> Void)?
    private let original: AppStore.UserAccount?
    private let onSuccess: (() -> Void)?
    private var authenticator: ApplePackage.Authenticator?
    @Published private(set) var needsCode: Bool
    @Published private(set) var useSavedPassword: Bool

    init(_ model: AppModel, replacing original: AppStore.UserAccount? = nil,
         challengeSession: ApplePackage.Authenticator? = nil, onSuccess: (() -> Void)? = nil) {
        self.original = original
        self.onSuccess = onSuccess
        authenticator = challengeSession
        needsCode = challengeSession != nil
        useSavedPassword = challengeSession != nil
        super.init(model, title: original == nil ? "添加账户" : "轮换密码令牌")
        email = original?.id ?? ""
    }

    func resetVerification() {
        authenticator = nil
        guard needsCode else { return }
        needsCode = false
        useSavedPassword = false
        code = ""
        reload()
    }

    func authenticate() {
        let secret = useSavedPassword ? original?.account.password : password
        let emailText = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working, !emailText.isEmpty,
              let secret, !secret.isEmpty else { return }
        var verificationCode = ""
        if needsCode {
            guard let digits = ApplePackage.StoreVerificationCode.normalized(code) else {
                alert("请输入 6 位数字验证码。")
                return
            }
            verificationCode = digits
        }
        setAuthenticationInProgress(true)
        Task { [self] in
            defer { setAuthenticationInProgress(false) }
            do {
                let session: ApplePackage.Authenticator
                if let authenticator { session = authenticator } else { session = try await AppStore.this.makeAuthenticationSession(); authenticator = session }
                _ = try await AppStore.this.authenticate(email: emailText, password: secret, code: verificationCode,
                    using: session, replacing: original)
                password = ""
                code = ""
                onSuccess?()
                close?()
            } catch ApplePackage.AuthenticationError.verificationCodeRequired {
                needsCode = true
                code = ""
                reload()
            } catch AppStore.AuthenticationError.serviceTemporarilyUnavailable(let status) {
                alert(AppStore.AuthenticationError.serviceTemporarilyUnavailable(status).localizedDescription)
            } catch {
                if authenticator == nil {
                    logger.error("authentication setup failed: \(StoreDiagnostics.authenticationErrorSummary(error))")
                }
                if needsCode, StoreDiagnostics.isInvalidVerificationCode(error) { code = "" }
                else { resetVerification() }
                alert(error.localizedDescription)
            }
        }
    }

    private func setAuthenticationInProgress(_ inProgress: Bool) {
        working = inProgress
        reload()
    }
}

@MainActor
final class NativeDownloads: NativePage {
    init(_ model: AppModel) { super.init(model, title: "下载") }
    override func prepare() {
        trailing = [PageTool("账户管理", "person.crop.circle") { [weak self] in
            guard let self else { return }
            push(NativeAccounts(model))
        }]
        let add = PageAction("通过 Bundle ID 下载", "arrow.down.circle") { [weak self] in
            guard let self else { return }
            edit("Bundle ID") { [weak self] bundle in
                guard let self else { return }
                let accounts = AppStore.this.accounts
                guard !accounts.isEmpty else { alert("请先添加账户。"); return }
                let picker = NativeChoices(model, title: "选择账户", items: accounts.map { ($0.id, $0.account.email) }) { [weak self] id in
                    guard let self, let account = accounts.first(where: { $0.id == id }), let region = ApplePackage.Configuration.countryCode(for: StoreProtocol.storefrontIdentifier(account.account.store)) else { return }
                    run { let app = try await ApplePackage.Lookup.lookup(bundleID: bundle, countryCode: region); try await Downloads.this.startDownload(for: AppStore.AppPackage(software: app), accountID: id) }
                }
                push(picker)
            }
        }
        let library = PageAction("安装包管理", "shippingbox") { [weak self] in
            guard let self else { return }
            push(PackageLibrary(model, title: "安装包管理"))
        }
        leading = [PageTool("添加", "plus", menu: [add, library])]
    }
    override func rows() -> [NativeSection] {
        var sections: [NativeSection] = []
        if let notice = Downloads.this.backgroundNotice { sections.append(NativeSection(rows: [NativeRow(title: notice, color: .secondaryLabel)])) }
        sections.append(NativeSection(rows: Downloads.this.manifests.sorted { $0.creation > $1.creation }.map { package in
            let active = [.pending, .downloading, .paused].contains(package.state.status)
            let showPercent = active && package.state.percent < 1
            let detail = [package.state.error ?? package.state.status.title,
                          showPercent ? "\(Int(package.state.percent * 100))%" : "",
                          package.state.status == .downloading ? package.state.speed : ""]
                .filter { !$0.isEmpty }.joined(separator: "　")
            return NativeRow(title: package.package.software.name, detail: detail,
                             icon: URL(string: package.package.software.artworkUrl),
                             action: { [weak self] in guard let self else { return }; self.push(NativePackage(self.model, package: package)) },
                             delete: { Downloads.this.delete(request: package) }, badge: package.package.software.version,
                             compact: true, isDownload: true, progress: active ? package.state.percent : nil)
        }))
        return sections
    }
}

@MainActor
final class NativePackage: NativePage {
    let package: PackageManifest
    init(_ model: AppModel, package: PackageManifest) { self.package = package; super.init(model, title: package.package.software.name) }
    override func rows() -> [NativeSection] {
        let app = package.package.software
        var controls: [NativeRow] = []
        if package.completed {
            controls = [
                link("配对安装") { [weak self] in guard let self else { return }; sheet(NativeInstall(model, package: package)) },
                link("兼容安装") { [weak self] in self?.openInstaller() },
                link("导出安装包 / AirDrop") { [weak self] in guard let self else { return }; share(package.targetLocation) },
                link("查看安装包内容") { [weak self] in guard let self else { return }; push(NativeArchiveFiles(model, file: package.targetLocation)) },
            ]
        } else {
            controls = Downloads.this.getAvailableActions(for: package).filter { $0 != .delete }.map { action in link(Downloads.this.getActionLabel(for: action).title) { [weak self] in guard let self else { return }; Downloads.this.performDownloadAction(for: package, action: action); reload() } }
        }
        let bytes = package.completed ? (try? FileManager.default.attributesOfItem(atPath: package.targetLocation.path)[.size] as? NSNumber)?.int64Value : nil
        let size = bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? (package.completed ? "未知" : "下载完成后可查看")
        return [NativeSection(rows: [NativeRow(title: app.name, icon: URL(string: app.artworkUrl), badge: app.version, isDownload: true), NativeRow(title: "Bundle ID", detail: app.bundleID), NativeRow(title: "开发者", detail: app.sellerName), NativeRow(title: "大小", detail: size), NativeRow(title: package.state.error ?? package.state.status.title, detail: package.state.percent < 1 ? "\(Int(package.state.percent * 100))%" : "", progress: [.pending, .downloading, .paused].contains(package.state.status) ? package.state.percent : nil)]), NativeSection(rows: controls), NativeSection(title: "账户", rows: [NativeRow(title: package.account.account.email)]), NativeSection(rows: [NativeRow(title: "删除安装包", color: .systemRed, action: { [weak self] in guard let self else { return }; Downloads.this.delete(request: package); pop() })])]
    }
    private func openInstaller() {
        run { [self] in
            let installer = try await Installer(archive: package.package, path: package.targetLocation)
            guard isCurrent else { installer.destroy(); return }
            push(NativeCompatibleInstall(model, installer: installer, package: package))
        }
    }
}

@MainActor
final class NativeInstall: NativePage {
    let package: PackageManifest
    @Published var status = "正在连接设备…"
    @Published var progress = 0.0
    @Published var failed = false
    init(_ model: AppModel, package: PackageManifest) {
        self.package = package
        super.init(model, title: "配对安装")
    }
    override func prepare() { start() }
    func start() {
        guard !working else { return }
        failed = false
        status = "正在连接设备…"
        progress = 0
        run { [self] in
            do {
                try await model.installPackage(package) { [weak self] stage, value in
                    self?.status = stage
                    self?.progress = min(1, max(0, value))
                }
                status = "安装完成"
                progress = 1
            } catch { status = error.localizedDescription; failed = true }
        }
    }
}

@MainActor
final class NativeCompatibleInstall: NativePage {
    let installer: Installer
    private let package: PackageManifest
    private let backgroundExecution = InstallBackgroundExecution()
    private var waitingForBackground = false
    private var awaitingSystem = false
    private var verifyingInstallation = false
    private var foregroundObserver: NSObjectProtocol?
    private var backgroundObserver: NSObjectProtocol?
    init(_ model: AppModel, installer: Installer, package: PackageManifest) {
        self.installer = installer
        self.package = package
        super.init(model, title: "兼容安装")
    }
    override func prepare() {
        installer.onStatusChange = { [weak self] in self?.updateBackgroundExecution() }
        foregroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.awaitingSystem { logger.info("Compatible install [\(self.installer.id)]: app returned to foreground, stage=\(self.installer.diagnosticStatus) background=\(self.backgroundDiagnostic)") }
            }
        }
        backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.awaitingSystem else { return }
                logger.info("Compatible install [\(self.installer.id)]: app entered background, stage=\(self.installer.diagnosticStatus) background=\(self.backgroundDiagnostic)")
            }
        }
    }
    deinit {
        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
    }
    override func disappeared() {
        if route?.path.contains(self) != true {
            logger.info("Compatible install [\(installer.id)]: leaving installation page, stage=\(installer.diagnosticStatus)")
            installer.onStatusChange = nil
            backgroundExecution.finish(success: false)
            installer.destroy()
        }
    }
    override func rows() -> [NativeSection] {
        let text: String
        switch installer.status {
        case .ready: text = awaitingSystem ? "等待系统下载本机安装包…" : "准备安装"
        case .sendingPayload:
            let percent = installer.payloadSize > 0 ? Int(Double(installer.sentBytes) / Double(installer.payloadSize) * 100) : 0
            text = "正在发送安装包… \(percent)%"
        case .completed(let result): text = (try? result.get()) != nil ? "发送完成" : "发送失败"
        case .broken(let error): text = error.localizedDescription
        }
        let stage = NativeRow(title: working ? "正在检查安装清单…" : (waitingForBackground ? "正在申请后台执行…" : text))
        return [NativeSection(rows: [stage, link("安装") { [weak self] in self?.openInstaller() }])]
    }
    private func openInstaller() {
        guard !waitingForBackground else { return }
        run { [self] in
            var request = URLRequest(url: installer.pingEndpoint)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 10
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw NSError(domain: "ssstore.install", code: 1, userInfo: [NSLocalizedDescriptionKey: "本机安装服务未正常响应。"])
                }
                logger.info("Local install [\(installer.id)]: HTTP loopback preflight succeeded")
            } catch {
                logger.error("Local install [\(installer.id)]: loopback preflight failed: \(DiagnosticLog.errorDetails(error))")
                guard isCurrent else { return }
                let error = error as NSError
                throw NSError(domain: "ssstore.install", code: error.code, userInfo: [NSLocalizedDescriptionKey: "本机安装服务连接失败（\(error.code)）：\(error.localizedDescription)"])
            }
            guard isCurrent else { return }
            do { try await installer.checkCompatibleManifest() }
            catch {
                guard isCurrent else { return }
                throw error
            }
            guard isCurrent else { return }
            installer.prepareForAttempt()
            verifyingInstallation = false
            waitingForBackground = true
            do {
                try backgroundExecution.start(id: installer.id, name: installer.archive.software.name,
                    subtitle: "等待系统下载本机安装包…",
                    onReady: { [weak self] in self?.openInstallationPage() },
                    onStop: { [weak self] in
                        guard let self else { return }
                        if case .completed = self.installer.status { return }
                        self.waitingForBackground = false
                        self.awaitingSystem = false
                        self.installer.status = .broken(NSError(domain: "ssstore.install", code: 4,
                            userInfo: [NSLocalizedDescriptionKey: "系统已停止本机安装服务的后台任务，请返回软件重新点击安装。"]))
                        self.reload()
                    })
            } catch {
                waitingForBackground = false
                throw error
            }
        }
    }
    private var backgroundDiagnostic: String {
        let remaining = UIApplication.shared.backgroundTimeRemaining
        let budget = remaining > 3600 ? "unlimited" : String(format: "%.1fs", remaining)
        return "\(backgroundExecution.diagnosticState), UIKit-budget=\(budget)"
    }
    private func openInstallationPage() {
        waitingForBackground = false
        guard isCurrent else {
            backgroundExecution.finish(success: false)
            return
        }
        awaitingSystem = true
        logger.info("Compatible install [\(installer.id)]: opening local installation page background=\(backgroundDiagnostic) url=\(installer.installPage.absoluteString)")
        UIApplication.shared.open(installer.installPage) { [weak self] opened in
            guard let self, !opened else { return }
            self.awaitingSystem = false
            self.backgroundExecution.finish(success: false)
            self.reload()
            self.alert("无法打开安装页面，请检查网络和本地服务后重试。")
        }
        reload()
    }
    private func updateBackgroundExecution() {
        let name = installer.archive.software.name
        switch installer.status {
        case .ready: break
        case .sendingPayload:
            let fraction = installer.payloadSize > 0 ? Double(installer.sentBytes) / Double(installer.payloadSize) : 0
            backgroundExecution.update(completed: Int64(fraction * 1000), name: name,
                subtitle: "正在发送安装包　\(Int(fraction * 100))%")
        case .completed(let result):
            awaitingSystem = false
            if (try? result.get()) != nil {
                backgroundExecution.completeTransfer(name: name, hasOpenResponses: installer.hasActivePayloadResponses)
                if !verifyingInstallation, !installer.hasActivePayloadResponses {
                    verifyingInstallation = true
                    model.verifyCompatibleInstall(package, build: installer.packageMetadata.version)
                }
            } else { backgroundExecution.finish(success: false) }
        case .broken:
            awaitingSystem = false
            backgroundExecution.finish(success: false)
        }
    }
}

@MainActor
final class AccountDownloads: NativeSearchPage {
    var accountID = ""
    private var onlyUninstalled = false
    override func rows() -> [NativeSection] {
        trailing = [PageTool("仅显示未安装", onlyUninstalled ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") { [weak self] in
            self?.onlyUninstalled.toggle()
            self?.reload()
        }]
        let installed = Set(model.records.map(\.id)).union(model.ignoredApps.bundleIDs)
        let items = Downloads.this.manifests.filter {
            let app = $0.package.software
            return $0.account.id == accountID && (!onlyUninstalled || !installed.contains(app.bundleID)) &&
                (query.isEmpty || app.name.localizedCaseInsensitiveContains(query) || app.bundleID.localizedCaseInsensitiveContains(query))
        }.sorted { $0.creation > $1.creation }
        empty = items.isEmpty ? ("暂无下载记录", "arrow.down.circle") : nil
        return [NativeSection(rows: items.map { item in
            NativeRow(title: item.package.software.name, detail: item.state.status.title, icon: URL(string: item.package.software.artworkUrl),
                      action: { [weak self] in guard let self else { return }; push(NativePackage(model, package: item)) },
                      badge: item.package.software.version, compact: true)
        })]
    }
}
