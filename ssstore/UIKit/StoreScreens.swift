import UIKit
import Combine
import Observation
import ApplePackage
import UpdateCore
import QuickLook
import UniformTypeIdentifiers
import ZIPFoundation

@MainActor
final class NativeProductHeaderCell: UITableViewCell {
    private let iconState = NativeIconState()
    private let icon = UIImageView()
    private let name = UILabel()
    private let price = UILabel()
    private let seller = UILabel()
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        name.font = .preferredFont(forTextStyle: .body); name.numberOfLines = 0
        price.font = .preferredFont(forTextStyle: .subheadline); price.textColor = .secondaryLabel
        seller.font = .preferredFont(forTextStyle: .subheadline); seller.textColor = .secondaryLabel; seller.numberOfLines = 0
        for label in [name, price, seller] { label.adjustsFontForContentSizeCategory = true }
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        seller.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        price.setContentHuggingPriority(.required, for: .horizontal)
        price.setContentCompressionResistancePriority(.required, for: .horizontal)
        let text = UIStackView(arrangedSubviews: [name, seller]); text.axis = .vertical; text.spacing = 2
        icon.contentMode = .scaleAspectFit; icon.layer.cornerRadius = 11; icon.clipsToBounds = true
        let row = UIStackView(arrangedSubviews: [icon, text, price]); row.alignment = .center; row.spacing = 16
        row.translatesAutoresizingMaskIntoConstraints = false; contentView.addSubview(row)
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 52), icon.heightAnchor.constraint(equalToConstant: 52), row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20), row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20), row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12), row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12)])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func prepareForReuse() { super.prepareForReuse(); iconState.reset(); icon.image = nil }
    func update(_ row: NativeRow) {
        name.text = row.title; price.text = row.badge; seller.text = row.detail
        price.isHidden = row.badge?.isEmpty != false; seller.isHidden = row.detail.isEmpty
        let request = row.icon.map { NativeIconRequest(url: $0, size: 52, scale: max(1, traitCollection.displayScale)) }
        icon.image = iconState.update(request, load: NativeIconLoading.load) { [weak self] image in self?.icon.image = image } ?? UIImage(systemName: "app")
    }
}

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
        navigationItem.largeTitleDisplayMode = .never
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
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
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated); prewarm?.cancel(); prewarm = nil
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
    private var displayedVersionIDs: [String] = []
    private var versionRowOffset = 0
    private static func dateBadge(for date: Date?) -> String? {
        guard let date else { return nil }
        let thisYear = Calendar(identifier: .gregorian).isDate(date, equalTo: Date(), toGranularity: .year)
        return dateFormatters[thisYear ? 0 : 1].string(from: date)
    }
    init(_ model: AppModel, archive: AppPackageArchive) { self.archive = archive; super.init(model, title: "版本历史"); navigationItem.largeTitleDisplayMode = .never }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        archive.loadHistory()
        reload()
        for index in tableView.indexPathsForVisibleRows ?? [] { loadVersion(at: index) }
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if !(navigationController?.topViewController is NativeHistoryVersion) { archive.cancelHistoryLoading() }
    }
    override func rows() -> [NativeSection] {
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: [UIAction(title: "加载更多", image: UIImage(systemName: "list.bullet.below.rectangle")) { [weak self] _ in self?.archive.populateNextVersionItems() }, UIAction(title: "刷新", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.archive.loadHistory(force: true) }]))
        var rows: [NativeRow] = []
        if let error = archive.error { rows.append(NativeRow(title: error, color: .systemOrange)) }
        versionRowOffset = rows.count
        displayedVersionIDs = archive.versionIdentifiers
        let metadata = archive.historyMetadata
        for key in displayedVersionIDs {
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
    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        loadVersion(at: indexPath)
    }
    private func loadVersion(at indexPath: IndexPath) {
        let index = indexPath.row - versionRowOffset
        if displayedVersionIDs.indices.contains(index) { archive.populateVersionItem(for: displayedVersionIDs[index]) }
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
        navigationItem.largeTitleDisplayMode = .never
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if archive.historyMetadata[versionID]?.releaseNotes == nil { archive.loadHistory() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if !(navigationController?.topViewController is NativeHistory) { archive.cancelHistoryLoading() }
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
        var comparison = [NativeRow(title: "所选版本", detail: package.software.version)]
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
                if navigationController?.topViewController === self { push(NativePackage(model, package: request)) }
            }
        }
    }
}

