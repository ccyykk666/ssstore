import Foundation

enum PairingLoopback {
    private static let localAddress: [UInt8] = [10, 7, 1, 1]
    private static let remoteAddress: [UInt8] = [10, 7, 0, 1]

    static let interfaceAddress = localAddress.map(String.init).joined(separator: ".")
    static let peerAddress = remoteAddress.map(String.init).joined(separator: ".")
    static let port: UInt16 = 49152
    static let hostMask = "255.255.255.255"

    static func reflectedPacket(_ packet: Data) -> Data? {
        let matches = packet.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
            guard bytes.count >= 40, bytes[0] >> 4 == 4, bytes[9] == 6 else { return false }
            let headerLength = Int(bytes[0] & 0x0f) * 4
            let totalLength = (Int(bytes[2]) << 8) | Int(bytes[3])
            // Remote Pairing opens a second connection on a device-selected port.
            // Both connections stay between the two addresses owned by this tunnel.
            return headerLength >= 20 && totalLength == bytes.count && totalLength >= headerLength + 20
                && (bytes[6] & 0x3f) == 0 && bytes[7] == 0
                && bytes[12..<16].elementsEqual(localAddress) && bytes[16..<20].elementsEqual(remoteAddress)
        }
        guard matches else { return nil }
        // Exchanging the addresses preserves the IPv4 and TCP checksums.
        var reflected = packet
        reflected.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for offset in 12..<16 { bytes.swapAt(offset, offset + 4) }
        }
        return reflected
    }
}

// Only a session started automatically by this app may be stopped on idle.
struct LoopbackLease {
    private var start: Date?

    mutating func connected(at date: Date?, automatic: Bool, requested: Bool) {
        start = automatic && (requested || date == start) ? date : nil
    }

    func ownedSession(_ date: Date?) -> Date? {
        date == start ? start : nil
    }
}
