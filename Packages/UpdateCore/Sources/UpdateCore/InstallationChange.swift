import Foundation

public struct InstallationChange: Codable, Equatable, Sendable {
    public let date: Date
    public let bundleID: String
    public let name: String
    public let before: String?
    public let after: String?

    public static func compare(_ previous: [InstalledApp], _ current: [InstalledApp], date: Date = Date()) -> [Self] {
        func index(_ apps: [InstalledApp]) -> [String: InstalledApp] {
            Dictionary(apps.filter { !$0.isSystem }.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        }
        let old = index(previous), new = index(current)
        return Set(old.keys).union(new.keys).sorted().compactMap { id in
            let a = old[id], b = new[id]
            guard let app = b ?? a else { return nil }
            let buildChanged = a?.build != nil && b?.build != nil && a?.build != b?.build
            if a != nil && b != nil {
                guard let first = a?.version, let last = b?.version, first != last || buildChanged else { return nil }
            }
            func label(_ item: InstalledApp) -> String {
                let version = item.version ?? "未知"
                if a?.version == b?.version, let build = item.build { return "\(version) (\(build))" }
                return version
            }
            return Self(date: date, bundleID: id, name: app.name, before: a.map(label), after: b.map(label))
        }
    }
}
