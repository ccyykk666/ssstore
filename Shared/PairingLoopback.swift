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
            guard headerLength >= 20, totalLength == bytes.count, totalLength >= headerLength + 20,
                  (bytes[6] & 0x3f) == 0, bytes[7] == 0,
                  bytes[12..<16].elementsEqual(localAddress), bytes[16..<20].elementsEqual(remoteAddress)
            else { return false }
            let sourcePort = (UInt16(bytes[headerLength]) << 8) | UInt16(bytes[headerLength + 1])
            let destinationPort = (UInt16(bytes[headerLength + 2]) << 8) | UInt16(bytes[headerLength + 3])
            return sourcePort == port || destinationPort == port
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
