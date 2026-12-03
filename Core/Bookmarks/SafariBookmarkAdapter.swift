import Foundation

struct SafariBookmarkAdapter: BookmarkBrowserAdapter {
    let profile: BrowserProfile
    let backupDirectory: URL
    private var file: URL { profile.directory.appendingPathComponent("Bookmarks.plist") }

    func read() throws -> BookmarkSnapshot {
        let bytes = try BookmarkFileIO.read(file)
        let document = try decode(bytes)
        return BookmarkSnapshot(profileID: profile.id, tree: try tree(document), revision: BookmarkFileIO.revision(bytes))
    }

    func write(_ requested: BookmarkTree, expectedRevision: String) throws -> BookmarkWriteResult {
        try BookmarkFileIO.validate(requested)
        let original = try BookmarkFileIO.read(file)
        guard BookmarkFileIO.revision(original) == expectedRevision else { throw BookmarkAccessError.changedDuringSync }
        var document = try decode(original)
        _ = try tree(document)
        let roots = document["Children"] as! [[String: Any]]
        var existing: [String: [String: Any]] = [:]
        func index(_ nodes: [[String: Any]]) {
            for node in nodes {
                if let id = node["WebBookmarkUUID"] as? String { existing[id] = node }
                index(node["Children"] as? [[String: Any]] ?? [])
            }
        }
        index(roots)
        var mapping: [String: String] = [:]
        func encode(_ node: BookmarkNode) throws -> [String: Any] {
            var raw = existing[node.id] ?? [:]
            let native = raw["WebBookmarkUUID"] as? String ?? UUID().uuidString
            mapping[node.id] = native
            raw["WebBookmarkUUID"] = native
            if let url = node.url {
                raw["WebBookmarkType"] = "WebBookmarkTypeLeaf"
                raw["URLString"] = url
                var uri = raw["URIDictionary"] as? [String: Any] ?? [:]
                uri["title"] = node.title; raw["URIDictionary"] = uri
                raw.removeValue(forKey: "Children"); raw.removeValue(forKey: "Title")
            } else {
                raw["WebBookmarkType"] = "WebBookmarkTypeList"
                raw["Title"] = node.title
                let special = (raw["Children"] as? [[String: Any]] ?? []).enumerated().filter { !Self.isRegular($0.element) }
                var children = try node.children.map(encode)
                for (position, child) in special { children.insert(child, at: min(position, children.count)) }
                raw["Children"] = children
                raw.removeValue(forKey: "URLString"); raw.removeValue(forKey: "URIDictionary")
            }
            return raw
        }
        guard let barIndex = roots.firstIndex(where: { $0["Title"] as? String == "BookmarksBar" }) else { throw BookmarkAccessError.invalidData("Raiz de favoritos do Safari ausente.") }
        let menuIndex = roots.firstIndex { $0["Title"] as? String == "BookmarksMenu" }
        var updated = roots
        var bar = roots[barIndex]
        var barChildren = try requested.bar.map(encode)
        for (position, child) in (bar["Children"] as? [[String: Any]] ?? []).enumerated() where !Self.isRegular(child) {
            barChildren.insert(child, at: min(position, barChildren.count))
        }
        bar["Children"] = barChildren; updated[barIndex] = bar
        if let menuIndex {
            var menu = roots[menuIndex]
            var children: [[String: Any]] = []
            for (position, child) in (menu["Children"] as? [[String: Any]] ?? []).enumerated() where !Self.isRegular(child) {
                children.insert(child, at: min(position, children.count))
            }
            menu["Children"] = children; updated[menuIndex] = menu
        }
        // Safari's regular root bookmarks are siblings of BookmarksBar, not an
        // app-owned wrapper. Flatten legacy BookmarksMenu children to preserve
        // shared ordering across menu/root entries while retaining their UUIDs.
        updated = updated.filter { !Self.isRegular($0) || Self.isRootContainer($0) }
        updated.append(contentsOf: try requested.other.map(encode))
        document["Children"] = updated
        let replacement = try PropertyListSerialization.data(fromPropertyList: document, format: .binary, options: 0)
        try BookmarkFileIO.backup(original, source: file, directory: backupDirectory)
        try BookmarkFileIO.replace(file, original: original, replacement: replacement)
        return BookmarkWriteResult(snapshot: try read(), idMapping: mapping)
    }

    private func decode(_ data: Data) throws -> [String: Any] {
        do {
            let decoded = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            guard let root = decoded as? [String: Any], root["WebBookmarkType"] as? String == "WebBookmarkTypeList", root["Children"] is [[String: Any]] else {
                throw BookmarkAccessError.invalidData("Arquivo de favoritos do Safari inválido.")
            }
            return root
        } catch let error as BookmarkAccessError { throw error }
        catch { throw BookmarkAccessError.invalidData("Arquivo de favoritos do Safari inválido: \(error.localizedDescription)") }
    }

    private func tree(_ document: [String: Any]) throws -> BookmarkTree {
        let roots = document["Children"] as! [[String: Any]]
        guard let bar = roots.first(where: { $0["Title"] as? String == "BookmarksBar" }) else { throw BookmarkAccessError.invalidData("Raiz BookmarksBar ausente no Safari.") }
        var ids = Set<String>()
        func nodes(_ raw: [[String: Any]], depth: Int = 0) throws -> [BookmarkNode] {
            guard depth < 256 else { throw BookmarkAccessError.invalidData("Árvore Safari profunda demais.") }
            return try raw.filter(Self.isRegular).map { item in
                guard let id = item["WebBookmarkUUID"] as? String, !id.isEmpty, ids.insert(id).inserted else { throw BookmarkAccessError.invalidData("UUID inválido ou duplicado no Safari.") }
                if item["WebBookmarkType"] as? String == "WebBookmarkTypeLeaf" {
                    guard let url = item["URLString"] as? String, !url.isEmpty else { throw BookmarkAccessError.invalidData("URL ausente no Safari.") }
                    let title = (item["URIDictionary"] as? [String: Any])?["title"] as? String ?? item["Title"] as? String ?? url
                    return BookmarkNode(id: id, title: title, url: url)
                }
                return BookmarkNode(id: id, title: item["Title"] as? String ?? "", children: try nodes(item["Children"] as? [[String: Any]] ?? [], depth: depth + 1))
            }
        }
        let barNodes = try nodes(bar["Children"] as? [[String: Any]] ?? [])
        let menu = roots.first { $0["Title"] as? String == "BookmarksMenu" }
        let menuNodes = try nodes(menu?["Children"] as? [[String: Any]] ?? [])
        let otherNodes = try nodes(roots.filter { !Self.isRootContainer($0) })
        return BookmarkTree(bar: barNodes, other: menuNodes + otherNodes)
    }

    private static func isRootContainer(_ raw: [String: Any]) -> Bool {
        ["BookmarksBar", "BookmarksMenu"].contains(raw["Title"] as? String ?? "")
    }
    private static func isRegular(_ raw: [String: Any]) -> Bool {
        let title = raw["Title"] as? String ?? ""
        guard raw["ShouldOmitFromUI"] as? Bool != true,
              !title.hasPrefix("com.apple."), !title.hasPrefix("TabGroup"), title != "Tab Groups",
              raw["TabGroupUUID"] == nil, raw["WebBookmarkIdentifier"] == nil else { return false }
        return ["WebBookmarkTypeList", "WebBookmarkTypeLeaf"].contains(raw["WebBookmarkType"] as? String ?? "")
    }
}