@MainActor
final class NativeAccounts: NativePage {
    init(_ model: AppModel) { super.init(model, title: "账户") }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .add, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            NativeAddAccount(model).presentSheet(from: self)
        })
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
    required init?(coder: NSCoder) { fatalError() }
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
                    navigationController?.popViewController(animated: true)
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
        guard viewIfLoaded?.window != nil, presentedViewController == nil else { return }
        let page = NativeAddAccount(model, replacing: account, challengeSession: session) { [weak self] in
            self?.rotationStatus = "已更新"
            self?.reload()
        }
        page.presentSheet(from: self)
    }
}

@MainActor
final class NativeAddAccount: NativePage {
    private let email = UITextField()
    private let password = UITextField()
    private let code = UITextField()
    private let original: AppStore.UserAccount?
    private let onSuccess: (() -> Void)?
    private var authenticator: ApplePackage.Authenticator?
    private var needsCode: Bool
    private var useSavedPassword: Bool

    init(_ model: AppModel, replacing original: AppStore.UserAccount? = nil,
         challengeSession: ApplePackage.Authenticator? = nil, onSuccess: (() -> Void)? = nil) {
        self.original = original
        self.onSuccess = onSuccess
        authenticator = challengeSession
        needsCode = challengeSession != nil
        useSavedPassword = challengeSession != nil
        super.init(model, title: original == nil ? "添加账户" : "轮换密码令牌")
    }
    required init?(coder: NSCoder) { fatalError() }

    func presentSheet(from presenter: UIViewController) {
        let navigation = UINavigationController(rootViewController: self)
        navigation.modalPresentationStyle = .formSheet
        if let sheet = navigation.sheetPresentationController {
            // Start at UIKit's medium height and let it handle keyboard avoidance.
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        presenter.present(navigation, animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        email.placeholder = "邮箱（Apple ID）"; email.keyboardType = .emailAddress; email.textContentType = .username
        password.placeholder = "密码"; password.isSecureTextEntry = true; password.textContentType = .password
        code.placeholder = "验证码"; code.keyboardType = .numberPad; code.textContentType = .oneTimeCode
        email.text = original?.id
        email.isEnabled = original == nil
        for field in [email, password, code] {
            field.font = .preferredFont(forTextStyle: .body); field.adjustsFontForContentSizeCategory = true
            field.autocapitalizationType = .none; field.autocorrectionType = .no
            field.addAction(UIAction { [weak self] _ in self?.navigationItem.rightBarButtonItem?.isEnabled = !(self?.working ?? true) }, for: .editingChanged)
        }
        for field in [email, password] {
            field.addAction(UIAction { [weak self] _ in
                self?.resetVerification()
            }, for: .editingChanged)
        }
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "确认", primaryAction: UIAction { [weak self] _ in self?.authenticate() })
    }
    private var fields: [UITextField] {
        var fields = [email]
        if !useSavedPassword { fields.append(password) }
        if needsCode { fields.append(code) }
        return fields
    }
    override func rows() -> [NativeSection] {
        var sections = [NativeSection(rows: Array(repeating: NativeRow(title: ""), count: fields.count))]
        if !useSavedPassword {
            sections.append(NativeSection(rows: [link(password.isSecureTextEntry ? "显示密码" : "隐藏密码") { [weak self] in
                self?.password.isSecureTextEntry.toggle()
                self?.reload()
            }]))
        }
        if working { sections.append(NativeSection(rows: [NativeRow(title: "正在验证账户…")])) }
        return sections
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard indexPath.section == 0 else { return super.tableView(tableView, cellForRowAt: indexPath) }
        let cell = UITableViewCell(); cell.selectionStyle = .none
        let field = fields[indexPath.row]
        field.removeFromSuperview(); field.translatesAutoresizingMaskIntoConstraints = false; cell.contentView.addSubview(field)
        NSLayoutConstraint.activate([field.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 18), field.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -18), field.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 16), field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -16)])
        return cell
    }
    private func resetVerification() {
        authenticator = nil
        guard needsCode else { return }
        needsCode = false
        useSavedPassword = false
        code.text = ""
        reload()
    }

    private func authenticate() {
        let secret = useSavedPassword ? original?.account.password : password.text
        guard !working, let emailText = email.text?.trimmingCharacters(in: .whitespacesAndNewlines), !emailText.isEmpty,
              let secret, !secret.isEmpty else { return }
        var verificationCode = ""
        if needsCode {
            guard let digits = ApplePackage.StoreVerificationCode.normalized(code.text ?? "") else {
                alert("请输入 6 位数字验证码。")
                return
            }
            verificationCode = digits
        }
        view.endEditing(true)
        setAuthenticationInProgress(true)
        Task { [self] in
            defer { setAuthenticationInProgress(false) }
            do {
                let session: ApplePackage.Authenticator
                if let authenticator { session = authenticator } else { session = try await AppStore.this.makeAuthenticationSession(); authenticator = session }
                _ = try await AppStore.this.authenticate(email: emailText, password: secret, code: verificationCode,
                    using: session, replacing: original)
                password.text = ""
                code.text = ""
                onSuccess?()
                dismiss(animated: true)
            } catch ApplePackage.AuthenticationError.verificationCodeRequired {
                needsCode = true
                code.text = ""
                reload()
            } catch AppStore.AuthenticationError.serviceTemporarilyUnavailable(let status) {
                alert(AppStore.AuthenticationError.serviceTemporarilyUnavailable(status).localizedDescription)
            } catch {
                if authenticator == nil {
                    logger.error("authentication setup failed: \(StoreDiagnostics.authenticationErrorSummary(error))")
                }
                if needsCode, StoreDiagnostics.isInvalidVerificationCode(error) { code.text = "" }
                else { resetVerification() }
                alert(error.localizedDescription)
            }
        }
    }

    private func setAuthenticationInProgress(_ inProgress: Bool) {
        working = inProgress
        isModalInPresentation = inProgress
        navigationController?.isModalInPresentation = inProgress
        email.isEnabled = !inProgress && original == nil
        password.isEnabled = !inProgress
        code.isEnabled = !inProgress
        navigationItem.rightBarButtonItem?.isEnabled = !inProgress
        navigationItem.leftBarButtonItem?.isEnabled = !inProgress
        reload()
    }
}

