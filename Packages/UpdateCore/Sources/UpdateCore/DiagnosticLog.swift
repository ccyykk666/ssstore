import Foundation

public enum DiagnosticLog {
    private static let secretNames = #"verification[-_ ]?code|one[-_ ]?time[-_ ]?code|otp|pin|passcode|password(?:token)?|passwd|pwd|(?:access|refresh|id|session|auth)[_-]?token|token|appleid|email|username|user[-_ ]?id|account[-_ ]?id|phonenumber|authorization|(?:set[-_]?)?cookies?|x[-_]token|x[-_]apple[-_](?:amd(?:[-_](?:data|m))?|i[-_]md(?:[-_](?:m|rinfo))?|actionsignature)|kbsync|anisette|(?:host|root|device)?private[-_ ]?key|pairing(?:record|data|secret)|escrowbag|systembuid|hostid|udid|uniquedeviceid|directoryservices(?:identifier|id)|dspersonid|dsid|serialnumber"#
    private static let privateKey = regex(#"(?s)-----BEGIN [^-]*PRIVATE KEY-----.*?-----END [^-]*PRIVATE KEY-----"#)
    private static let xmlValue = regex(#"(?is)(<key>\s*(?:"# + secretNames + #")\s*</key>\s*)<(?:string|data|integer)>.*?</(?:string|data|integer)>"#)
    private static let header = regex(#"(?im)(\b(?:authorization|cookie|set-cookie|x-token|x-apple-(?:amd(?:-(?:data|m))?|i-md(?:-(?:m|rinfo))?|actionsignature))\s*:\s*).*$"#)
    private static let field = regex(#"(?i)(\b(?:"# + secretNames + #")\b["']?\s*[:=]\s*)(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^,\r\n;\]}]+)"#)
    private static let localPath = regex(#"(?i)(?:file://)?/(?:private/)?var/(?:mobile|containers|folders)/[^\r\n]*"#)
    private static let bearer = regex(#"(?i)\bBearer\s+[a-z0-9._~+/=-]+"#)
    private static let email = regex(#"(?i)[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}"#)
    private static let url = regex(#"(?i)\b(?:https?|itms-services)://[^\s<>"']+"#)
    private static let manifestTicket = regex(#"(?i)(/tickets/)[a-f0-9]{64}\.plist"#)

    public static func isSensitiveKey(_ key: String) -> Bool {
        let normalized = key.lowercased().filter { $0.isLetter || $0.isNumber }
        if normalized == "xappleamdaction" { return false }
        return ["verificationcode", "onetimecode", "otp", "pin", "passcode", "password", "passwd", "pwd", "passwordtoken", "token", "accesstoken", "refreshtoken", "idtoken", "sessiontoken", "authtoken",
            "appleid", "email", "username", "userid", "accountid", "phonenumber",
            "authorization", "cookie", "cookies", "setcookie", "xtoken", "xappleamd", "xappleamddata", "xappleamdm",
            "xappleimd", "xappleimdm", "xappleimdrinfo", "xappleactionsignature", "kbsync", "anisette",
            "privatekey", "hostprivatekey", "rootprivatekey", "deviceprivatekey", "pairingrecord", "pairingdata",
            "pairingsecret", "escrowbag", "systembuid", "hostid", "udid", "uniquedeviceid",
            "directoryservicesidentifier", "directoryservicesid", "dspersonid", "dsid", "serialnumber"].contains(normalized)
    }

    public static func shouldInclude(level: String, label: String, message: String) -> Bool {
        // Vapor probes optional dotenv files on startup. Keep actual permission/read errors.
        !(level == "debug" && label == "codes.vapor.application"
            && message.hasPrefix("Could not load .env") && message.contains("No such file or directory"))
    }

    public static func redact(_ message: String) -> String {
        var result = replace(privateKey, in: message, with: "<private key redacted>")
        result = replace(localPath, in: result, with: "<local path>")
        result = replace(bearer, in: result, with: "Bearer <redacted>")
        result = replace(xmlValue, in: result, with: "$1<string><redacted></string>")
        result = replace(header, in: result, with: "$1<redacted>")
        // Replace URLs in reverse order so NSRanges stay valid for Unicode messages.
        for match in url.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            let original = String(result[range])
            let trimmed = original.trimmingCharacters(in: CharacterSet(charactersIn: "),;]}"))
            let suffix = String(original.dropFirst(trimmed.count))
            if var components = URLComponents(string: trimmed), components.host != nil {
                components.user = nil
                components.password = nil
                components.query = nil
                components.fragment = nil
                result.replaceSubrange(range, with: (components.string ?? "<URL redacted>") + suffix)
            } else {
                result.replaceSubrange(range, with: "<URL redacted>")
            }
        }
        result = replace(field, in: result, with: "$1<redacted>")
        result = replace(manifestTicket, in: result, with: "$1<redacted>.plist")
        return replace(email, in: result, with: "<email redacted>")
    }

    public static func report(messages: [String], version: String, build: String,
                              system: String, device: String, capacity: Int, date: Date = Date(), session: String = "本次运行") -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        let header = """
        ssstore \(version) (\(build))
        系统：\(system)
        设备：\(device)
        导出时间：\(formatter.string(from: date))
        日志：\(messages.count) 条（\(session)，最多保留最近 \(capacity) 条）
        """
        let body = messages.isEmpty ? "暂无日志" : messages.joined(separator: "\n\n")
        return redact(header + "\n\n" + body)
    }

    public static func errorDetails(_ error: Error) -> String {
        var current: NSError? = error as NSError
        var parts: [String] = []
        for _ in 0..<4 {
            guard let value = current else { break }
            parts.append("\(value.domain)(\(value.code)): \(value.localizedDescription)")
            if let failingURL = value.userInfo[NSURLErrorFailingURLErrorKey] as? URL {
                parts.append("url=\(failingURL.absoluteString)")
            }
            current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return redact(parts.joined(separator: " | "))
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }
    private static func replace(_ pattern: NSRegularExpression, in text: String, with replacement: String) -> String {
        pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
    }
}


// Access from a serial queue. A partial last record after process termination is ignored.
public struct DiagnosticJournal {
    private let current: URL
    private let previous: URL
    private let limit: Int
    private var count = 0
    public private(set) var lastSession: [String] = []

    public init(directory: URL, limit: Int = 1_048_576) throws {
        self.limit = max(1024, limit)
        current = directory.appendingPathComponent("current.jsonl")
        previous = directory.appendingPathComponent("previous.jsonl")
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if fm.fileExists(atPath: current.path) {
            if fm.fileExists(atPath: previous.path) { try fm.removeItem(at: previous) }
            try fm.moveItem(at: current, to: previous)
        }
        if let data = try? Data(contentsOf: previous) {
            lastSession = data.split(separator: 10).suffix(2000).compactMap {
                try? JSONDecoder().decode(String.self, from: Data($0))
            }
        }
    }

    public mutating func append(_ message: String) throws {
        let safe = DiagnosticLog.redact(message)
        var bytes = try JSONEncoder().encode(String(safe.prefix(4096)))
        bytes.append(10)
        guard bytes.count <= limit else { return }
        if count == 0 || count + bytes.count > limit {
            var retained = Data()
            if count > 0, let old = try? Data(contentsOf: current) {
                let tail = old.suffix(min(limit / 2, limit - bytes.count))
                if let newline = tail.firstIndex(of: 10) { retained.append(contentsOf: tail.suffix(from: newline + 1)) }
            }
            retained.append(bytes)
            try retained.write(to: current, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            count = retained.count
        } else {
            let file = try FileHandle(forWritingTo: current)
            defer { try? file.close() }
            try file.seekToEnd()
            try file.write(contentsOf: bytes)
            count += bytes.count
        }
    }

    public mutating func clear() throws {
        lastSession.removeAll()
        count = 0
        for url in [current, previous] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
