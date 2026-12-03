import Foundation

/// Persist this value only after a successful reconciliation/acknowledgement.
struct BookmarkSyncState: Codable, Equatable {
    var canonicalTree: BookmarkTree
    var profiles: [String: BookmarkProfileSyncState]
}

struct BookmarkProfileSyncState: Codable, Equatable {
    var nativeToCanonical: [String: String]
    var canonicalToNative: [String: String]
    var lastAcknowledgedSnapshot: BookmarkSnapshot
    /// Separate from the write baseline: observed edits must not be replayed while a peer is unavailable.
    var lastObservedSnapshot: BookmarkSnapshot
}

enum BookmarkSyncError: LocalizedError, Equatable {
    case invalidInput(String)
    case unknownProfile(String)
    case conflict(String)

    var errorDescription: String? {
        switch self {
        case .invalidInput(let detail): return "Não foi possível validar os favoritos: \(detail)"
        case .unknownProfile(let id): return "O perfil \(id) não participa desta sincronização. Revise a seleção dos navegadores."
        case .conflict(let title): return "Há alterações incompatíveis em “\(title)”. Revise os favoritos antes de continuar."
        }
    }
}

/// Pure reconciliation: no browser access, clocks, persistence, or writes.
enum BookmarkEngine {
    private static let barRoot = "__bookmark_bar_root__"
    private static let otherRoot = "__bookmark_other_root__"

    static func initialize(snapshots: [BookmarkSnapshot], sourceProfileID: String? = nil) throws -> BookmarkSyncState {
        try validateSnapshots(snapshots)
        guard !snapshots.isEmpty else { throw BookmarkSyncError.invalidInput("nenhum perfil foi informado.") }
        if let sourceProfileID, !snapshots.contains(where: { $0.profileID == sourceProfileID }) {
            throw BookmarkSyncError.unknownProfile(sourceProfileID)
        }
        var tree = BookmarkTree()
        var mappings: [String: [String: String]] = [:]
        let sources = sourceProfileID.map { id in snapshots.filter { $0.profileID == id } } ?? snapshots
        for snapshot in sources {
            var mapping: [String: String] = [:]
            if sourceProfileID != nil {
                // A chosen source is mirrored exactly, including deliberate duplicates.
                tree = try canonicalized(snapshot.tree, mapping: &mapping, createMissing: true)
            } else {
                merge(snapshot.tree.bar, into: &tree.bar, mapping: &mapping)
                merge(snapshot.tree.other, into: &tree.other, mapping: &mapping)
            }
            mappings[snapshot.profileID] = mapping
        }
        var profiles: [String: BookmarkProfileSyncState] = [:]
        for snapshot in snapshots {
            var mapping = mappings[snapshot.profileID] ?? [:]
            if mappings[snapshot.profileID] == nil {
                match(snapshot.tree.bar, against: tree.bar, mapping: &mapping)
                match(snapshot.tree.other, against: tree.other, mapping: &mapping)
            }
            profiles[snapshot.profileID] = BookmarkProfileSyncState(nativeToCanonical: mapping,
                canonicalToNative: reverse(mapping), lastAcknowledgedSnapshot: snapshot, lastObservedSnapshot: snapshot)
        }
        return BookmarkSyncState(canonicalTree: tree, profiles: profiles)
    }

