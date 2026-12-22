import XCTest
@testable import UpdateCore

final class InstallationChangeTests: XCTestCase {
    func testChanges() {
        let app = InstalledApp(bundleID: "app", name: "App", version: "1", build: "2")
        var next = app
        next.build = "3"
        XCTAssertEqual(InstallationChange.compare([app], [next]).first?.after, "1 (3)")
        next.build = nil
        XCTAssertTrue(InstallationChange.compare([app], [next]).isEmpty)
        next.version = "2"
        XCTAssertEqual(InstallationChange.compare([app], [next]).first?.before, "1")
        XCTAssertNil(InstallationChange.compare([], [app]).first?.before)
        XCTAssertEqual(InstallationChange.compare([app], []).first?.before, "1")
        next.isSystem = true
        XCTAssertTrue(InstallationChange.compare([], [next]).isEmpty)
    }
}
