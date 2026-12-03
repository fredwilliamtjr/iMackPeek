import Foundation
import CryptoKit

struct ChromiumBookmarkAdapter: BookmarkBrowserAdapter {
    let profile: BrowserProfile
    let backupDirectory: URL
    var isBrowserRunning: () -> Bool

    init(profile: BrowserProfile, backupDirectory: URL, isBrowserRunning: (() -> Bool)? = nil) {
        self.profile = profile; self.backupDirectory = backupDirectory
        self.isBrowserRunning = isBrowserRunning ?? { BookmarkFileIO.isRunning(profile.browser) }
    }
    private let names = ["AccountBookmarks", "Bookmarks"]
    private struct Store {
        var name: String
        var bytes: Data
        var document: [String: Any]
    }
    private func stores() throws -> [Store] {
        var result: [Store] = []
        for name in names {
            let url = profile.directory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let bytes = try BookmarkFileIO.read(url)
            guard let document = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  document["version"] as? Int == 1, (document["sync_metadata"] == nil || document["sync_metadata"] is String), let roots = document["roots"] as? [String: [String: Any]],
                  roots["bookmark_bar"] != nil, roots["other"] != nil else { throw BookmarkAccessError.invalidData("Arquivo \(name) inválido ou versão ainda não suportada.") }
            result.append(Store(name: name, bytes: bytes, document: document))
        }
        guard !result.isEmpty else { throw BookmarkAccessError.unavailable("Nenhum arquivo Bookmarks ou AccountBookmarks foi encontrado neste perfil.") }
        return result
    }
    private func revision(_ stores: [Store]) -> String {
        BookmarkFileIO.revision(names.map { name in (name, stores.first(where: { $0.name == name })?.bytes) })
    }
    func read() throws -> BookmarkSnapshot { try snapshot(stores()) }
    private func snapshot(_ stores: [Store]) throws -> BookmarkSnapshot {
        var bar: [BookmarkNode] = [], other: [BookmarkNode] = []
        var seen = Set<String>()
        func decode(_ raw: [String: Any], depth: Int = 0) throws -> BookmarkNode {
            guard depth < 256, let id = raw["id"] as? String, Int64(id).map({ $0 > 0 }) == true, seen.insert(id).inserted,
                  let name = raw["name"] as? String, let type = raw["type"] as? String else { throw BookmarkAccessError.invalidData("Favorito Chromium inválido ou identidade duplicada entre armazenamentos.") }
            if type == "url", let url = raw["url"] as? String, !url.isEmpty { return BookmarkNode(id: id, title: name, url: url) }
            guard type == "folder", let children = raw["children"] as? [[String: Any]] else { throw BookmarkAccessError.invalidData("Pasta Chromium inválida.") }
            return BookmarkNode(id: id, title: name, children: try children.map { try decode($0, depth: depth + 1) })
        }
        for store in stores {
            let roots = store.document["roots"] as! [String: [String: Any]]
            for key in ["bookmark_bar", "other", "synced"] {
                guard let root = roots[key] else { continue }
                guard let children = root["children"] as? [[String: Any]] else { throw BookmarkAccessError.invalidData("Raiz Chromium inválida.") }
                let nodes = try children.map { try decode($0) }
                if key == "bookmark_bar" { bar += nodes } else { other += nodes }
            }
        }
        return BookmarkSnapshot(profileID: profile.id, tree: BookmarkTree(bar: bar, other: other), revision: revision(stores))
    }
    func write(_ requested: BookmarkTree, expectedRevision: String) throws -> BookmarkWriteResult {
        guard !isBrowserRunning() else { throw BookmarkAccessError.browserRunning(profile.browser.name) }
        try BookmarkFileIO.validate(requested)
        var sources = try stores()
        guard revision(sources) == expectedRevision else { throw BookmarkAccessError.changedDuringSync }
        _ = try snapshot(sources)
        for source in sources where !(source.document["sync_metadata"] as? String ?? "").isEmpty {
            throw BookmarkAccessError.unavailable("Este perfil usa metadados do Google Sync. A gravação de favoritos requer a ponte nativa da extensão para preservar a sincronização.")
        }
        struct Location { let store: String; let root: String; let raw: [String: Any] }
        var index: [String: Location] = [:]
        var maximum: Int64 = 0
        func collect(_ node: [String: Any], store: String, root: String, isRoot: Bool = false) {
            if let id = node["id"] as? String {
                maximum = max(maximum, Int64(id) ?? 0)
                if !isRoot { index[id] = Location(store: store, root: root, raw: node) }
            }
            for child in node["children"] as? [[String: Any]] ?? [] { collect(child, store: store, root: root) }
        }
        for source in sources {
            for (key, node) in source.document["roots"] as! [String: [String: Any]] { collect(node, store: source.name, root: key, isRoot: true) }
        }
        var mapping: [String: String] = [:]
        let timestamp = String(Int64((Date().timeIntervalSince1970 + 11_644_473_600) * 1_000_000))
        func encode(_ node: BookmarkNode) throws -> [String: Any] {
            var raw = index[node.id]?.raw ?? [:]
            let native: String
            if let id = raw["id"] as? String { native = id } else {
                guard maximum < Int64.max else { throw BookmarkAccessError.invalidData("Limite de identidades Chromium atingido.") }
                maximum += 1; native = String(maximum)
            }
            mapping[node.id] = native
            raw["id"] = native
            raw["guid"] = raw["guid"] ?? UUID().uuidString.lowercased()
            raw["date_added"] = raw["date_added"] ?? timestamp
            raw["name"] = node.title
            if let url = node.url {
                raw["type"] = "url"; raw["url"] = url; raw.removeValue(forKey: "children"); raw.removeValue(forKey: "date_modified")
            } else {
                raw["type"] = "folder"; raw.removeValue(forKey: "url")
                let children = try node.children.map(encode)
                if !NSDictionary(dictionary: ["children": raw["children"] ?? []]).isEqual(to: ["children": children]) { raw["date_modified"] = timestamp }
                raw["children"] = children
            }
            return raw
        }
        // Existing IDs stay in their original account/local store. Moving a
        // folder takes its descendants with it, as one native subtree.
        let defaultStore = sources[0].name
        for sourceIndex in sources.indices {
            var roots = sources[sourceIndex].document["roots"] as! [String: [String: Any]]
            for key in ["bookmark_bar", "other", "synced"] {
                guard var root = roots[key] else { continue }
                let desired = key == "bookmark_bar" ? requested.bar : requested.other
                let retained = desired.filter { node in
                    let location = index[node.id]
                    let targetStore = location?.store ?? defaultStore
                    let targetRoot = key == "bookmark_bar" ? "bookmark_bar" : (location?.root == "synced" ? "synced" : "other")
                    return targetStore == sources[sourceIndex].name && targetRoot == key
                }
                let children = try retained.map(encode)
                if !NSDictionary(dictionary: ["children": root["children"] ?? []]).isEqual(to: ["children": children]) { root["date_modified"] = timestamp }
                root["children"] = children; roots[key] = root
            }
            sources[sourceIndex].document["roots"] = roots
            let digest = Self.checksum(roots: roots)
            sources[sourceIndex].document["checksum"] = digest.md5
            if sources[sourceIndex].document["checksum_sha256"] != nil { sources[sourceIndex].document["checksum_sha256"] = digest.sha256 }
        }
        func mapped(_ node: BookmarkNode) -> BookmarkNode {
            BookmarkNode(id: mapping[node.id] ?? node.id, title: node.title, url: node.url, children: node.children.map(mapped))
        }
        let expectedTree = BookmarkTree(bar: requested.bar.map(mapped), other: requested.other.map(mapped))
        guard try snapshot(sources).tree == expectedTree else {
            throw BookmarkAccessError.unavailable("Esta ordem exige reorganizar armazenamentos locais/da conta; use a ponte nativa da extensão para aplicar com segurança.")
        }
        // Keep originals and both stores' revisions for preflight; do not create
        // the absent local/account counterpart just to hold imported bookmarks.
        let originals = try stores()
        guard revision(originals) == expectedRevision else { throw BookmarkAccessError.changedDuringSync }
        for source in originals {
            try BookmarkFileIO.backup(source.bytes, source: profile.directory.appendingPathComponent(source.name), directory: backupDirectory)
        }
        var expected = Dictionary(uniqueKeysWithValues: originals.map { ($0.name, $0.bytes) })
        for source in sources {
            let bytes = try JSONSerialization.data(withJSONObject: source.document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try BookmarkFileIO.replace(profile.directory.appendingPathComponent(source.name), original: expected[source.name]!, replacement: bytes) {
                guard !isBrowserRunning() else { throw BookmarkAccessError.browserRunning(profile.browser.name) }
                let now = try stores()
                for name in names {
                    guard now.first(where: { $0.name == name })?.bytes == expected[name] else { throw BookmarkAccessError.changedDuringSync }
                }
            }
            expected[source.name] = bytes
        }
        return BookmarkWriteResult(snapshot: try read(), idMapping: mapping)
    }
    // Source: https://chromium.googlesource.com/chromium/src/+/main/components/bookmarks/browser/bookmark_codec.cc
    // Chromium BookmarkCodec hashes preorder id UTF-8 + title UTF-16LE +
    // type UTF-8 (+ URL UTF-8), permanent roots in this exact order.
    static func checksum(roots: [String: [String: Any]]) -> (md5: String, sha256: String) {
        var bytes = Data()
        func visit(_ node: [String: Any]) {
            bytes.append(Data((node["id"] as? String ?? "").utf8))
            bytes.append((node["name"] as? String ?? "").data(using: .utf16LittleEndian) ?? Data())
            bytes.append(Data((node["type"] as? String ?? "").utf8))
            if node["type"] as? String == "url" { bytes.append(Data((node["url"] as? String ?? "").utf8)) }
            for child in node["children"] as? [[String: Any]] ?? [] { visit(child) }
        }
        for name in ["bookmark_bar", "other", "synced"] { if let root = roots[name] { visit(root) } }
        return (Insecure.MD5.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), BookmarkFileIO.revision(bytes))
    }
}