    static func reconcile(snapshots: [BookmarkSnapshot], state: BookmarkSyncState) throws -> BookmarkSyncState {
        try validateSnapshots(snapshots)
        var result = state
        var graph = try Graph(state.canonicalTree)
        var semanticIDs: [SemanticKey: [String]] = [:]
        for id in graph.records.keys.sorted() {
            let record = graph.records[id]!
            let key = SemanticKey(parent: record.parent, title: record.title, url: record.url)
            if !semanticIDs[key, default: []].contains(id) { semanticIDs[key, default: []].append(id) }
        }
        // A peer can retain a deleted object until its next successful write. Its own
        // browser sync may replace native IDs meanwhile; retaining these semantic
        // identities prevents that stale copy from becoming a fresh insertion.
        for profileID in state.profiles.keys.sorted() {
            let profile = state.profiles[profileID]!
            var mapping = profile.nativeToCanonical
            let observed = try canonicalized(profile.lastObservedSnapshot.tree, mapping: &mapping, createMissing: false)
            let observedGraph = try Graph(observed)
            for id in observedGraph.records.keys.sorted() {
                let record = observedGraph.records[id]!
                let key = SemanticKey(parent: record.parent, title: record.title, url: record.url)
                if !semanticIDs[key, default: []].contains(id) { semanticIDs[key, default: []].append(id) }
            }
        }
        var deltas: [(old: Graph, new: Graph)] = []
        for snapshot in snapshots.sorted(by: { $0.profileID < $1.profileID }) {
            guard var profile = result.profiles[snapshot.profileID] else { throw BookmarkSyncError.unknownProfile(snapshot.profileID) }
            if snapshot.tree == profile.lastObservedSnapshot.tree { continue }
            let oldTree = try canonicalized(profile.lastObservedSnapshot.tree, mapping: &profile.nativeToCanonical, createMissing: false)
            let newTree = try canonicalizedObservation(snapshot.tree, mapping: &profile.nativeToCanonical, semanticIDs: &semanticIDs)
            let old = try Graph(oldTree)
            let new = try Graph(newTree)
            deltas.append((old, new))
            // Prefer identities actually present now, rather than a historical native ID
            // replaced by browser sync. The acknowledged snapshot remains unchanged.
            let nativeIDs = Set(try Graph(snapshot.tree).records.keys)
            profile.nativeToCanonical = profile.nativeToCanonical.filter { nativeIDs.contains($0.key) }
            profile.canonicalToNative = reverse(profile.nativeToCanonical)
            profile.lastObservedSnapshot = snapshot
            result.profiles[snapshot.profileID] = profile
        }
        let deletedIDs = deltas.reduce(into: Set<String>()) { ids, delta in
            ids.formUnion(Set(delta.old.records.keys).subtracting(delta.new.records.keys))
        }
        for delta in deltas {
            for id in Set(delta.new.records.keys).subtracting(delta.old.records.keys) where deletedIDs.contains(id) {
                throw BookmarkSyncError.conflict(delta.new.records[id]!.title)
            }
        }
        // Each profile contributes a delta against its own observed baseline, never a fresh union.
        // Value semantics make a failed batch atomic to the caller.
        for delta in deltas {
            try applyRecords(old: delta.old, new: delta.new, to: &graph)
        }
        for delta in deltas {
            try applyOrder(old: delta.old, new: delta.new, to: &graph)
        }
        result.canonicalTree = try graph.tree()
        return result
    }

    static func desiredTree(for profileID: String, state: BookmarkSyncState) throws -> BookmarkTree {
        guard let profile = state.profiles[profileID] else { throw BookmarkSyncError.unknownProfile(profileID) }
        func nodes(_ source: [BookmarkNode]) -> [BookmarkNode] {
            source.map { node in
                BookmarkNode(id: profile.canonicalToNative[node.id] ?? node.id, title: node.title, url: node.url, children: nodes(node.children))
            }
        }
        let tree = BookmarkTree(bar: nodes(state.canonicalTree.bar), other: nodes(state.canonicalTree.other))
        try validateTree(tree)
        return tree
    }