@MainActor
final class NativeDownloads: NativePage {
    init(_ model: AppModel) { super.init(model, title: "下载") }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        let accounts = UIBarButtonItem(image: UIImage(systemName: "person.crop.circle"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            push(NativeAccounts(model))
        })
        accounts.accessibilityLabel = "账户管理"
        navigationItem.rightBarButtonItem = accounts
        let add = UIAction(title: "通过 Bundle ID 下载", image: UIImage(systemName: "arrow.down.circle")) { [weak self] _ in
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
        let library = UIAction(title: "安装包管理", image: UIImage(systemName: "shippingbox")) { [weak self] _ in
            guard let self else { return }
            push(PackageLibrary(model, title: "安装包管理"))
        }
        navigationItem.leftBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "plus"), menu: UIMenu(children: [add, library]))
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
    required init?(coder: NSCoder) { fatalError() }
    override func rows() -> [NativeSection] {
        let app = package.package.software
        var controls: [NativeRow] = []
        if package.completed {
            controls = [
                link("配对安装") { [weak self] in guard let self else { return }; let page = NativeInstall(model, package: package); page.present(from: self); page.start() },
                link("兼容安装") { [weak self] in self?.openInstaller() },
                link("导出安装包 / AirDrop") { [weak self] in guard let self else { return }; share(package.targetLocation) },
                link("查看安装包内容") { [weak self] in guard let self else { return }; push(NativeArchiveFiles(model, file: package.targetLocation)) },
            ]
        } else {
            controls = Downloads.this.getAvailableActions(for: package).filter { $0 != .delete }.map { action in link(Downloads.this.getActionLabel(for: action).title) { [weak self] in guard let self else { return }; Downloads.this.performDownloadAction(for: package, action: action); reload() } }
        }
        let bytes = package.completed ? (try? FileManager.default.attributesOfItem(atPath: package.targetLocation.path)[.size] as? NSNumber)?.int64Value : nil
        let size = bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? (package.completed ? "未知" : "下载完成后可查看")
        return [NativeSection(rows: [NativeRow(title: app.name, icon: URL(string: app.artworkUrl), badge: app.version, isDownload: true), NativeRow(title: "Bundle ID", detail: app.bundleID), NativeRow(title: "开发者", detail: app.sellerName), NativeRow(title: "大小", detail: size), NativeRow(title: package.state.error ?? package.state.status.title, detail: package.state.percent < 1 ? "\(Int(package.state.percent * 100))%" : "", progress: [.pending, .downloading, .paused].contains(package.state.status) ? package.state.percent : nil)]), NativeSection(rows: controls), NativeSection(title: "账户", rows: [NativeRow(title: package.account.account.email)]), NativeSection(rows: [NativeRow(title: "删除安装包", color: .systemRed, action: { [weak self] in guard let self else { return }; Downloads.this.delete(request: package); navigationController?.popViewController(animated: true) })])]
    }
    private func openInstaller() {
        run { [self] in
            let installer = try await Installer(archive: package.package, path: package.targetLocation)
            guard view.window != nil, navigationController?.topViewController === self else { installer.destroy(); return }
            push(NativeCompatibleInstall(model, installer: installer, package: package))
        }
    }
}

