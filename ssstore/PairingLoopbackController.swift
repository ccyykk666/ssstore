import Foundation
import NetworkExtension
import Observation
import UpdateCore

enum PairingConnection: String, CaseIterable {
    case thirdParty
    case builtIn

    var title: String {
        switch self {
        case .thirdParty: "第三方回环"
        case .builtIn: "ssstore 内置回环"
        }
    }
}

@MainActor
@Observable
final class PairingLoopbackController {
    private enum ConnectionError: LocalizedError {
        case missingExtension, disconnected, unavailableSession, stopTimedOut, startTimedOut, startFailed, switchFailed

        var errorDescription: String? {
            switch self {
            case .missingExtension: "安装包缺少回环扩展，请检查签名时是否保留了扩展。"
            case .disconnected: "请在设置的连接配置中启动 ssstore 回环。"
            case .unavailableSession: "无法创建 ssstore 回环。请检查 App 和扩展的 Network Extension 签名权限。"
            case .startTimedOut: "回环启动超时，请检查是否有其他 VPN 正在连接。"
            case .startFailed: "回环启动后已断开，请检查系统 VPN 状态和扩展签名。"
            case .switchFailed: "已重试一次，仍无法稳定连接回环。如果其他 VPN 开启了按需连接，请暂时关闭该功能后再试。"
            case .stopTimedOut: "ssstore 回环仍在断开，请稍后重试。"
            }
        }
    }

    private static let providerIdentifier: String? = {
        guard let plugin = Bundle.main.builtInPlugInsURL?.appendingPathComponent("LoopbackTunnel.appex") else { return nil }
        return Bundle(url: plugin)?.bundleIdentifier
    }()

    @ObservationIgnored private var configuration: NETunnelProviderManager?
    @ObservationIgnored private var statusObserver: NSObjectProtocol?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var lease = LoopbackLease()
    private var starting = false
    private var retrying = false
    private var status: NEVPNStatus = .disconnected