    static func acknowledge(profileID: String, writeResult: BookmarkWriteResult, state: BookmarkSyncState) throws -> BookmarkSyncState {
        guard state.profiles[profileID] != nil else { throw BookmarkSyncError.unknownProfile(profileID) }
        guard writeResult.snapshot.profileID == profileID else { throw BookmarkSyncError.invalidInput("a gravação retornou outro perfil.") }
        try validateTree(writeResult.snapshot.tree)
        let requested = try desiredTree(for: profileID, state: state)
        var requestedToCanonical: [String: String] = [:]
        func collect(_ native: [BookmarkNode], _ canonical: [BookmarkNode]) {
            for (n, c) in zip(native, canonical) {
                requestedToCanonical[n.id] = c.id
                collect(n.children, c.children)
            }
        }
        collect(requested.bar, state.canonicalTree.bar)
        collect(requested.other, state.canonicalTree.other)
        var mapping: [String: String] = [:]
        for (requestedID, canonicalID) in requestedToCanonical {
            let nativeID = writeResult.idMapping[requestedID] ?? requestedID
            if let existing = mapping[nativeID], existing != canonicalID {
                throw BookmarkSyncError.invalidInput("a gravação retornou identificadores repetidos.")
            }
            mapping[nativeID] = canonicalID
        }
        var checkMapping = mapping
        let acknowledged = try canonicalized(writeResult.snapshot.tree, mapping: &checkMapping, createMissing: false)
        guard acknowledged == state.canonicalTree else {
            throw BookmarkSyncError.invalidInput("o resultado da gravação não corresponde aos favoritos solicitados.")
        }
        var result = state
        result.profiles[profileID] = BookmarkProfileSyncState(nativeToCanonical: mapping,
            canonicalToNative: reverse(mapping), lastAcknowledgedSnapshot: writeResult.snapshot, lastObservedSnapshot: writeResult.snapshot)
        return result
    }

    private static func merge(_ incoming: [BookmarkNode], into target: inout [BookmarkNode], mapping: inout [String: String]) {
        for node in incoming {
            let index = target.firstIndex { candidate in
                node.isFolder ? candidate.isFolder && candidate.title == node.title : candidate.url == node.url
            }
            if let index {
                mapping[node.id] = target[index].id
                if node.isFolder { merge(node.children, into: &target[index].children, mapping: &mapping) }
            } else {
                let id = UUID().uuidString
                mapping[node.id] = id
                var children: [BookmarkNode] = []
                merge(node.children, into: &children, mapping: &mapping)
                target.append(BookmarkNode(id: id, title: node.title, url: node.url, children: children))
            }
        }
    }

    private static func match(_ source: [BookmarkNode], against target: [BookmarkNode], mapping: inout [String: String]) {
        for node in source {
            let candidate = target.first { node.isFolder ? $0.isFolder && $0.title == node.title : $0.url == node.url }
            mapping[node.id] = candidate?.id ?? UUID().uuidString
            match(node.children, against: candidate?.children ?? [], mapping: &mapping)
        }
    }

    private static func reverse(_ mapping: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for native in mapping.keys.sorted() where result[mapping[native]!] == nil { result[mapping[native]!] = native }
        return result
    }

    private static func canonicalized(_ tree: BookmarkTree, mapping: inout [String: String], createMissing: Bool) throws -> BookmarkTree {
        func nodes(_ source: [BookmarkNode], mapping: inout [String: String]) throws -> [BookmarkNode] {
            var result: [BookmarkNode] = []
            for node in source {
                if mapping[node.id] == nil {
                    guard createMissing else { throw BookmarkSyncError.invalidInput("identidade desconhecida na referência do perfil.") }
                    mapping[node.id] = UUID().uuidString
                }
                let id = mapping[node.id]!
                let children = try nodes(node.children, mapping: &mapping)
                if let index = result.firstIndex(where: { $0.id == id }) {
                    // Initial merging can map duplicate native folders/bookmarks to one canonical object.
                    var existingIDs = Set(result[index].children.map(\.id))
                    result[index].children.append(contentsOf: children.filter { existingIDs.insert($0.id).inserted })
                } else {
                    result.append(BookmarkNode(id: id, title: node.title, url: node.url, children: children))
                }
            }
            return result
        }
        return try BookmarkTree(bar: nodes(tree.bar, mapping: &mapping), other: nodes(tree.other, mapping: &mapping))
    }

    private struct SemanticKey: Hashable {
        var parent: String
        var title: String
        var url: String?
    }

