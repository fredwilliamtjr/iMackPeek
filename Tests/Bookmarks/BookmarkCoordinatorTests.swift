import XCTest
@testable import BookmarkSyncCore

final class BookmarkCoordinatorTests: XCTestCase {
    func testPreviewNeverWritesAndSourceAppliesDirectlyToRoot() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let chrome = BrowserProfile(id: "chrome", browser: .chrome, name: "Default", directory: directory)
        let safari = BrowserProfile(id: "safari", browser: .safari, name: "Safari", directory: directory)
        let source = MemoryBookmarkAdapter(profile: chrome, tree: BookmarkTree(bar: [BookmarkNode(id: "1", title: "Meu link", url: "https://example.com")]))
        let target = MemoryBookmarkAdapter(profile: safari, tree: BookmarkTree())
        let coordinator = BookmarkCoordinator(storageDirectory: directory) { profile, _ in
            profile.id == chrome.id ? source : target
        }
        let preview = try await coordinator.preparePreview(profiles: [chrome, safari], mode: .source, sourceProfileID: chrome.id)
        XCTAssertEqual(target.writes, 0)
        XCTAssertEqual(preview.changes.first { $0.id == safari.id }?.afterCount, 1)
        _ = try await coordinator.applyPreview(id: preview.id)
        XCTAssertEqual(target.snapshot.tree.bar.map(\.title), ["Meu link"])
        XCTAssertEqual(target.snapshot.tree.bar.first?.url, "https://example.com")
        XCTAssertEqual(source.writes, 0)
        let restored = try await coordinator.restore()
        XCTAssertTrue(restored.settings.enabled)
        XCTAssertNotNil(restored.state)
        _ = try await coordinator.synchronize(profiles: [chrome, safari])
        XCTAssertEqual(target.writes, 1, "An unchanged cycle must not rewrite the browser")
    }

    func testUnavailableDestinationIsRetriedWithoutLosingSuccessfulDestination() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let profiles = [BrowserKind.chrome, .safari, .firefox].map {
            BrowserProfile(id: $0.rawValue, browser: $0, name: "Default", directory: directory)
        }
        let source = MemoryBookmarkAdapter(profile: profiles[0], tree: BookmarkTree(bar: [BookmarkNode(id: "1", title: "Link", url: "https://example.org")]))
        let safari = MemoryBookmarkAdapter(profile: profiles[1], tree: BookmarkTree())
        let firefox = MemoryBookmarkAdapter(profile: profiles[2], tree: BookmarkTree())
        firefox.blockWrite = true
        let adapters = [profiles[0].id: source, profiles[1].id: safari, profiles[2].id: firefox]
        let coordinator = BookmarkCoordinator(storageDirectory: directory) { profile, _ in adapters[profile.id]! }
        let preview = try await coordinator.preparePreview(profiles: profiles, mode: .source, sourceProfileID: profiles[0].id)
        let first = try await coordinator.applyPreview(id: preview.id)
        XCTAssertTrue(first.hasPending)
        XCTAssertEqual(safari.writes, 1)
        XCTAssertEqual(firefox.writes, 0)
        firefox.blockWrite = false
        let second = try await coordinator.synchronize(profiles: profiles)
        XCTAssertFalse(second.hasPending)
        XCTAssertEqual(safari.writes, 1)
        XCTAssertEqual(firefox.snapshot.tree.bar.first?.title, "Link")
    }

    func testChangedBrowserInvalidatesPreviewBeforeAnyWrite() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let profiles = [BrowserKind.chrome, .safari].map { BrowserProfile(id: $0.rawValue, browser: $0, name: "Default", directory: directory) }
        let adapters = profiles.map { MemoryBookmarkAdapter(profile: $0, tree: BookmarkTree()) }
        let coordinator = BookmarkCoordinator(storageDirectory: directory) { profile, _ in adapters.first { $0.profile.id == profile.id }! }
        let preview = try await coordinator.preparePreview(profiles: profiles, mode: .merge, sourceProfileID: "")
        adapters[0].snapshot.revision = "external-change"
        do {
            _ = try await coordinator.applyPreview(id: preview.id)
            XCTFail("A stale preview must be rejected")
        } catch { XCTAssertTrue(error.localizedDescription.contains("mudaram")) }
        XCTAssertEqual(adapters.map(\.writes), [0, 0])
    }
    func testSourceReplacesSafariDefaultsWithoutReimportingThem() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let profiles = [BrowserKind.chrome, .safari].map { BrowserProfile(id: $0.rawValue, browser: $0, name: "Default", directory: directory) }
        let source = MemoryBookmarkAdapter(profile: profiles[0], tree: BookmarkTree(bar: [BookmarkNode(id: "chrome-1", title: "Meu link", url: "https://mine")]))
        let safari = MemoryBookmarkAdapter(profile: profiles[1], tree: BookmarkTree(bar: [BookmarkNode(id: "default-apple", title: "Apple", url: "https://apple.com"), BookmarkNode(id: "default-folder", title: "Sites", children: [BookmarkNode(id: "default-wiki", title: "Wiki", url: "https://wikipedia.org")])], other: [BookmarkNode(id: "default-other", title: "Outro", url: "https://other")]))
        safari.remapWrites = true
        let coordinator = BookmarkCoordinator(storageDirectory: directory) { profile, _ in profile.id == profiles[0].id ? source : safari }
        let preview = try await coordinator.preparePreview(profiles: profiles, mode: .source, sourceProfileID: profiles[0].id)
        _ = try await coordinator.applyPreview(id: preview.id)
        for _ in 0..<3 { _ = try await coordinator.synchronize(profiles: profiles) }
        XCTAssertEqual(safari.snapshot.tree.bar.map(\.url), ["https://mine"])
        XCTAssertTrue(safari.snapshot.tree.other.isEmpty)
        XCTAssertEqual(safari.writes, 1)
        XCTAssertEqual(source.writes, 0)
        let session = try await coordinator.restore()
        XCTAssertEqual(session.state?.canonicalTree.bar.count, 1)
        XCTAssertEqual(session.state?.profiles["safari"]?.lastAcknowledgedSnapshot, safari.snapshot)
    }

    func testPartialAcknowledgementSurvivesRestartWithNativeMappingsAndUnavailablePeer() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let profiles = [BrowserKind.chrome, .safari, .firefox].map { BrowserProfile(id: $0.rawValue, browser: $0, name: "Default", directory: directory) }
        let source = MemoryBookmarkAdapter(profile: profiles[0], tree: BookmarkTree(bar: [BookmarkNode(id: "source", title: "Link", url: "https://source")]))
        let safari = MemoryBookmarkAdapter(profile: profiles[1], tree: BookmarkTree(bar: [BookmarkNode(id: "default", title: "Default", url: "https://default")]))
        let firefox = MemoryBookmarkAdapter(profile: profiles[2], tree: BookmarkTree())
        safari.remapWrites = true
        firefox.remapWrites = true
        firefox.blockWrite = true
        let clients = [profiles[0].id: source, profiles[1].id: safari, profiles[2].id: firefox]
        let coordinator = BookmarkCoordinator(storageDirectory: directory) { profile, _ in clients[profile.id]! }
        let preview = try await coordinator.preparePreview(profiles: profiles, mode: .source, sourceProfileID: profiles[0].id)
        let initial = try await coordinator.applyPreview(id: preview.id)
        XCTAssertTrue(initial.hasPending)
        let acknowledged = try await coordinator.restore().state!.profiles["safari"]!.lastAcknowledgedSnapshot
        safari.blockRead = true
        let restarted = BookmarkCoordinator(storageDirectory: directory) { profile, _ in clients[profile.id]! }
        let blocked = try await restarted.synchronize(profiles: profiles)
        XCTAssertTrue(blocked.hasPending)
        let restored = try await restarted.restore()
        XCTAssertEqual(restored.state!.profiles["safari"]!.lastAcknowledgedSnapshot, acknowledged)
        safari.blockRead = false
        firefox.blockWrite = false
        let complete = try await restarted.synchronize(profiles: profiles)
        XCTAssertFalse(complete.hasPending)
        for _ in 0..<3 { _ = try await restarted.synchronize(profiles: profiles) }
        XCTAssertEqual(source.writes, 0)
        XCTAssertEqual(safari.writes, 1)
        XCTAssertEqual(firefox.writes, 1)
    }

    func testDeletionWhilePeerIsUnavailableDoesNotResurrectAfterRestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let profiles = [BrowserKind.chrome, .safari].map { BrowserProfile(id: $0.rawValue, browser: $0, name: "Default", directory: directory) }
        let chrome = MemoryBookmarkAdapter(profile: profiles[0], tree: BookmarkTree(bar: [BookmarkNode(id: "one", title: "Link", url: "https://one")]))
        let safari = MemoryBookmarkAdapter(profile: profiles[1], tree: BookmarkTree())
        safari.remapWrites = true
        let coordinator = BookmarkCoordinator(storageDirectory: directory) { profile, _ in profile.id == profiles[0].id ? chrome : safari }
        let preview = try await coordinator.preparePreview(profiles: profiles, mode: .merge, sourceProfileID: "")
        _ = try await coordinator.applyPreview(id: preview.id)
        chrome.snapshot.tree.bar = []
        chrome.snapshot.revision = "local-delete"
        safari.blockWrite = true
        let blocked = try await coordinator.synchronize(profiles: profiles)
        XCTAssertTrue(blocked.hasPending)
        let deletedSession = try await coordinator.restore()
        XCTAssertTrue(deletedSession.state!.canonicalTree.bar.isEmpty)
        // The unavailable browser's own sync can recreate its native identity.
        safari.snapshot.tree.bar[0].id = "externally-remapped-native-id"
        safari.snapshot.revision = "external-id-replacement"
        let restarted = BookmarkCoordinator(storageDirectory: directory) { profile, _ in profile.id == profiles[0].id ? chrome : safari }
        _ = try await restarted.synchronize(profiles: profiles)
        XCTAssertTrue(chrome.snapshot.tree.bar.isEmpty)
        safari.blockWrite = false
        _ = try await restarted.synchronize(profiles: profiles)
        XCTAssertTrue(safari.snapshot.tree.bar.isEmpty)
        let finalSession = try await restarted.restore()
        XCTAssertTrue(finalSession.state!.canonicalTree.bar.isEmpty)
        _ = try await restarted.synchronize(profiles: profiles)
        XCTAssertEqual(chrome.writes, 0)
        XCTAssertEqual(safari.writes, 2)
    }

}

