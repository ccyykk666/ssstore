import Foundation

@main
enum PairingLoopbackChecks {
    static func main() {
        var lease = LoopbackLease()
        let first = Date(timeIntervalSince1970: 100)
        let replacement = first.addingTimeInterval(1)
        lease.connected(at: first, automatic: true, requested: false)
        precondition(lease.ownedSession(first) == nil, "Do not claim an existing VPN")
        lease.connected(at: first, automatic: true, requested: true)
        lease.connected(at: first, automatic: true, requested: false)
        precondition(lease.ownedSession(first) == first, "Retain ownership when reusing our session")
        precondition(lease.ownedSession(nil) == nil && lease.ownedSession(replacement) == nil)
        lease.connected(at: first, automatic: false, requested: false)
        precondition(lease.ownedSession(first) == nil, "Manual use cancels the idle stop")
        let local: [UInt8] = [10, 7, 1, 1]
        let peer: [UInt8] = [10, 7, 0, 1]
        precondition(PairingLoopback.interfaceAddress == "10.7.1.1")
        precondition(PairingLoopback.peerAddress == "10.7.0.1")

        // The second TLS connection never uses the initial pairing port.
        let connections: [(UInt16, UInt16)] = [
            (52591, PairingLoopback.port), (PairingLoopback.port, 52591),
            (52592, 53321), (53321, 52592),
        ]
        for (source, destination) in connections {
            var packet = Data(repeating: 0, count: 40)
            packet[0] = 0x45
            packet[3] = 40
            packet[6] = 0x40
            packet[9] = 6
            packet.replaceSubrange(12..<16, with: local)
            packet.replaceSubrange(16..<20, with: peer)
            packet[20] = UInt8(source >> 8)
            packet[21] = UInt8(truncatingIfNeeded: source)
            packet[22] = UInt8(destination >> 8)
            packet[23] = UInt8(truncatingIfNeeded: destination)
            packet[32] = 0x50
            var expected = packet
            expected.replaceSubrange(12..<16, with: peer)
            expected.replaceSubrange(16..<20, with: local)
            precondition(PairingLoopback.reflectedPacket(packet) == expected)
            precondition(PairingLoopback.reflectedPacket(expected) == nil, "Do not reflect inbound packets")
            precondition(PairingLoopback.reflectedPacket(Data(packet.dropLast())) == nil)

            let invalidBytes: [(Int, UInt8)] = [(0, 0x4f), (0, 0x65), (6, 0x20), (7, 1), (9, 17), (12, 192), (19, 2)]
            for (offset, replacement) in invalidBytes {
                var invalid = packet
                invalid[offset] = replacement
                precondition(PairingLoopback.reflectedPacket(invalid) == nil)
            }
        }
        print("Pairing loopback packet checks passed")
    }
}
