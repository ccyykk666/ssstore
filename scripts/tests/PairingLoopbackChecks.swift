import Foundation

@main
enum PairingLoopbackChecks {
    static func main() {
        let local: [UInt8] = [10, 7, 1, 1]
        let peer: [UInt8] = [10, 7, 0, 1]
        precondition(PairingLoopback.interfaceAddress == "10.7.1.1")
        precondition(PairingLoopback.peerAddress == "10.7.0.1")

        let portPairs: [[UInt8]] = [[0xcd, 0x12, 0xc0, 0], [0xc0, 0, 0xcd, 0x12]]
        for ports in portPairs {
            var packet = Data(repeating: 0, count: 40)
            packet[0] = 0x45
            packet[3] = 40
            packet[6] = 0x40
            packet[9] = 6
            packet.replaceSubrange(12..<16, with: local)
            packet.replaceSubrange(16..<20, with: peer)
            packet.replaceSubrange(20..<24, with: ports)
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
            var unrelated = packet
            unrelated.replaceSubrange(20..<24, with: [0, 80, 1, 187])
            precondition(PairingLoopback.reflectedPacket(unrelated) == nil)
        }
        print("Pairing loopback packet checks passed")
    }
}
