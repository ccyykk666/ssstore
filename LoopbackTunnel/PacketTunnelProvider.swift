import Darwin
import Foundation
import NetworkExtension

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let packetQueue = DispatchQueue(label: "dev.personal.ssstore.loopback")
    private var generation: UUID?

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        packetQueue.async {
            let generation = UUID()
            self.generation = generation
            let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: PairingLoopback.interfaceAddress)
            let ipv4 = NEIPv4Settings(addresses: [PairingLoopback.interfaceAddress], subnetMasks: [PairingLoopback.hostMask])
            ipv4.includedRoutes = [NEIPv4Route(destinationAddress: PairingLoopback.peerAddress, subnetMask: PairingLoopback.hostMask)]
            ipv4.excludedRoutes = [.default()]
            settings.ipv4Settings = ipv4
            settings.mtu = 1500
            self.setTunnelNetworkSettings(settings) { error in
                self.packetQueue.async {
                    guard self.generation == generation else { completionHandler(CancellationError()); return }
                    if let error {
                        self.generation = nil
                        completionHandler(error)
                        return
                    }
                    self.readPackets(generation: generation)
                    completionHandler(nil)
                }
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        packetQueue.async {
            self.generation = nil
            completionHandler()
        }
    }

    private func readPackets(generation: UUID) {
        packetFlow.readPackets { [weak self] packets, families in
            guard let self else { return }
            self.packetQueue.async {
                guard self.generation == generation else { return }
                let reflected = zip(packets, families).compactMap { packet, family in
                    family.int32Value == AF_INET ? PairingLoopback.reflectedPacket(packet) : nil
                }
                if !reflected.isEmpty {
                    self.packetFlow.writePackets(reflected, withProtocols: Array(repeating: NSNumber(value: AF_INET), count: reflected.count))
                }
                self.readPackets(generation: generation)
            }
        }
    }
}
