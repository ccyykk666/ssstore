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
        case missingExtension, disconnected, unavailableSession, stopTimedOut, startTimedOut, startFailed

        var errorDescription: String? {
            switch self {
            case .missingExtension: "安装包缺少回环扩展，请检查签名时是否保留了扩展。"
            case .disconnected: "请在设置的连接配置中启动 ssstore 回环。"
            case .unavailableSession: "无法创建 ssstore 回环。请检查 App 和扩展的 Network Extension 签名权限。"
            case .startTimedOut: "回环启动超时，请检查是否有其他 VPN 正在连接。"
            case .startFailed: "回环启动后已断开，请检查系统 VPN 状态和扩展签名。"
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
    private var starting = false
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
        do { _ = try await existingConfiguration() }
        catch { logger.warning("Loopback configuration lookup failed: \(DiagnosticLog.errorDetails(error))") }
        readStatus()
    }

    func connect() async throws {
        guard let identifier = Self.providerIdentifier else { throw ConnectionError.missingExtension }
        do {
            let saved = try await existingConfiguration()
            if let saved { try await saved.loadFromPreferences() }
            let manager = saved ?? NETunnelProviderManager()
            if saved == nil {
                let provider = NETunnelProviderProtocol()
                provider.providerBundleIdentifier = identifier
                provider.serverAddress = PairingLoopback.peerAddress
                manager.protocolConfiguration = provider
                manager.localizedDescription = "ssstore 回环"
            }
            if saved == nil || !manager.isEnabled {
                manager.isEnabled = true
                try await manager.saveToPreferences()
                try await manager.loadFromPreferences()
            }
            configuration = manager
            readStatus()
            if status == .connected { return }
            guard status != .disconnecting else { throw ConnectionError.stopTimedOut }
            guard let session = manager.connection as? NETunnelProviderSession else { throw ConnectionError.unavailableSession }
            let shouldStart = canStart
            starting = true
            defer { starting = false; readStatus() }
            if shouldStart { try session.startTunnel(options: nil) }
            let deadline = ContinuousClock.now + .seconds(12)
            var sawConnecting = false
            while session.status != .connected {
                switch session.status {
                case .connecting, .reasserting: sawConnecting = true
                case .disconnected, .invalid:
                    if sawConnecting { throw ConnectionError.startFailed }
                case .disconnecting: throw ConnectionError.startFailed
                default: break
                }
                guard ContinuousClock.now < deadline else {
                    if shouldStart { session.stopVPNTunnel() }
                    throw ConnectionError.startTimedOut
                }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch let error as ConnectionError {
            readStatus()
            logger.warning("Loopback connection failed: \(error.localizedDescription)")
            throw error
        } catch {
            configuration = nil
            readStatus()
            logger.warning("Loopback start failed: \(DiagnosticLog.errorDetails(error))")
            throw NSError(domain: "ssstore.PairingLoopback", code: (error as NSError).code, userInfo: [
                NSLocalizedDescriptionKey: "无法启动 ssstore 回环。请检查系统 VPN 授权和签名权限。\n\(error.localizedDescription)",
            ])
        }
    }

    func disconnect() async throws {
        // A signing profile without VPN authorization must still be able to
        // leave built-in mode when we have no tunnel configuration to stop.
        if configuration == nil { await refreshStatus() }
        guard let connection = configuration?.connection else { return }
        readStatus()
        if canStop { connection.stopVPNTunnel() }
        let deadline = ContinuousClock.now + .seconds(5)
        while connection.status != .invalid && connection.status != .disconnected {
            guard ContinuousClock.now < deadline else { throw ConnectionError.stopTimedOut }
            try await Task.sleep(for: .milliseconds(100))
        }
        readStatus()
    }

    func requireConnection() async throws {
        guard Self.providerIdentifier != nil else { throw ConnectionError.missingExtension }
        guard try await existingConfiguration()?.connection.status == .connected else { throw ConnectionError.disconnected }
    }

    private func existingConfiguration() async throws -> NETunnelProviderManager? {
        if let configuration { return configuration }
        guard let identifier = Self.providerIdentifier else { return nil }
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        if let configuration { return configuration }
        configuration = managers.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == identifier }
        readStatus()
        return configuration
    }

    private func readStatus() {
        let next = configuration?.connection.status ?? .disconnected
        if next != status { status = next }
    }
}