@MainActor
final class NativeInstall: UIViewController, NativeSheetContent {
    private let model: AppModel
    private let package: PackageManifest
    private let status = UILabel()
    private let progress = UIProgressView(progressViewStyle: .default)
    private let percent = UILabel()
    private let backgroundNotice = UILabel()
    private let retry = UIButton(type: .system)
    private let stack = UIStackView()
    private let scroll = UIScrollView()
    var sheetScrollView: UIScrollView { scroll }
    var sheetContentHeight: CGFloat {
        stack.systemLayoutSizeFitting(CGSize(width: scroll.frameLayoutGuide.layoutFrame.width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
    }
    private var working = false
    init(_ model: AppModel, package: PackageManifest) {
        self.model = model; self.package = package
        super.init(nibName: nil, bundle: nil)
        title = "配对安装"
    }
    required init?(coder: NSCoder) { fatalError() }
    func present(from owner: UIViewController) {
        let nav = NativeFittingNavigation(root: self)
        owner.present(nav, animated: true)
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        status.font = .preferredFont(forTextStyle: .body); status.numberOfLines = 0
        percent.font = .preferredFont(forTextStyle: .caption1); percent.textColor = .secondaryLabel
        backgroundNotice.font = .preferredFont(forTextStyle: .footnote)
        backgroundNotice.textColor = .secondaryLabel; backgroundNotice.numberOfLines = 0; backgroundNotice.isHidden = true
        for label in [status, percent, backgroundNotice] { label.adjustsFontForContentSizeCategory = true }
        progress.accessibilityLabel = "安装进度"
        retry.setTitle("重试", for: .normal)
        retry.addAction(UIAction { [weak self] _ in self?.start() }, for: .touchUpInside)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        stack.axis = .vertical; stack.spacing = 12
        for item in [status, progress, percent, backgroundNotice, retry] { stack.addArrangedSubview(item) }
        stack.translatesAutoresizingMaskIntoConstraints = false; scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20), scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16), scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor), stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor), stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor), stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        (navigationController as? NativeFittingNavigation)?.updateContentSize()
    }
    func start() {
        guard !working else { return }
        loadViewIfNeeded(); working = true
        navigationController?.isModalInPresentation = true
        retry.isHidden = true; navigationItem.rightBarButtonItem?.isEnabled = false
        status.text = "正在连接设备…"; progress.setProgress(0, animated: false); percent.isHidden = false; percent.text = "0%"
        backgroundNotice.isHidden = true
        Task { [self] in
            do {
                try await model.installPackage(package) { [weak self] stage, value in
                    guard let self, self.working else { return }
                    self.status.text = stage
                    self.progress.setProgress(Float(min(1, max(0, value))), animated: true)
                    self.percent.text = "\(Int(min(1, max(0, value)) * 100))%"
                    self.backgroundNotice.text = self.model.installationBackgroundNotice
                    self.backgroundNotice.isHidden = self.model.installationBackgroundNotice == nil
                }
                status.text = "安装完成"; progress.setProgress(1, animated: true); percent.isHidden = true
            } catch { status.text = error.localizedDescription; retry.isHidden = false }
            working = false; navigationController?.isModalInPresentation = false; navigationItem.rightBarButtonItem?.isEnabled = true
            backgroundNotice.isHidden = true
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
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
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
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent {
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
                guard view.window != nil, navigationController?.topViewController === self else { return }
                let error = error as NSError
                throw NSError(domain: "ssstore.install", code: error.code, userInfo: [NSLocalizedDescriptionKey: "本机安装服务连接失败（\(error.code)）：\(error.localizedDescription)"])
            }
            guard view.window != nil, navigationController?.topViewController === self else { return }
            do { try await installer.checkCompatibleManifest() }
            catch {
                guard view.window != nil, navigationController?.topViewController === self else { return }
                throw error
            }
            guard view.window != nil, navigationController?.topViewController === self else { return }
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
        guard view.window != nil, navigationController?.topViewController === self else {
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
