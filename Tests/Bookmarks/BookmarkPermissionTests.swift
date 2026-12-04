import XCTest
@testable import BookmarkSyncCore

final class BookmarkPermissionTests: XCTestCase {
    func testDeniedBrowserOffersAccessGuidanceButMissingDataDoesNot() {
        let root = URL(fileURLWithPath: "/tmp/imackpeek-permission-fixture")
        let denied = BrowserProfile(id: "safari", browser: .safari, name: "Padrão", directory: root,
                                    discoveryIssue: "Acesso bloqueado", accessIssue: .permissionDenied)
        let missing = BrowserProfile(id: "firefox", browser: .firefox, name: "Padrão", directory: root,
                                     discoveryIssue: "Dados ausentes")
        XCTAssertTrue(BookmarkPermissions.needsGuidance(profiles: [denied, missing], selectedIDs: [denied.id]))
        XCTAssertFalse(BookmarkPermissions.needsGuidance(profiles: [denied, missing], selectedIDs: [missing.id]))
        XCTAssertFalse(BookmarkPermissions.needsGuidance(profiles: [denied, missing], selectedIDs: []))
    }

    func testDiscoveryCarriesPermissionReasonForTheAppInsteadOfInferringFromText() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let safari = root.appendingPathComponent("Library/Safari")
        try FileManager.default.createDirectory(at: safari, withIntermediateDirectories: true)
        var reader = BrowserProfileDiscovery.Reader.live
        reader.checkReadable = { _ in throw NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)) }
        reader.fileExists = { url in url.path == safari.path || url.path == safari.appendingPathComponent("Bookmarks.plist").path }
        let profiles = BrowserProfileDiscovery.discover(home: root, applicationsRoot: root.appendingPathComponent("Applications"), reader: reader)
        XCTAssertEqual(profiles.first?.accessIssue, .permissionDenied)
    }

    func testSettingsLinkTargetsFullDiskAccessOnSupportedMacOS() {
        let url = BookmarkPermissions.settingsURL
        XCTAssertEqual(url.scheme, "x-apple.systempreferences")
        XCTAssertEqual(url.query, "Privacy_AllFiles")
        XCTAssertTrue(url.absoluteString.contains("com.apple.settings.PrivacySecurity.extension"))
    }
}

extension BookmarkPermissionTests {
    func testPersistedUnavailableSelectionResolvesAfterRestart() {
        let root = URL(fileURLWithPath: "/tmp/imackpeek-selection")
        let old = "chrome:unavailable:" + root.path
        let real = BrowserProfile(id: "chrome:Default", browser: .chrome, name: "Default", directory: root)
        let result = BookmarkPermissions.resolveSelection(profiles: [real], selectedIDs: [old], sourceID: old)
        XCTAssertEqual(result.selectedIDs, [real.id])
        XCTAssertEqual(result.sourceID, real.id)
    }

    func testAmbiguousUnavailableSelectionRequiresExplicitChoice() {
        let root = URL(fileURLWithPath: "/tmp/imackpeek-selection")
        let old = "chrome:unavailable:" + root.path
        let profiles = ["Default", "Profile 1"].map {
            BrowserProfile(id: "chrome:" + $0, browser: .chrome, name: $0, directory: root.appendingPathComponent($0))
        }
        let result = BookmarkPermissions.resolveSelection(profiles: profiles, selectedIDs: [old], sourceID: old)
        XCTAssertTrue(result.selectedIDs.isEmpty)
        XCTAssertEqual(result.sourceID, "")
    }

    func testStillBlockedAndRealSelectionsRemainUnchanged() {
        let root = URL(fileURLWithPath: "/tmp/imackpeek-selection")
        let blocked = BrowserProfile(id: "chrome:unavailable:" + root.path, browser: .chrome, name: "Chrome", directory: root,
                                     discoveryIssue: "Bloqueado", accessIssue: .permissionDenied)
        let real = BrowserProfile(id: "safari", browser: .safari, name: "Safari", directory: root)
        let result = BookmarkPermissions.resolveSelection(profiles: [blocked, real], selectedIDs: [blocked.id, real.id], sourceID: blocked.id)
        XCTAssertEqual(result.selectedIDs, [blocked.id, real.id])
        XCTAssertEqual(result.sourceID, blocked.id)
    }
}
