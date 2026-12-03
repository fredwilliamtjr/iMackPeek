import XCTest
@testable import BookmarkSyncCore

final class BookmarkEngineTests: XCTestCase {
    private func link(_ id: String, _ title: String, _ url: String) -> BookmarkNode {
        BookmarkNode(id: id, title: title, url: url)
    }
    private func folder(_ id: String, _ title: String, _ children: [BookmarkNode]) -> BookmarkNode {
        BookmarkNode(id: id, title: title, children: children)
    }
    private func snapshot(_ profile: String, _ bar: [BookmarkNode], _ other: [BookmarkNode] = []) -> BookmarkSnapshot {
        BookmarkSnapshot(profileID: profile, tree: BookmarkTree(bar: bar, other: other), revision: UUID().uuidString)
    }
    private func acknowledgeAll(_ state: BookmarkSyncState) throws -> BookmarkSyncState {
        var result = state
        for profile in state.profiles.keys.sorted() {
            let tree = try BookmarkEngine.desiredTree(for: profile, state: result)
            result = try BookmarkEngine.acknowledge(profileID: profile,
                writeResult: BookmarkWriteResult(snapshot: BookmarkSnapshot(profileID: profile, tree: tree, revision: UUID().uuidString), idMapping: [:]), state: result)
        }
        return result
    }
    private func baseline(_ profile: String, _ state: BookmarkSyncState) -> BookmarkSnapshot {
        state.profiles[profile]!.lastAcknowledgedSnapshot
    }

    func testMergeUsesBothRootsWithoutWrapperAndMergesFoldersRecursively() throws {
        let a = snapshot("a", [folder("af", "Trabalho", [link("al", "Um", "https://one")])], [link("ao", "Outro", "https://other")])
        let b = snapshot("b", [folder("bf", "Trabalho", [link("bl", "Dois", "https://two")])])
        let state = try BookmarkEngine.initialize(snapshots: [a, b])
        XCTAssertEqual(state.canonicalTree.bar.map(\.title), ["Trabalho"])
        XCTAssertEqual(state.canonicalTree.bar[0].children.map(\.url), ["https://one", "https://two"])
        XCTAssertEqual(state.canonicalTree.other.map(\.url), ["https://other"])
    }

    func testMergeCollapsesSameURLOnlyWithinSameFolderAndPreservesQuery() throws {
        let a = snapshot("a", [link("a1", "Primeiro", "https://site?q=1"), folder("af", "Pasta", [link("a2", "Dentro", "https://site?q=1")])])
        let b = snapshot("b", [link("b1", "Duplicado", "https://site?q=1"), link("b2", "Consulta", "https://site?q=2")])
        let state = try BookmarkEngine.initialize(snapshots: [a, b])
        XCTAssertEqual(state.canonicalTree.bar.count, 3)
        XCTAssertEqual(state.canonicalTree.bar[1].children.count, 1)
        XCTAssertEqual(state.profiles["a"]!.nativeToCanonical["a1"], state.profiles["b"]!.nativeToCanonical["b1"])
    }

    func testSourceModeCopiesExactRootLayoutAndContents() throws {
        let source = snapshot("source", [link("s", "Fonte", "https://source")], [folder("f", "Arquivo", [])])
        let state = try BookmarkEngine.initialize(snapshots: [snapshot("a", [link("a", "Antigo", "https://old")]), source], sourceProfileID: "source")
        XCTAssertEqual(state.canonicalTree.bar.map(\.url), ["https://source"])
        XCTAssertEqual(state.canonicalTree.other.map(\.title), ["Arquivo"])
        XCTAssertEqual(try BookmarkEngine.desiredTree(for: "source", state: state).bar[0].id, "s")
    }