    /// New identities introduced by another browser's own sync may already be canonical.
    /// Existing mappings always win. Semantic fallback is one-to-one within each
    /// observed snapshot, preserving both existing and newly intentional duplicates.
    private static func canonicalizedObservation(_ tree: BookmarkTree, mapping: inout [String: String],
                                                 semanticIDs: inout [SemanticKey: [String]]) throws -> BookmarkTree {
        // Reserve every known identity before traversing. A new duplicate may precede
        // its existing sibling in browser order, and must not steal that sibling's ID.
        let currentNativeIDs = try Graph(tree).records.keys
        var representedIDs = Set(currentNativeIDs.compactMap { mapping[$0] })
        func nodes(_ source: [BookmarkNode], parent: String) -> [BookmarkNode] {
            var result: [BookmarkNode] = []
            for node in source {
                let key = SemanticKey(parent: parent, title: node.title, url: node.url)
                let candidate = semanticIDs[key, default: []].first { !representedIDs.contains($0) }
                let id = mapping[node.id] ?? candidate ?? UUID().uuidString
                mapping[node.id] = id
                representedIDs.insert(id)
                if !semanticIDs[key, default: []].contains(id) { semanticIDs[key, default: []].append(id) }
                let children = nodes(node.children, parent: id)
                if let index = result.firstIndex(where: { $0.id == id }) {
                    var childIDs = Set(result[index].children.map(\.id))
                    result[index].children.append(contentsOf: children.filter { childIDs.insert($0.id).inserted })
                } else {
                    result.append(BookmarkNode(id: id, title: node.title, url: node.url, children: children))
                }
            }
            return result
        }
        return BookmarkTree(bar: nodes(tree.bar, parent: barRoot), other: nodes(tree.other, parent: otherRoot))
    }

    private static func validateSnapshots(_ snapshots: [BookmarkSnapshot]) throws {
        var ids = Set<String>()
        for snapshot in snapshots {
            guard !snapshot.profileID.isEmpty, ids.insert(snapshot.profileID).inserted else {
                throw BookmarkSyncError.invalidInput("há perfis sem identificação ou repetidos.")
            }
            try validateTree(snapshot.tree)
        }
    }

    private static func validateTree(_ tree: BookmarkTree) throws {
        var ids = Set<String>()
        func nodes(_ source: [BookmarkNode]) throws {
            for node in source {
                guard !node.id.isEmpty, node.id != barRoot, node.id != otherRoot, ids.insert(node.id).inserted else {
                    throw BookmarkSyncError.invalidInput("há favoritos sem identificação ou com identificadores repetidos.")
                }
                guard node.isFolder || node.children.isEmpty else { throw BookmarkSyncError.invalidInput("um endereço contém filhos.") }
                try nodes(node.children)
            }
        }
        try nodes(tree.bar)
        try nodes(tree.other)
    }

    private struct Record: Equatable {
        var id: String
        var title: String
        var url: String?
        var parent: String
    }

    private struct Graph {
        var records: [String: Record] = [:]
        var order: [String: [String]] = [:]

        init(_ tree: BookmarkTree) throws {
            try validateTree(tree)
            func visit(_ nodes: [BookmarkNode], parent: String) {
                order[parent] = nodes.map(\.id)
                for node in nodes {
                    records[node.id] = Record(id: node.id, title: node.title, url: node.url, parent: parent)
                    visit(node.children, parent: node.id)
                }
            }
            visit(tree.bar, parent: barRoot)
            visit(tree.other, parent: otherRoot)
        }

        func descendants(of id: String) -> Set<String> {
            var found: Set<String> = [id]
            var queue = [id]
            while let parent = queue.popLast() {
                for child in records.values where child.parent == parent && found.insert(child.id).inserted { queue.append(child.id) }
            }
            return found
        }

        func tree() throws -> BookmarkTree {
            var visited = Set<String>()
            func children(_ parent: String) throws -> [BookmarkNode] {
                let ids = order[parent, default: []].filter { records[$0]?.parent == parent }
                let missing = records.values.filter { $0.parent == parent && !ids.contains($0.id) }.map(\.id).sorted()
                return try (ids + missing).map { id in
                    guard let record = records[id], visited.insert(id).inserted else { throw BookmarkSyncError.conflict("estrutura de pastas") }
                    let nested = try children(id)
                    guard record.url == nil || nested.isEmpty else { throw BookmarkSyncError.conflict(record.title) }
                    return BookmarkNode(id: id, title: record.title, url: record.url, children: nested)
                }
            }
            let result = try BookmarkTree(bar: children(barRoot), other: children(otherRoot))
            guard visited.count == records.count else { throw BookmarkSyncError.conflict("estrutura de pastas") }
            return result
        }
    }