private final class MemoryBookmarkAdapter: BookmarkBrowserAdapter {
    let profile: BrowserProfile
    var snapshot: BookmarkSnapshot
    var writes = 0
    var blockWrite = false
    var blockRead = false
    var remapWrites = false

    init(profile: BrowserProfile, tree: BookmarkTree) {
        self.profile = profile
        snapshot = BookmarkSnapshot(profileID: profile.id, tree: tree, revision: "initial")
    }

    func read() throws -> BookmarkSnapshot {
        if blockRead { throw BookmarkAccessError.unavailable("Perfil temporariamente indisponível.") }
        return snapshot
    }

    func write(_ tree: BookmarkTree, expectedRevision: String) throws -> BookmarkWriteResult {
        if blockWrite { throw BookmarkAccessError.browserRunning(profile.displayName) }
        guard snapshot.revision == expectedRevision else { throw BookmarkAccessError.changedDuringSync }
        writes += 1
        var mapping: [String: String] = [:]
        func native(_ source: [BookmarkNode]) -> [BookmarkNode] {
            source.map { node in
                let id = remapWrites ? "native-\(profile.id)-\(node.id)" : node.id
                mapping[node.id] = id
                return BookmarkNode(id: id, title: node.title, url: node.url, children: native(node.children))
            }
        }
        let written = BookmarkTree(bar: native(tree.bar), other: native(tree.other))
        snapshot = BookmarkSnapshot(profileID: profile.id, tree: written, revision: "write-\(writes)")
        return BookmarkWriteResult(snapshot: snapshot, idMapping: mapping)
    }
}