    init() {
        statusObserver = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.readStatus() }
        }
    }

    deinit {
        if let statusObserver { NotificationCenter.default.removeObserver(statusObserver) }
    }

    var statusText: String {
        if Self.providerIdentifier == nil { return "扩展未随 App 安装" }
        if retrying { return "正在重试 VPN 连接…" }
        if starting { return "正在连接…" }
        switch status {
        case .invalid, .disconnected: return "未连接"
        case .connecting, .reasserting: return "正在连接…"
        case .connected: return "VPN 已连接"
        case .disconnecting: return "正在断开…"
        @unknown default: return "连接状态未知"
        }
    }

    var canStart: Bool { !starting && Self.providerIdentifier != nil && (status == .invalid || status == .disconnected) }
    var canStop: Bool { !starting && [.connecting, .connected, .reasserting].contains(status) }

    func refreshStatus() async {
        guard !starting else { return }
        revision &+= 1
        let request = revision
        do {
            let saved = try await loadConfiguration()
            // A preference read started before a user action cannot replace its session.
            guard revision == request else { return }
            configuration = saved
        } catch { logger.warning("Loopback configuration lookup failed: \(DiagnosticLog.errorDetails(error))") }
        readStatus()
    }

    var automaticConnectionDate: Date? {
        guard let connection = configuration?.connection, connection.status == .connected else { return nil }
        return lease.ownedSession(connection.connectedDate)
    }

    func connect(automatically: Bool = false) async throws {
        guard let identifier = Self.providerIdentifier else { throw ConnectionError.missingExtension }
        guard !starting else { throw ConnectionError.unavailableSession }
        starting = true
        revision &+= 1
        defer { starting = false; retrying = false; readStatus() }
        do {
            for attempt in 0...1 {
                try Task.checkCancellation()
                do {
                    // Another VPN can disable or replace our saved configuration.
                    // Reload it before each attempt and only modify our own profile.
                    let saved = try await loadConfiguration()
                    let manager = saved ?? NETunnelProviderManager()
                    if saved == nil {
                        let provider = NETunnelProviderProtocol()
                        provider.providerBundleIdentifier = identifier
                        provider.serverAddress = PairingLoopback.peerAddress
                        manager.protocolConfiguration = provider
                        manager.localizedDescription = "ssstore 回环"
                    }
                    configuration = manager
                    try await enable(manager)
                    let requested = try await startAndWait(manager, allowStart: true)
                    lease.connected(at: manager.connection.connectedDate, automatic: automatically, requested: requested)
                    logger.info("Loopback ready automatic=\(automatically) requested=\(requested) attempt=\(attempt + 1)")
                    return
                } catch where isRetryable(error) {
                    logger.warning("Loopback attempt \(attempt + 1) failed: \(DiagnosticLog.errorDetails(error))")
                    guard attempt == 0 else { throw ConnectionError.switchFailed }
                    retrying = true
                    try await Task.sleep(for: .milliseconds(600))
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as ConnectionError {
            logger.warning("Loopback connection failed: \(error.localizedDescription)")
            throw error
        } catch {
            logger.warning("Loopback start failed: \(DiagnosticLog.errorDetails(error))")
            throw NSError(domain: "ssstore.PairingLoopback", code: (error as NSError).code, userInfo: [
                NSLocalizedDescriptionKey: "无法启动 ssstore 回环。请检查系统 VPN 授权和签名权限。\n\(error.localizedDescription)",
            ])
        }
    }

    private func enable(_ manager: NETunnelProviderManager) async throws {
        guard !manager.isEnabled else { return }
        manager.isEnabled = true
        try await manager.saveToPreferences()
        try await manager.loadFromPreferences()
    }

    private func isRetryable(_ error: Error) -> Bool {
        if let failure = error as? ConnectionError {
            return failure == .startFailed || failure == .startTimedOut
        }
        guard let vpn = error as? NEVPNError else { return false }
        return vpn.code == .connectionFailed || vpn.code == .configurationStale || vpn.code == .configurationDisabled
    }

    private func startAndWait(_ manager: NETunnelProviderManager, allowStart: Bool) async throws -> Bool {
        guard let session = manager.connection as? NETunnelProviderSession else { throw ConnectionError.unavailableSession }
        if session.status == .disconnecting { try await waitForStop(session) }
        try Task.checkCancellation()
        let requested = session.status == .invalid || session.status == .disconnected
        if requested {
            guard allowStart else { throw ConnectionError.disconnected }
            try session.startTunnel(options: nil)
        }
        let start = ContinuousClock.now
        var connectedAt: ContinuousClock.Instant?
        var sawActivity = !requested
        while true {
            let now = ContinuousClock.now
            switch session.status {
            case .connected:
                if let connectedAt, now - connectedAt >= .milliseconds(600) { return requested }
                if connectedAt == nil { connectedAt = now }
                sawActivity = true
            case .connecting, .reasserting:
                connectedAt = nil
                sawActivity = true
            case .disconnected, .invalid:
                if sawActivity || now - start >= .seconds(3) { throw ConnectionError.startFailed }
            case .disconnecting: throw ConnectionError.startFailed
            @unknown default: throw ConnectionError.unavailableSession
            }
            if now - start >= .seconds(12), connectedAt == nil {
                if requested { session.stopVPNTunnel() }
                throw ConnectionError.startTimedOut
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func disconnect() async throws {
        revision &+= 1
        lease = LoopbackLease()
        // A signing profile without VPN authorization must still be able to
        // leave built-in mode when we have no tunnel configuration to stop.
        if configuration == nil { await refreshStatus() }
        guard let connection = configuration?.connection else { return }
        readStatus()
        if canStop { connection.stopVPNTunnel() }
        try await waitForStop(connection)
        readStatus()
    }

    private func waitForStop(_ connection: NEVPNConnection) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while connection.status != .invalid && connection.status != .disconnected {
            guard ContinuousClock.now < deadline else { throw ConnectionError.stopTimedOut }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func requireConnection(allowStart: Bool) async throws {
        guard Self.providerIdentifier != nil else { throw ConnectionError.missingExtension }
        if configuration?.connection.status == .connected { return }
        if allowStart {
            try await connect(automatically: true)
            return
        }
        await refreshStatus()
        guard let manager = configuration else { throw ConnectionError.disconnected }
        switch manager.connection.status {
        case .connected: return
        case .connecting, .reasserting:
            _ = try await startAndWait(manager, allowStart: false)
        default: throw ConnectionError.disconnected
        }
    }

    private func loadConfiguration() async throws -> NETunnelProviderManager? {
        guard let identifier = Self.providerIdentifier else { return nil }
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        let matching = managers.filter {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == identifier
        }
        return matching.first { $0.connection.status == .connected }
            ?? matching.first { $0.isEnabled }
            ?? matching.first
    }

    private func readStatus() {
        let next = configuration?.connection.status ?? .disconnected
        if next != status { status = next }
    }
}