    private static func applyRecords(old: Graph, new: Graph, to graph: inout Graph) throws {
        let deleted = Set(old.records.keys).subtracting(new.records.keys)
        for id in deleted.sorted() {
            guard let current = graph.records[id], let baseline = old.records[id] else { continue }
            guard current == baseline else { throw BookmarkSyncError.conflict(baseline.title) }
            // Removing a folder also conflicts with edits, additions or moves anywhere below it.
            if baseline.url == nil {
                let oldDescendants = old.descendants(of: id)
                let currentDescendants = graph.descendants(of: id)
                guard currentDescendants.isSubset(of: oldDescendants) else { throw BookmarkSyncError.conflict(baseline.title) }
                for child in currentDescendants {
                    guard old.records[child] == graph.records[child] else { throw BookmarkSyncError.conflict(baseline.title) }
                }
            }
            graph.records.removeValue(forKey: id)
        }
        for id in new.records.keys.sorted() {
            let incoming = new.records[id]!
            guard let baseline = old.records[id] else {
                if let current = graph.records[id], current != incoming { throw BookmarkSyncError.conflict(incoming.title) }
                graph.records[id] = incoming
                continue
            }
            guard baseline != incoming else { continue }
            guard var current = graph.records[id] else { throw BookmarkSyncError.conflict(incoming.title) }
            if incoming.title != baseline.title {
                guard current.title == baseline.title || current.title == incoming.title else { throw BookmarkSyncError.conflict(incoming.title) }
                current.title = incoming.title
            }
            if incoming.url != baseline.url {
                guard current.url == baseline.url || current.url == incoming.url else { throw BookmarkSyncError.conflict(incoming.title) }
                current.url = incoming.url
            }
            if incoming.parent != baseline.parent {
                guard current.parent == baseline.parent || current.parent == incoming.parent else { throw BookmarkSyncError.conflict(incoming.title) }
                current.parent = incoming.parent
            }
            graph.records[id] = current
        }
    }

    private static func applyOrder(old: Graph, new: Graph, to graph: inout Graph) throws {
        for parent in Set(old.order.keys).union(new.order.keys).sorted() {
            let baseline = old.order[parent, default: []]
            let incoming = new.order[parent, default: []]
            let common = Set(baseline).intersection(incoming)
            let before = baseline.filter { common.contains($0) }
            let after = incoming.filter { common.contains($0) }
            var current = graph.order[parent, default: []].filter { graph.records[$0]?.parent == parent }
            if before != after {
                guard parent == barRoot || parent == otherRoot || graph.records[parent] != nil else {
                    throw BookmarkSyncError.conflict(old.records[parent]?.title ?? "pasta excluída")
                }
                let stillPresent = common.filter { graph.records[$0]?.parent == parent }
                let actual = current.filter { stillPresent.contains($0) }
                let expectedBefore = before.filter { stillPresent.contains($0) }
                let expectedAfter = after.filter { stillPresent.contains($0) }
                guard actual == expectedBefore || actual == expectedAfter else {
                    throw BookmarkSyncError.conflict(new.records[parent]?.title ?? "ordem dos favoritos")
                }
                var replacement = expectedAfter.makeIterator()
                current = current.map { stillPresent.contains($0) ? replacement.next()! : $0 }
            }
            let inserted = Set(incoming).subtracting(baseline)
            for (index, id) in incoming.enumerated() where inserted.contains(id) && graph.records[id]?.parent == parent {
                current.removeAll { $0 == id }
                let following = incoming.dropFirst(index + 1).first { current.contains($0) }
                if let following, let position = current.firstIndex(of: following) {
                    current.insert(id, at: position)
                } else if let preceding = incoming.prefix(index).last(where: { current.contains($0) }), let position = current.firstIndex(of: preceding) {
                    current.insert(id, at: position + 1)
                } else {
                    current.append(id)
                }
            }
            graph.order[parent] = current
        }
    }
}
