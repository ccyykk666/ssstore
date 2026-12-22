import Foundation

enum WidgetCounts {
    static var location: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.dev.personal.ssstore")?
            .appendingPathComponent("update-count")
    }
}