    func testRenameAndURLEditPropagateWithStableIdentity() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [link("a1", "Antes", "https://old")]), snapshot("b", [])]))
        var changed = baseline("a", state)
        changed.tree.bar[0].title = "Depois"
        changed.tree.bar[0].url = "https://new?q=1"
        let updated = try BookmarkEngine.reconcile(snapshots: [changed, baseline("b", state)], state: state)
        XCTAssertEqual(updated.canonicalTree.bar[0].id, state.canonicalTree.bar[0].id)
        XCTAssertEqual(try BookmarkEngine.desiredTree(for: "b", state: updated).bar[0].title, "Depois")
        XCTAssertEqual(updated.canonicalTree.bar[0].url, "https://new?q=1")
    }

    func testMoveBetweenFoldersAndRootsDoesNotDuplicate() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [folder("f", "Pasta", [link("l", "Link", "https://one")])]), snapshot("b", [])]))
        var changed = baseline("a", state)
        let moved = changed.tree.bar[0].children.removeFirst()
        changed.tree.other.append(moved)
        let updated = try BookmarkEngine.reconcile(snapshots: [changed], state: state)
        XCTAssertTrue(updated.canonicalTree.bar[0].children.isEmpty)
        XCTAssertEqual(updated.canonicalTree.other.map(\.id), [state.canonicalTree.bar[0].children[0].id])
    }

    func testDeletionIsNotResurrectedByUnchangedPeerOrRepeatedPass() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [link("l", "Link", "https://one")]), snapshot("b", [])]))
        var changed = baseline("a", state)
        changed.tree.bar = []
        let updated = try BookmarkEngine.reconcile(snapshots: [changed, baseline("b", state)], state: state)
        XCTAssertTrue(updated.canonicalTree.bar.isEmpty)
        let repeated = try BookmarkEngine.reconcile(snapshots: [changed, baseline("b", state)], state: updated)
        XCTAssertTrue(repeated.canonicalTree.bar.isEmpty)
        XCTAssertEqual(repeated, updated)
    }

    func testFolderDeletionRemovesDescendants() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [folder("f", "Pasta", [link("l", "Link", "https://one")])]), snapshot("b", [])]))
        var changed = baseline("a", state)
        changed.tree.bar = []
        XCTAssertTrue(try BookmarkEngine.reconcile(snapshots: [changed], state: state).canonicalTree.bar.isEmpty)
    }

    func testUnavailableProfileIsNotAnEmptyTree() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [link("l", "Link", "https://one")]), snapshot("b", [])]))
        XCTAssertEqual(try BookmarkEngine.reconcile(snapshots: [], state: state), state)
        XCTAssertEqual(try BookmarkEngine.reconcile(snapshots: [baseline("a", state)], state: state), state)
    }

    func testNoOpCyclesPreserveIDsAndState() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [link("l", "Link", "https://one")]), snapshot("b", [])]))
        var result = state
        for _ in 0..<5 {
            result = try BookmarkEngine.reconcile(snapshots: [baseline("a", result), baseline("b", result)], state: result)
            XCTAssertEqual(result, state)
        }
    }

    func testWriteResultTranslatesRequestedIDsAndPreservesAcknowledgedSnapshot() throws {
        let state = try BookmarkEngine.initialize(snapshots: [snapshot("a", [link("l", "Link", "https://one")]), snapshot("b", [])])
        var desired = try BookmarkEngine.desiredTree(for: "b", state: state)
        let requested = desired.bar[0].id
        desired.bar[0].id = "native-42"
        let written = BookmarkSnapshot(profileID: "b", tree: desired, revision: "written")
        let result = try BookmarkEngine.acknowledge(profileID: "b", writeResult: BookmarkWriteResult(snapshot: written, idMapping: [requested: "native-42"]), state: state)
        XCTAssertEqual(result.profiles["b"]!.lastAcknowledgedSnapshot, written)
        XCTAssertEqual(result.profiles["b"]!.nativeToCanonical["native-42"], state.canonicalTree.bar[0].id)
        XCTAssertEqual(try BookmarkEngine.desiredTree(for: "b", state: result).bar[0].id, "native-42")
        XCTAssertEqual(try BookmarkEngine.reconcile(snapshots: [written], state: result), result)
    }

    func testConcurrentChangesToDifferentNodesAreCombined() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [link("1", "Um", "https://one"), link("2", "Dois", "https://two")]), snapshot("b", [])]))
        var a = baseline("a", state)
        var b = baseline("b", state)
        a.tree.bar[0].title = "Um novo"
        b.tree.bar[1].title = "Dois novo"
        let result = try BookmarkEngine.reconcile(snapshots: [a, b], state: state)
        XCTAssertEqual(result.canonicalTree.bar.map(\.title), ["Um novo", "Dois novo"])
    }

    func testConcurrentConflictingTitlesFailWithoutChangingInputState() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [link("1", "Um", "https://one")]), snapshot("b", [])]))
        var a = baseline("a", state)
        var b = baseline("b", state)
        a.tree.bar[0].title = "Nome A"
        b.tree.bar[0].title = "Nome B"
        XCTAssertThrowsError(try BookmarkEngine.reconcile(snapshots: [a, b], state: state))
        XCTAssertEqual(state.canonicalTree.bar[0].title, "Um")
    }

    func testDeleteVersusConcurrentEditFails() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [link("1", "Um", "https://one")]), snapshot("b", [])]))
        var a = baseline("a", state)
        var b = baseline("b", state)
        a.tree.bar = []
        b.tree.bar[0].title = "Editado"
        XCTAssertThrowsError(try BookmarkEngine.reconcile(snapshots: [a, b], state: state))
    }

    func testDeletingFolderVersusEditingDescendantFails() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [folder("f", "Pasta", [link("1", "Um", "https://one")])]), snapshot("b", [])]))
        var a = baseline("a", state)
        var b = baseline("b", state)
        a.tree.bar = []
        b.tree.bar[0].children[0].title = "Editado"
        XCTAssertThrowsError(try BookmarkEngine.reconcile(snapshots: [a, b], state: state))
    }

    func testReorderingPropagatesWithoutChangingIdentity() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [link("1", "Um", "https://one"), link("2", "Dois", "https://two"), link("3", "Três", "https://three")]), snapshot("b", [])]))
        var changed = baseline("a", state)
        changed.tree.bar.reverse()
        let result = try BookmarkEngine.reconcile(snapshots: [changed], state: state)
        XCTAssertEqual(result.canonicalTree.bar.map(\.id), state.canonicalTree.bar.map(\.id).reversed())
    }

    func testConcurrentAdditionsAndRepeatedPendingPassDoNotDuplicate() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", []), snapshot("b", [])]))
        var a = baseline("a", state)
        var b = baseline("b", state)
        a.tree.bar = [link("new-a", "Novo A", "https://a")]
        b.tree.bar = [link("new-b", "Novo B", "https://b")]
        let result = try BookmarkEngine.reconcile(snapshots: [a, b], state: state)
        XCTAssertEqual(Set(result.canonicalTree.bar.compactMap(\.url)), ["https://a", "https://b"])
        XCTAssertEqual(try BookmarkEngine.reconcile(snapshots: [a, b], state: result), result)
        XCTAssertEqual(result.profiles["a"]!.lastAcknowledgedSnapshot, state.profiles["a"]!.lastAcknowledgedSnapshot)
    }

    func testCodableRoundTripRetainsBaselinesAndMappings() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [link("1", "Um", "https://one")]), snapshot("b", [])]))
        let restored = try JSONDecoder().decode(BookmarkSyncState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(restored, state)
        XCTAssertEqual(try BookmarkEngine.reconcile(snapshots: [baseline("a", restored)], state: restored), state)
    }

    func testRejectsEmptyInitializationUnknownSourceAndNewProfiles() throws {
        XCTAssertThrowsError(try BookmarkEngine.initialize(snapshots: []))
        XCTAssertThrowsError(try BookmarkEngine.initialize(snapshots: [snapshot("a", [])], sourceProfileID: "missing"))
        let state = try BookmarkEngine.initialize(snapshots: [snapshot("a", [])])
        XCTAssertThrowsError(try BookmarkEngine.reconcile(snapshots: [snapshot("new", [])], state: state))
    }
    func testSourceModePreservesIntentionalDuplicateURLsAndSameNamedFolders() throws {
        let source = snapshot("source", [link("1", "Um", "https://one"), link("2", "Outro título", "https://one"), folder("f1", "Pasta", []), folder("f2", "Pasta", [])])
        let state = try BookmarkEngine.initialize(snapshots: [source], sourceProfileID: "source")
        XCTAssertEqual(try BookmarkEngine.desiredTree(for: "source", state: state), source.tree)
    }

    func testFolderDeletionVersusConcurrentMoveOfDescendantFailsInEitherProfileOrder() throws {
        for deletingProfile in ["a", "b"] {
            let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [folder("f", "Pasta", [link("1", "Um", "https://one")])]), snapshot("b", [])]))
            var deleting = baseline(deletingProfile, state)
            var moving = baseline(deletingProfile == "a" ? "b" : "a", state)
            deleting.tree.bar = []
            moving.tree.other.append(moving.tree.bar[0].children.removeFirst())
            XCTAssertThrowsError(try BookmarkEngine.reconcile(snapshots: [deleting, moving], state: state))
        }
    }

    func testConcurrentConflictingReordersFail() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [link("1", "Um", "https://one"), link("2", "Dois", "https://two"), link("3", "Três", "https://three")]), snapshot("b", [])]))
        var a = baseline("a", state)
        var b = baseline("b", state)
        a.tree.bar.reverse()
        b.tree.bar.swapAt(0, 1)
        XCTAssertThrowsError(try BookmarkEngine.reconcile(snapshots: [a, b], state: state))
    }

    func testConflictingFolderMovesCannotCreateCycle() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [folder("f1", "Um", []), folder("f2", "Dois", [])]), snapshot("b", [])]))
        var a = baseline("a", state)
        var b = baseline("b", state)
        let first = a.tree.bar.removeFirst()
        a.tree.bar[0].children.append(first)
        let last = b.tree.bar.removeLast()
        b.tree.bar[0].children.append(last)
        XCTAssertThrowsError(try BookmarkEngine.reconcile(snapshots: [a, b], state: state))
    }

    func testFailedAcknowledgementDoesNotAdvanceBaseline() throws {
        let state = try BookmarkEngine.initialize(snapshots: [snapshot("a", [link("1", "Um", "https://one")])])
        let invalid = snapshot("a", [])
        XCTAssertThrowsError(try BookmarkEngine.acknowledge(profileID: "a", writeResult: BookmarkWriteResult(snapshot: invalid, idMapping: [:]), state: state))
        XCTAssertEqual(state.profiles["a"]!.lastAcknowledgedSnapshot.tree.bar.count, 1)
    }

    func testPendingLocalChangesSurvivePeerAcknowledgementAndLaterDeletion() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", []), snapshot("b", [])]))
        var local = baseline("a", state)
        local.tree.bar.append(link("new", "Novo", "https://new"))
        var updated = try BookmarkEngine.reconcile(snapshots: [local], state: state)
        let peerTree = try BookmarkEngine.desiredTree(for: "b", state: updated)
        updated = try BookmarkEngine.acknowledge(profileID: "b", writeResult: BookmarkWriteResult(snapshot: BookmarkSnapshot(profileID: "b", tree: peerTree, revision: "written"), idMapping: [:]), state: updated)
        XCTAssertEqual(try BookmarkEngine.reconcile(snapshots: [local, baseline("b", updated)], state: updated), updated)
        local.tree.bar = []
        updated = try BookmarkEngine.reconcile(snapshots: [local, baseline("b", updated)], state: updated)
        XCTAssertTrue(updated.canonicalTree.bar.isEmpty)
    }

    func testConcurrentSameValueEditsAreAccepted() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [link("1", "Um", "https://one")]), snapshot("b", [])]))
        var a = baseline("a", state)
        var b = baseline("b", state)
        a.tree.bar[0].title = "Igual"
        b.tree.bar[0].title = "Igual"
        XCTAssertEqual(try BookmarkEngine.reconcile(snapshots: [a, b], state: state).canonicalTree.bar[0].title, "Igual")
    }

    func testNewNestedFolderAndInsertionPreserveUserOrder() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [link("1", "Um", "https://one"), link("3", "Três", "https://three")])]))
        var changed = baseline("a", state)
        changed.tree.bar.insert(folder("f", "Pasta", [link("2", "Dois", "https://two")]), at: 1)
        let result = try BookmarkEngine.reconcile(snapshots: [changed], state: state)
        XCTAssertEqual(result.canonicalTree.bar.map(\.title), ["Um", "Pasta", "Três"])
        XCTAssertEqual(result.canonicalTree.bar[1].children.map(\.title), ["Dois"])
    }

    func testDuplicateNativeIDsAreRejected() throws {
        XCTAssertThrowsError(try BookmarkEngine.initialize(snapshots: [snapshot("a", [link("same", "Um", "https://one"), link("same", "Dois", "https://two")])]))
    }

    func testEquivalentNewNodesFromDifferentProfilesShareCanonicalIdentity() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", []), snapshot("b", [])]))
        var a = baseline("a", state)
        var b = baseline("b", state)
        a.tree.bar = [link("chrome-new", "Mesmo", "https://same?q=1")]
        b.tree.bar = [link("canary-new", "Mesmo", "https://same?q=1")]
        let result = try BookmarkEngine.reconcile(snapshots: [a, b], state: state)
        XCTAssertEqual(result.canonicalTree.bar.count, 1)
        XCTAssertEqual(result.profiles["a"]!.nativeToCanonical["chrome-new"], result.profiles["b"]!.nativeToCanonical["canary-new"])
    }

    func testExternallyReplicatedNodeUsesExistingCanonicalInLaterCycle() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", []), snapshot("b", [])]))
        var a = baseline("a", state)
        a.tree.bar = [link("chrome-new", "Mesmo", "https://same?q=1")]
        let first = try BookmarkEngine.reconcile(snapshots: [a], state: state)
        var b = baseline("b", first)
        b.tree.bar = [link("canary-new", "Mesmo", "https://same?q=1")]
        let result = try BookmarkEngine.reconcile(snapshots: [a, b], state: first)
        XCTAssertEqual(result.canonicalTree.bar.count, 1)
        XCTAssertEqual(result.canonicalTree.bar[0].id, first.canonicalTree.bar[0].id)
    }

    func testReplacedNativeIdentityKeepsCanonicalAndUsesCurrentNativeID() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [link("old-0", "Mesmo", "https://same")])]))
        var changed = baseline("a", state)
        changed.tree.bar[0].id = "new-9"
        let result = try BookmarkEngine.reconcile(snapshots: [changed], state: state)
        XCTAssertEqual(result.canonicalTree, state.canonicalTree)
        XCTAssertEqual(try BookmarkEngine.desiredTree(for: "a", state: result).bar[0].id, "new-9")
    }

    func testEquivalentAdditionVersusConcurrentDeletionIsConflict() throws {
        let original = snapshot("a", [link("a-existing", "Mesmo", "https://same")])
        let state = try BookmarkEngine.initialize(snapshots: [original, snapshot("b", [])])
        var deleting = original
        deleting.tree.bar = []
        var replicated = baseline("b", state)
        replicated.tree.bar = [link("replicated", "Mesmo", "https://same")]
        XCTAssertThrowsError(try BookmarkEngine.reconcile(snapshots: [deleting, replicated], state: state))
    }

    func testSourceDuplicatesRemainDistinctDuringUnrelatedContinuousEdits() throws {
        let source = snapshot("a", [link("one", "Mesmo", "https://same"), link("two", "Mesmo", "https://same")])
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [source, snapshot("b", [])], sourceProfileID: "a"))
        var changed = baseline("b", state)
        changed.tree.other.append(link("third", "Outro", "https://other"))
        let result = try BookmarkEngine.reconcile(snapshots: [changed], state: state)
        XCTAssertEqual(result.canonicalTree.bar.count, 2)
        XCTAssertNotEqual(result.canonicalTree.bar[0].id, result.canonicalTree.bar[1].id)
    }

    func testDeletedCanonicalIsNotResurrectedWhenUnavailablePeerReplacesNativeIDs() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [folder("folder", "Pasta", [link("link", "Link", "https://one")])]), snapshot("b", [])]))
        var deletion = baseline("a", state)
        deletion.tree.bar = []
        let deleted = try BookmarkEngine.reconcile(snapshots: [deletion], state: state)
        var stalePeer = baseline("b", deleted)
        stalePeer.tree.bar[0].id = "browser-generated-folder"
        stalePeer.tree.bar[0].children[0].id = "browser-generated-link"
        let result = try BookmarkEngine.reconcile(snapshots: [stalePeer], state: deleted)
        XCTAssertTrue(result.canonicalTree.bar.isEmpty)
        XCTAssertTrue(try BookmarkEngine.desiredTree(for: "b", state: result).bar.isEmpty)
    }

    func testIntentionalDuplicateAddedBesideKnownNativeNodeRemainsDistinctRegardlessOfOrder() throws {
        for insertionIndex in [0, 1] {
            let source = snapshot("a", [link("existing-a", "Mesmo", "https://same")])
            let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [source], sourceProfileID: "a"))
            var changed = baseline("a", state)
            changed.tree.bar.insert(link("intentional-b", "Mesmo", "https://same"), at: insertionIndex)
            let result = try BookmarkEngine.reconcile(snapshots: [changed], state: state)
            XCTAssertEqual(result.canonicalTree.bar.count, 2)
            XCTAssertNotEqual(result.profiles["a"]!.nativeToCanonical["existing-a"], result.profiles["a"]!.nativeToCanonical["intentional-b"])
            XCTAssertEqual(try BookmarkEngine.desiredTree(for: "a", state: result), changed.tree)
        }
    }

    func testTwoNewEquivalentNodesInOneSnapshotRemainDistinct() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", [])]))
        var changed = baseline("a", state)
        changed.tree.bar = [link("new-a", "Mesmo", "https://same"), link("new-b", "Mesmo", "https://same")]
        let result = try BookmarkEngine.reconcile(snapshots: [changed], state: state)
        XCTAssertEqual(result.canonicalTree.bar.count, 2)
        XCTAssertEqual(try BookmarkEngine.desiredTree(for: "a", state: result), changed.tree)
    }

    func testReplacingOneSourceDuplicateUsesOnlyUnrepresentedCanonicalCandidate() throws {
        let source = snapshot("a", [link("one", "Mesmo", "https://same"), link("two", "Mesmo", "https://same")])
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [source], sourceProfileID: "a"))
        var changed = baseline("a", state)
        changed.tree.bar[0].id = "replacement-one"
        let result = try BookmarkEngine.reconcile(snapshots: [changed], state: state)
        XCTAssertEqual(result.canonicalTree, state.canonicalTree)
        XCTAssertEqual(result.profiles["a"]!.nativeToCanonical["replacement-one"], state.profiles["a"]!.nativeToCanonical["one"])
        XCTAssertEqual(try BookmarkEngine.desiredTree(for: "a", state: result), changed.tree)
    }

    func testTwoEquivalentCopiesInEachBrowserShareTwoCanonicalNodes() throws {
        let state = try acknowledgeAll(BookmarkEngine.initialize(snapshots: [snapshot("a", []), snapshot("b", [])]))
        var a = baseline("a", state)
        var b = baseline("b", state)
        a.tree.bar = [link("a1", "Mesmo", "https://same"), link("a2", "Mesmo", "https://same")]
        b.tree.bar = [link("b1", "Mesmo", "https://same"), link("b2", "Mesmo", "https://same")]
        let result = try BookmarkEngine.reconcile(snapshots: [a, b], state: state)
        XCTAssertEqual(result.canonicalTree.bar.count, 2)
        XCTAssertEqual(result.profiles["a"]!.nativeToCanonical["a1"], result.profiles["b"]!.nativeToCanonical["b1"])
        XCTAssertEqual(result.profiles["a"]!.nativeToCanonical["a2"], result.profiles["b"]!.nativeToCanonical["b2"])
        XCTAssertNotEqual(result.profiles["a"]!.nativeToCanonical["a1"], result.profiles["a"]!.nativeToCanonical["a2"])
    }

}
