import Foundation

enum AuthenticationRoute {
    static func logAddress(_ url: URL) -> String {
        guard normalized(url.absoluteString) != nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host else { return "<redacted>" }
        return host + components.percentEncodedPath
    }

    static func normalized(_ value: String, relativeTo base: URL? = nil) -> URL? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let resolved = URL(string: value, relativeTo: base)?.absoluteURL,
              let components = URLComponents(url: resolved, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https", let host = components.host?.lowercased(),
              components.user == nil, components.password == nil, components.fragment == nil,
              components.port == nil || components.port == 443 else { return nil }

        let path = components.percentEncodedPath
        let legacy = "/WebObjects/MZFinance.woa/wa/authenticate"
        let native = "/auth/v1/native"
        if host == "buy.itunes.apple.com" || host.range(of: #"^p[0-9]+-buy[.]itunes[.]apple[.]com$"#, options: .regularExpression) != nil {
            guard path == legacy || path == legacy + "/" else { return nil }
        } else if host == "auth.itunes.apple.com" {
            guard [native, native + "/", native + "/fast", native + "/fast/"].contains(path) else { return nil }
        } else {
            return nil
        }
        return components.url
    }
}

public enum StoreVerificationCode {
    public struct Rejected: LocalizedError {
        public var errorDescription: String? { "验证码无效或已过期，请输入新的验证码。" }
    }

    public static func normalized(_ input: String) -> String? {
        let digits = input.filter { !$0.isWhitespace }
        guard digits.utf8.count == 6, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return digits
    }

    static func rejected(_ response: [String: Any], submitted: Bool) -> Bool {
        guard submitted else { return false }
        let failure = response["failureType"]
        if failure as? String == "5005" || failure as? Int == 5005 { return true }
        guard failure == nil || failure as? String == "" else { return false }
        return response["customerMessage"] as? String == "MZFinance.BadLogin.Configurator_message"
    }
}
