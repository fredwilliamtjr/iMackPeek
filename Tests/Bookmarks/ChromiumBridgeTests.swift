import XCTest
import Foundation
@testable import BookmarkSyncCore

final class ChromiumBridgeTests: XCTestCase {
    private var temporary: URL!
    private var store: ChromiumBridgeStore!
    private var profile: BrowserProfile!
    private let instanceID = "6683B567-2DA2-435F-965F-F74C27DDA55E"
    private var tree: BookmarkTree { BookmarkTree(bar: [BookmarkNode(id: "10", title: "Original", url: "https://example.test")]) }

    override func setUpWithError() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-fixtures-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        store = ChromiumBridgeStore(directory: temporary.appendingPathComponent("bridge"))
        profile = BrowserProfile(id: "chrome:fixture", browser: .chrome, name: "Fixture", directory: temporary)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: temporary) }

    func testPairsUniqueTreeAndRejectsArbitraryProfileOrBrowser() throws {
        let host = ChromiumBridgeHost(store: store)
        let response = try host.handle(message: ChromiumBridgeMessage(instanceID: instanceID, snapshot: tree), browser: .chrome,
                                       candidates: [profile]) { BookmarkSnapshot(profileID: $0.id, tree: self.tree, revision: "file") }
        XCTAssertEqual(response.profileID, profile.id)
        XCTAssertEqual(try store.channel(profileID: profile.id)?.snapshot.tree, tree)
        XCTAssertThrowsError(try host.handle(message: ChromiumBridgeMessage(instanceID: instanceID, profileID: "../../other", snapshot: tree), browser: .chrome, candidates: [profile]) { _ in fatalError() })
        XCTAssertThrowsError(try host.handle(message: ChromiumBridgeMessage(instanceID: instanceID, snapshot: tree), browser: .safari, candidates: [profile]) { _ in fatalError() })
    }

    func testPairingRecognizesSameIDsWhenAccountAndLocalRootsAreEnumeratedInDifferentOrders() throws {
        let extensionTree = BookmarkTree(bar: [BookmarkNode(id: "10", title: "Local", url: "https://local.test"), BookmarkNode(id: "20", title: "Account", url: "https://account.test")])
        let fileTree = BookmarkTree(bar: extensionTree.bar.reversed())
        let response = try ChromiumBridgeHost(store: store).handle(message: ChromiumBridgeMessage(instanceID: instanceID, snapshot: extensionTree), browser: .chrome, candidates: [profile]) {
            BookmarkSnapshot(profileID: $0.id, tree: fileTree, revision: "file")
        }
        XCTAssertEqual(response.profileID, profile.id)
    }

    func testAmbiguousProfilesRequireExplicitSelectionAndExposeNoDirectory() throws {
        let second = BrowserProfile(id: "chrome:second", browser: .chrome, name: "Second", directory: temporary)
        let host = ChromiumBridgeHost(store: store)
        let response = try host.handle(message: ChromiumBridgeMessage(instanceID: instanceID, snapshot: tree), browser: .chrome, candidates: [profile, second]) {
            BookmarkSnapshot(profileID: $0.id, tree: self.tree, revision: "file")
        }
        XCTAssertNil(response.profileID)
        XCTAssertEqual(response.profiles.count, 2)
        let data = try JSONEncoder().encode(response)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("directory"))
        let paired = try host.handle(message: ChromiumBridgeMessage(instanceID: instanceID, profileID: second.id, snapshot: tree), browser: .chrome, candidates: [profile, second]) { _ in fatalError() }
        XCTAssertEqual(paired.profileID, second.id)
    }

    func testRequestAcknowledgementMatchesIDAndInstanceAndWritesPrivateFiles() throws {
        let host = ChromiumBridgeHost(store: store)
        _ = try host.handle(message: ChromiumBridgeMessage(instanceID: instanceID, profileID: profile.id, snapshot: tree), browser: .chrome, candidates: [profile]) { _ in fatalError() }
        let channel = try XCTUnwrap(store.channel(profileID: profile.id))
        let request = ChromiumBridgeWriteRequest(id: UUID().uuidString, profileID: profile.id, instanceID: instanceID, tree: BookmarkTree(), expectedTree: tree)
        try store.saveRequest(request)
        let staleAck = ChromiumBridgeWriteAck(requestID: "wrong-id", idMapping: [:])
        let pending = try host.handle(message: ChromiumBridgeMessage(instanceID: instanceID, snapshot: tree, writeAck: staleAck), browser: .chrome, candidates: [profile]) { _ in fatalError() }
        XCTAssertEqual(pending.write?.id, request.id)
        let otherInstance = try host.handle(message: ChromiumBridgeMessage(instanceID: UUID().uuidString, profileID: profile.id, snapshot: tree), browser: .chrome, candidates: [profile]) { _ in fatalError() }
        XCTAssertNil(otherInstance.write)
        let ack = ChromiumBridgeWriteAck(requestID: request.id, idMapping: ["new":"99"])
        _ = try host.handle(message: ChromiumBridgeMessage(instanceID: instanceID, snapshot: BookmarkTree(), writeAck: ack), browser: .chrome, candidates: [profile]) { _ in fatalError() }
        XCTAssertNil(try store.request(profileID: profile.id))
        XCTAssertEqual(try store.acknowledgement(profileID: profile.id)?.ack.idMapping, ["new":"99"])
        let attributes = try FileManager.default.attributesOfItem(atPath: store.channelURL(profileID: profile.id).path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(channel.snapshot.tree, tree)
    }

    func testExpiredOutboxIsAcknowledgedWithoutApplyingOldDesiredTree() throws {
        let host = ChromiumBridgeHost(store: store)
        _ = try host.handle(message: ChromiumBridgeMessage(instanceID: instanceID, profileID: profile.id, snapshot: tree), browser: .chrome, candidates: [profile]) { _ in fatalError() }
        let request = ChromiumBridgeWriteRequest(id: UUID().uuidString, profileID: profile.id, instanceID: instanceID, tree: BookmarkTree(), expectedTree: tree, createdAt: Date().addingTimeInterval(-60))
        try store.saveRequest(request)
        let response = try host.handle(message: ChromiumBridgeMessage(instanceID: instanceID, snapshot: tree), browser: .chrome, candidates: [profile]) { _ in fatalError() }
        XCTAssertNil(response.write)
        XCTAssertNil(try store.request(profileID: profile.id))
        XCTAssertNotNil(try store.acknowledgement(profileID: profile.id)?.ack.error)
        XCTAssertEqual(try store.channel(profileID: profile.id)?.snapshot.tree, tree)
    }

    func testLegitimateNewInstanceCancelsOldInstancesOutboxInsteadOfExecutingIt() throws {
        let host = ChromiumBridgeHost(store: store)
        _ = try host.handle(message: ChromiumBridgeMessage(instanceID: instanceID, profileID: profile.id, snapshot: tree), browser: .chrome, candidates: [profile]) { _ in fatalError() }
        var oldChannel = try XCTUnwrap(store.channel(profileID: profile.id))
        oldChannel.snapshot.capturedAt = Date().addingTimeInterval(-60)
        try store.saveChannel(oldChannel)
        let request = ChromiumBridgeWriteRequest(id: UUID().uuidString, profileID: profile.id, instanceID: instanceID, tree: BookmarkTree(), expectedTree: tree)
        try store.saveRequest(request)
        let newInstance = UUID().uuidString
        let response = try host.handle(message: ChromiumBridgeMessage(instanceID: newInstance, profileID: profile.id, snapshot: tree), browser: .chrome, candidates: [profile]) { _ in fatalError() }
        XCTAssertNil(response.write)
        XCTAssertNil(try store.request(profileID: profile.id))
        XCTAssertEqual(try store.channel(profileID: profile.id)?.instanceID, newInstance)
        XCTAssertNotNil(try store.acknowledgement(profileID: profile.id)?.ack.error)
    }

    func testAdapterUsesFreshChannelAndRejectsOfflineWriteWithoutTouchingFallback() throws {
        let fallback = FixtureAdapter(profile: profile, tree: tree)
        let adapter = ChromiumBridgeAdapter(profile: profile, backupDirectory: temporary.appendingPathComponent("backups"), fileAdapter: fallback, bridgeDirectory: store.directory, writeTimeout: 0.1)
        XCTAssertEqual(try adapter.read().revision, "file")
        XCTAssertThrowsError(try adapter.write(BookmarkTree(), expectedRevision: "file"))
        let host = ChromiumBridgeHost(store: store)
        _ = try host.handle(message: ChromiumBridgeMessage(instanceID: instanceID, profileID: profile.id, snapshot: tree), browser: .chrome, candidates: [profile]) { _ in fatalError() }
        let fresh = try adapter.read()
        XCTAssertNotEqual(fresh.revision, "file")
        XCTAssertEqual(fresh.tree, tree)
        XCTAssertThrowsError(try adapter.write(BookmarkTree(), expectedRevision: "stale"))
    }

    func testAdapterWaitsForMatchingNativeAckAndKeepsLocalBackup() throws {
        let host = ChromiumBridgeHost(store: store)
        _ = try host.handle(message: ChromiumBridgeMessage(instanceID: instanceID, profileID: profile.id, snapshot: tree), browser: .chrome, candidates: [profile]) { _ in fatalError() }
        let adapter = ChromiumBridgeAdapter(profile: profile, backupDirectory: temporary.appendingPathComponent("backups"), bridgeDirectory: store.directory, writeTimeout: 2)
        let before = try adapter.read()
        let replied = expectation(description: "native helper acknowledged")
        DispatchQueue.global().async {
            defer { replied.fulfill() }
            let deadline = Date().addingTimeInterval(1)
            while Date() < deadline {
                if let request = try? self.store.request(profileID: self.profile.id) {
                    do {
                        let actual = BookmarkTree(bar: [BookmarkNode(id: "99", title: "New", url: "https://new.test")])
                        _ = try host.handle(message: ChromiumBridgeMessage(instanceID: self.instanceID, snapshot: actual,
                            writeAck: ChromiumBridgeWriteAck(requestID: request.id, idMapping: ["new":"99"])), browser: .chrome, candidates: [self.profile]) { _ in fatalError() }
                    } catch { XCTFail(error.localizedDescription) }
                    return
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
            XCTFail("The app did not enqueue a native write")
        }
        let desired = BookmarkTree(bar: [BookmarkNode(id: "new", title: "New", url: "https://new.test")])
        let result = try adapter.write(desired, expectedRevision: before.revision)
        XCTAssertEqual(result.idMapping, ["new":"99"])
        XCTAssertEqual(result.snapshot.tree.bar[0].id, "99")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: temporary.appendingPathComponent("backups"), includingPropertiesForKeys: nil).count, 1)
        wait(for: [replied], timeout: 2)
    }

    func testNativeResponsesRespectChromeOneMegabyteLimit() throws {
        XCTAssertThrowsError(try ChromiumNativeFraming.encode(Data(repeating: 65, count: 1_048_577)))
        let nodes = (0..<735).map { BookmarkNode(id: String($0 + 10), title: "Favorito de validação \($0)", url: "https://example.test/validacao/documentacao/\($0)") }
        let folders = (0..<142).map { index in BookmarkNode(id: String(index + 10_000), title: "Pasta \(index)", children: nodes.enumerated().filter { $0.offset % 142 == index }.map(\.element)) }
        let tree = BookmarkTree(bar: folders)
        let request = ChromiumBridgeWriteRequest(id: UUID().uuidString, profileID: "chrome:fixture", instanceID: instanceID, tree: tree, expectedTree: tree)
        let encoded = try JSONEncoder().encode(ChromiumBridgeResponse(write: request))
        XCTAssertLessThan(encoded.count, 1_048_576)
        XCTAssertFalse(try ChromiumNativeFraming.encode(encoded).isEmpty)
    }

    func testNativeFramingHandlesPartialReadsAndRejectsOversizedMessages() throws {
        let payload = Data("{\"command\":\"poll\"}".utf8)
        let frame = try ChromiumNativeFraming.encode(payload)
        var chunks = Array(frame).map { Data([$0]) }
        let decoded = try ChromiumNativeFraming.read { _ in chunks.isEmpty ? Data() : chunks.removeFirst() }
        XCTAssertEqual(decoded, payload)
        XCTAssertThrowsError(try ChromiumNativeFraming.read { _ in Data([0xff,0xff,0xff,0x7f]) })
        XCTAssertNil(try ChromiumNativeFraming.read { _ in Data() })
    }
}

private struct FixtureAdapter: BookmarkBrowserAdapter {
    let profile: BrowserProfile
    let tree: BookmarkTree
    func read() throws -> BookmarkSnapshot { BookmarkSnapshot(profileID: profile.id, tree: tree, revision: "file") }
    func write(_ tree: BookmarkTree, expectedRevision: String) throws -> BookmarkWriteResult { throw BookmarkAccessError.unavailable("Fallback nunca deve gravar.") }
}
