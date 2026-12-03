import Foundation
import SQLite3
import Darwin

/// Places v88 is the on-disk schema validated by the fixture suite. Firefox's
/// TEMP triggers do not live in places.sqlite; the relevant bookmark side
/// effects are deliberately applied below, inside the same transaction.
/// References (Mozilla primary sources):
/// https://searchfox.org/firefox-main/source/toolkit/components/places/Bookmarks.sys.mjs
/// https://searchfox.org/firefox-main/source/toolkit/components/places/nsPlacesTriggers.h
/// https://searchfox.org/firefox-main/source/toolkit/components/places/Helpers.cpp
/// https://searchfox.org/firefox-main/source/toolkit/profile/nsProfileLock.cpp
struct FirefoxBookmarkAdapter: BookmarkBrowserAdapter {
    let profile: BrowserProfile
    let backupDirectory: URL
    var isBrowserRunning: () -> Bool
    init(profile: BrowserProfile, backupDirectory: URL, isBrowserRunning: (() -> Bool)? = nil) {
        self.profile = profile; self.backupDirectory = backupDirectory
        self.isBrowserRunning = isBrowserRunning ?? { BookmarkFileIO.isRunning(.firefox) }
    }
    private var file: URL { profile.directory.appendingPathComponent("places.sqlite") }
    private let rootGUIDs = ["toolbar_____", "menu________", "unfiled_____", "mobile______"]
    private typealias Row = [String: String]

    private struct Model {
        var rows: [Row]
        var byID: [String: Row]
        var byGUID: [String: Row]
        var roots: [String: String]
        var managed: Set<String>
        var rootForID: [String: String]
        var tree: BookmarkTree
        var revision: String
    }
    func read() throws -> BookmarkSnapshot {
        let db = try PlacesConnection(file: file, writable: false)
        try db.execute("BEGIN")
        defer { try? db.execute("ROLLBACK") }
        let model = try load(db)
        return BookmarkSnapshot(profileID: profile.id, tree: model.tree, revision: model.revision)
    }
    private func load(_ db: PlacesConnection) throws -> Model {
        let rows = try db.query("SELECT b.*, p.url AS place_url FROM moz_bookmarks b LEFT JOIN moz_places p ON p.id=b.fk ORDER BY b.id")
        var byID: [String: Row] = [:], byGUID: [String: Row] = [:], roots: [String: String] = [:]
        for row in rows {
            guard let id = row["id"], let guid = row["guid"], !guid.isEmpty, byID[id] == nil, byGUID[guid] == nil else { throw BookmarkAccessError.invalidData("Identidade inválida ou duplicada no Firefox.") }
            byID[id] = row; byGUID[guid] = row
            if rootGUIDs.contains(guid) {
                guard row["type"] == "2" else { throw BookmarkAccessError.invalidData("Raiz Firefox inválida.") }
                roots[guid] = id
            }
        }
        guard roots.count == rootGUIDs.count else { throw BookmarkAccessError.invalidData("Raízes nativas do Firefox incompletas.") }
        let children = Dictionary(grouping: rows, by: { $0["parent"] ?? "" })
        var managed = Set<String>(), rootForID: [String: String] = [:]
        var visited = Set<String>()
        func decode(parent: String, root: String, depth: Int = 0) throws -> [BookmarkNode] {
            guard depth < 256 else { throw BookmarkAccessError.invalidData("Árvore Firefox profunda demais.") }
            return try (children[parent] ?? []).sorted { (Int($0["position"] ?? "") ?? 0) < (Int($1["position"] ?? "") ?? 0) }.compactMap { row in
                let id = row["id"]!
                guard visited.insert(id).inserted else { throw BookmarkAccessError.invalidData("Ciclo na árvore do Firefox.") }
                managed.insert(id); rootForID[id] = root
                if row["type"] == "3" { return nil } // Separators remain native and are retained during writes.
                let guid = row["guid"]!, title = row["title"] ?? ""
                if row["type"] == "1", let url = row["place_url"], !url.isEmpty {
                    return BookmarkNode(id: guid, title: title, url: url)
                }
                guard row["type"] == "2" else { throw BookmarkAccessError.invalidData("Tipo ou URL de favorito Firefox inválido.") }
                return BookmarkNode(id: guid, title: title, children: try decode(parent: id, root: root, depth: depth + 1))
            }
        }
        let bar = try decode(parent: roots["toolbar_____"]!, root: "toolbar_____")
        var other: [BookmarkNode] = []
        for guid in ["menu________", "unfiled_____", "mobile______"] { other += try decode(parent: roots[guid]!, root: guid) }
        let schema = try db.query("PRAGMA user_version")
        let tombstones = try db.query("SELECT * FROM moz_bookmarks_deleted ORDER BY guid")
        let bytes = try JSONSerialization.data(withJSONObject: ["rows": rows, "tombstones": tombstones, "schema": schema], options: [.sortedKeys])
        return Model(rows: rows, byID: byID, byGUID: byGUID, roots: roots, managed: managed, rootForID: rootForID, tree: BookmarkTree(bar: bar, other: other), revision: BookmarkFileIO.revision(bytes))
    }
    func write(_ requested: BookmarkTree, expectedRevision: String) throws -> BookmarkWriteResult {
        guard !isBrowserRunning() else { throw BookmarkAccessError.browserRunning(profile.browser.name) }
        try BookmarkFileIO.validate(requested)
        // Match Firefox's macOS profile lock (nsProfileLock::LockWithFcntl).
        // Keeping this lock held also prevents Firefox from starting this profile
        // between the running-process check and the SQLite commit.
        let profileLock = try FirefoxProfileLock(directory: profile.directory)
        defer { profileLock.release() }
        guard !isBrowserRunning() else { throw BookmarkAccessError.browserRunning(profile.browser.name) }
        let db = try PlacesConnection(file: file, writable: true)
        try validateSchema(db)
        let initial = try load(db)
        guard initial.revision == expectedRevision else { throw BookmarkAccessError.changedDuringSync }
        try db.backup(to: backupDirectory)
        try db.execute("BEGIN EXCLUSIVE")
        var committed = false
        defer { if !committed { try? db.execute("ROLLBACK") } }
        guard !isBrowserRunning() else { throw BookmarkAccessError.browserRunning(profile.browser.name) }
        let model = try load(db)
        guard model.revision == expectedRevision else { throw BookmarkAccessError.changedDuringSync }
        let now = String(Int64(Date().timeIntervalSince1970 * 1000) * 1000)
        struct Desired {
            var id: String
            var guid: String
            var parent: String
            var position: Int
            var title: String?
            var url: String?
            var type: String
        }
        var desired: [String: Desired] = [:]
        var order: [String] = []
        var mapping: [String: String] = [:]
        var nextID = model.rows.compactMap { Int64($0["id"] ?? "") }.max() ?? 0
        var children: [String: [String]] = [:]
        func stage(_ nodes: [BookmarkNode], parent: String, root: String) {
            for node in nodes {
                let old = model.byGUID[node.id].flatMap { model.managed.contains($0["id"]!) && $0["type"] != "3" ? $0 : nil }
                let id: String, guid: String
                if let old { id = old["id"]!; guid = old["guid"]! }
                else { nextID += 1; id = String(nextID); guid = Self.newGUID() }
                mapping[node.id] = guid
                desired[id] = Desired(id: id, guid: guid, parent: parent, position: 0, title: node.title, url: node.url, type: node.url == nil ? "2" : "1")
                order.append(id); children[parent, default: []].append(id)
                if node.isFolder { children[id] = []; stage(node.children, parent: id, root: root) }
            }
        }
        for id in model.roots.values { children[id] = [] }
        stage(requested.bar, parent: model.roots["toolbar_____"]!, root: "toolbar_____")
        stage(requested.other, parent: model.roots["unfiled_____"]!, root: "unfiled_____")
        // Keep separators in surviving folders, including their native GUIDs and
        // relative positions. A removed folder's separators are removed with it.
        for row in model.rows where model.managed.contains(row["id"]!) && row["type"] == "3" {
            let parent = row["parent"]!
            if children[parent] != nil {
                let id = row["id"]!
                let position = min(Int(row["position"] ?? "") ?? 0, children[parent]!.count)
                children[parent]!.insert(id, at: position)
                desired[id] = Desired(id: id, guid: row["guid"]!, parent: parent, position: position, title: row["title"], url: nil, type: "3")
            }
        }
        for (parent, ids) in children {
            for (position, id) in ids.enumerated() { desired[id]?.parent = parent; desired[id]?.position = position }
        }
        var changedParents = Set<String>()
        for (parent, ids) in children {
            let oldIDs = model.rows.filter { $0["parent"] == parent }.sorted { (Int($0["position"] ?? "") ?? 0) < (Int($1["position"] ?? "") ?? 0) }.compactMap { $0["id"] }
            if oldIDs != ids { changedParents.insert(parent) }
        }
        let removed = model.managed.filter { desired[$0] == nil }
        let hasKeywords = try db.tableExists("moz_keywords")
        var removedPlaces = Set<String>()
        // Decrement the same foreign references as Firefox's TEMP triggers.
        for id in removed {
            let row = model.byID[id]!
            if let fk = row["fk"] { try updatePlace(db, id: fk, delta: -1); removedPlaces.insert(fk) }
            if row["syncStatus"] == "2" {
                try db.execute("INSERT INTO moz_bookmarks_deleted(guid,dateRemoved) VALUES(?,?)", [row["guid"], now])
            }
            if try db.tableExists("moz_items_annos") { try db.execute("DELETE FROM moz_items_annos WHERE item_id=?", [id]) }
            try db.execute("DELETE FROM moz_bookmarks WHERE id=?", [id])
            if let parent = row["parent"], desired[parent] != nil || model.roots.values.contains(parent) { changedParents.insert(parent) }
        }
        // Parents precede descendants for inserts. Separators are existing rows.
        let writeOrder = order + desired.keys.filter { desired[$0]?.type == "3" }.sorted()
        for id in writeOrder {
            let item = desired[id]!
            let old = model.byID[id]
            let fk = try item.url.map { try placeID(db, url: $0) }
            let unchanged = old?["type"] == item.type && old?["title"] == item.title && old?["place_url"] == item.url && old?["parent"] == item.parent && old?["position"] == String(item.position)
            if unchanged { continue }
            if let old {
                guard old["type"] == item.type else { throw BookmarkAccessError.invalidData("O Firefox não permite mudar o tipo de um favorito existente; recrie o item.") }
                if old["fk"] != fk {
                    if let oldFK = old["fk"] { try updatePlace(db, id: oldFK, delta: -1) }
                    if let fk { try updatePlace(db, id: fk, delta: 1) }
                    if hasKeywords, let oldFK = old["fk"], let fk {
                        try reassignKeywords(db, from: oldFK, to: fk)
                    }
                }
                try db.execute("UPDATE moz_bookmarks SET type=?,fk=?,parent=?,position=?,title=?,lastModified=?,syncChangeCounter=syncChangeCounter+1 WHERE id=?", [item.type, fk, item.parent, String(item.position), item.title, now, id])
                if let parent = old["parent"], old["parent"] != item.parent { changedParents.insert(parent) }
            } else {
                try db.execute("INSERT INTO moz_bookmarks(id,type,fk,parent,position,title,dateAdded,lastModified,guid,syncStatus,syncChangeCounter) VALUES(?,?,?,?,?,?,?,?,?,1,1)", [id, item.type, fk, item.parent, String(item.position), item.title, now, now, item.guid])
                try db.execute("DELETE FROM moz_bookmarks_deleted WHERE guid=?", [item.guid])
                if let fk { try updatePlace(db, id: fk, delta: 1) }
            }
            changedParents.insert(item.parent)
        }
        if hasKeywords {
            let tagsRoot = model.byGUID["tags________"]?["id"] ?? "-1"
            for fk in removedPlaces {
                let keywords = try db.query("SELECT id FROM moz_keywords WHERE place_id=?", [fk])
                let tags = try db.query("SELECT b.id FROM moz_bookmarks b JOIN moz_bookmarks p ON b.parent=p.id WHERE b.fk=? AND p.parent=?", [fk, tagsRoot])
                let count = try db.query("SELECT foreign_count FROM moz_places WHERE id=?", [fk]).first.flatMap { Int($0["foreign_count"] ?? "") }
                if !keywords.isEmpty, count == keywords.count + tags.count {
                    try db.execute("DELETE FROM moz_keywords WHERE place_id=?", [fk])
                    try db.execute("UPDATE moz_places SET foreign_count=foreign_count-? WHERE id=?", [String(keywords.count), fk])
                }
            }
        }
        // Firefox also marks ancestors modified. Increase each once per batch;
        // counters count pending changes, not a required number of individual edits.
        var ancestors = changedParents
        for parent in changedParents {
            var current: String? = parent
            var seen = Set<String>()
            while let id = current, seen.insert(id).inserted {
                ancestors.insert(id)
                let next = desired[id]?.parent ?? model.byID[id]?["parent"]
                current = next == "0" ? nil : next
            }
        }
        for id in ancestors where !removed.contains(id) {
            try db.execute("UPDATE moz_bookmarks SET lastModified=?,syncChangeCounter=syncChangeCounter+1 WHERE id=? AND type=2", [now, id])
        }
        // Reordering changes separator identities in Firefox Sync's positional
        // representation even though separators are omitted from our shared tree.
        for parent in changedParents {
            try db.execute("UPDATE moz_bookmarks SET syncChangeCounter=syncChangeCounter+1 WHERE parent=? AND type=3", [parent])
        }
        guard !isBrowserRunning() else { throw BookmarkAccessError.browserRunning(profile.browser.name) }
        try db.execute("COMMIT"); committed = true
        return BookmarkWriteResult(snapshot: try read(), idMapping: mapping)
    }

    private func validateSchema(_ db: PlacesConnection) throws {
        guard try db.query("PRAGMA user_version").first?["user_version"] == "88" else {
            throw BookmarkAccessError.unavailable("Esta versão do banco de favoritos do Firefox ainda não é suportada para gravação (suporte: Places 88).")
        }
        let requirements: [String: Set<String>] = [
            "moz_bookmarks": ["id", "type", "fk", "parent", "position", "title", "dateAdded", "lastModified", "guid", "syncStatus", "syncChangeCounter"],
            "moz_places": ["id", "url", "rev_host", "guid", "foreign_count", "url_hash", "hidden", "frecency", "origin_id", "recalc_frecency", "recalc_alt_frecency"],
            "moz_origins": ["id", "prefix", "host", "frecency", "recalc_frecency", "recalc_alt_frecency"],
            "moz_bookmarks_deleted": ["guid", "dateRemoved"]
        ]
        for (table, columns) in requirements {
            let existing = Set(try db.query("PRAGMA table_info(\(table))").compactMap { $0["name"] })
            guard columns.isSubset(of: existing) else { throw BookmarkAccessError.invalidData("Estrutura Places incompatível em \(table). Nenhuma alteração foi aplicada.") }
        }
        guard try db.query("SELECT name FROM sqlite_master WHERE type='trigger' AND tbl_name IN ('moz_bookmarks','moz_places','moz_origins','moz_bookmarks_deleted')").isEmpty else {
            throw BookmarkAccessError.unavailable("Banco Firefox com triggers persistentes desconhecidos; gravação suspensa para preservar a integridade.")
        }
    }
    private func updatePlace(_ db: PlacesConnection, id: String, delta: Int) throws {
        // Mozilla nsPlacesTriggers.h: foreign_count + hidden + frecency flags.
        try db.execute("UPDATE moz_places SET foreign_count=foreign_count+?, hidden=CASE WHEN ? > 0 THEN (url LIKE 'place:%') ELSE hidden END, frecency=CASE WHEN ? > 0 AND frecency=-1 THEN CASE WHEN url LIKE 'place:%' THEN 0 ELSE 1 END ELSE frecency END,recalc_frecency=(url NOT LIKE 'place:%'),recalc_alt_frecency=(url NOT LIKE 'place:%') WHERE id=?", [String(delta), String(delta), String(delta), id])
        guard try db.query("SELECT foreign_count FROM moz_places WHERE id=?", [id]).first.flatMap({ Int($0["foreign_count"] ?? "") }).map({ $0 >= 0 }) == true else { throw BookmarkAccessError.invalidData("Contagem de referências inválida no Firefox; transação revertida.") }
    }
    private func reassignKeywords(_ db: PlacesConnection, from oldID: String, to newID: String) throws {
        let source = try db.query("SELECT id FROM moz_keywords WHERE place_id=?", [oldID])
        guard !source.isEmpty else { return }
        let destination = try db.query("SELECT id FROM moz_keywords WHERE place_id=?", [newID])
        try db.execute("DELETE FROM moz_keywords WHERE place_id=?", [newID])
        try db.execute("UPDATE moz_keywords SET place_id=? WHERE place_id=?", [newID, oldID])
        // The keyword TEMP triggers only adjust foreign_count, not history or
        // visit state. Keep post_data and keyword IDs from the original rows.
        try db.execute("UPDATE moz_places SET foreign_count=foreign_count-? WHERE id=?", [String(source.count), oldID])
        try db.execute("UPDATE moz_places SET foreign_count=foreign_count+? WHERE id=?", [String(source.count - destination.count), newID])
        // Reassignment changes the synced keyword property on every bookmark
        // for both URLs, including bookmarks whose title/URL did not change.
        try db.execute("UPDATE moz_bookmarks SET syncChangeCounter=syncChangeCounter+1 WHERE type=1 AND (fk=? OR fk=?)", [oldID, newID])
    }
    private func placeID(_ db: PlacesConnection, url: String) throws -> String {
        if let row = try db.query("SELECT id FROM moz_places WHERE url=? LIMIT 1", [url]).first { return row["id"]! }
        guard !url.contains("\0") else { throw BookmarkAccessError.invalidData("URL contém caractere inválido.") }
        let origin = Self.origin(url)
        try db.execute("INSERT INTO moz_origins(prefix,host,frecency,recalc_frecency,recalc_alt_frecency) VALUES(?,?,-1,1,1) ON CONFLICT(host,prefix) DO UPDATE SET recalc_frecency=1,recalc_alt_frecency=1", [origin.prefix, origin.host])
        let originID = try db.query("SELECT id FROM moz_origins WHERE host=? AND prefix=?", [origin.host, origin.prefix]).first?["id"]
        let host = URL(string: url)?.host ?? ""
        let reversed = host.isEmpty ? nil : String(host.reversed()) + "."
        try db.execute("INSERT INTO moz_places(url,rev_host,guid,url_hash,origin_id,recalc_frecency,recalc_alt_frecency) VALUES(?,?,?,?,?,1,1)", [url, reversed, Self.newGUID(), String(Self.urlHash(url)), originID])
        return String(sqlite3_last_insert_rowid(db.handle))
    }
    private static func newGUID() -> String {
        Data((0..<9).map { _ in UInt8.random(in: 0...255) }).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }
    /// Persisted Mozilla Places HashURL algorithm, including its 1500-byte cap.
    static func urlHash(_ value: String) -> UInt64 {
        func hash(_ bytes: ArraySlice<UInt8>) -> UInt32 {
            bytes.reduce(UInt32(0)) { h, c in (((h << 5) | (h >> 27)) ^ UInt32(c)) &* 0x9e3779b9 }
        }
        let bytes = Array(value.utf8)
        let low = UInt64(hash(bytes.prefix(1500)))
        if let colon = bytes.prefix(50).firstIndex(of: 58) { return (UInt64(hash(bytes[..<colon]) & 0xffff) << 32) + low }
        return low
    }
    private static func origin(_ value: String) -> (prefix: String, host: String) {
        // Same bounded string slicing as SQLFunctions.cpp, without normalizing
        // or re-encoding an existing Places URL.
        let bytes = Array(value.utf8)
        var prefixEnd = 0
        if let colon = bytes.prefix(64).firstIndex(of: 58) {
            prefixEnd = colon + 1
            if bytes.count > colon + 2, bytes[colon + 1] == 47, bytes[colon + 2] == 47 { prefixEnd += 2 }
        }
        var start = prefixEnd, end = prefixEnd
        while end < bytes.count, ![47, 63, 35].contains(bytes[end]) {
            if bytes[end] == 64 { start = end + 1 }; end += 1
        }
        return (String(decoding: bytes[..<prefixEnd], as: UTF8.self), String(decoding: bytes[start..<end], as: UTF8.self))
    }
}

private final class PlacesConnection {
    let handle: OpaquePointer
    init(file: URL, writable: Bool) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { throw BookmarkAccessError.unavailable("Banco places.sqlite não encontrado neste perfil.") }
        var opened: OpaquePointer?
        let flags = (writable ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY) | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(file.path, &opened, flags, nil)
        guard result == SQLITE_OK, let opened else {
            if let opened { sqlite3_close(opened) }
            throw BookmarkAccessError.unavailable("Não foi possível abrir places.sqlite com segurança (SQLite \(result)).")
        }
        handle = opened
        sqlite3_busy_timeout(handle, 2500)
    }
    deinit { sqlite3_close(handle) }
    func query(_ sql: String, _ bindings: [String?] = []) throws -> [[String: String]] {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else { throw failure() }
        defer { sqlite3_finalize(prepared) }
        for (offset, value) in bindings.enumerated() {
            let result: Int32
            if let value {
                result = value.withCString { sqlite3_bind_text(prepared, Int32(offset + 1), $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            } else { result = sqlite3_bind_null(prepared, Int32(offset + 1)) }
            guard result == SQLITE_OK else { throw failure() }
        }
        var rows: [[String: String]] = []
        var result = sqlite3_step(prepared)
        while result == SQLITE_ROW {
            var row: [String: String] = [:]
            for index in 0..<sqlite3_column_count(prepared) where sqlite3_column_type(prepared, index) != SQLITE_NULL {
                if let text = sqlite3_column_text(prepared, index) { row[String(cString: sqlite3_column_name(prepared, index))] = String(cString: text) }
            }
            rows.append(row); result = sqlite3_step(prepared)
        }
        guard result == SQLITE_DONE else { throw failure() }
        return rows
    }
    func execute(_ sql: String, _ bindings: [String?] = []) throws { _ = try query(sql, bindings) }
    func tableExists(_ name: String) throws -> Bool { try !query("SELECT name FROM sqlite_master WHERE type='table' AND name=?", [name]).isEmpty }
    private func failure() -> BookmarkAccessError {
        // Avoid exposing SQL, URLs or titles in diagnostics.
        .unavailable("Falha ao acessar favoritos Firefox (SQLite \(sqlite3_errcode(handle))). Nenhuma transação parcial foi confirmada.")
    }
    func backup(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("Firefox-\(UUID().uuidString)-places.sqlite")
        var destination: OpaquePointer?
        guard sqlite3_open_v2(file.path, &destination, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let destination else { throw failure() }
        defer { sqlite3_close(destination) }
        guard let backup = sqlite3_backup_init(destination, "main", handle, "main") else { throw failure() }
        let result = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard result == SQLITE_DONE, finish == SQLITE_OK else { throw BookmarkAccessError.unavailable("Não foi possível criar o backup consistente do Firefox (SQLite \(result)).") }
        // sqlite3_backup copies the source's WAL header. Convert the backup
        // itself to DELETE mode so it is a standalone, read-only-restorable file
        // and never depends on transient -wal/-shm companions.
        guard sqlite3_exec(destination, "PRAGMA journal_mode=DELETE", nil, nil, nil) == SQLITE_OK else {
            throw BookmarkAccessError.unavailable("Não foi possível finalizar o backup autossuficiente do Firefox.")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

private final class FirefoxProfileLock {
    private var descriptor: Int32
    init(directory: URL) throws {
        descriptor = open(directory.appendingPathComponent(".parentlock").path, O_WRONLY | O_CREAT, 0o600)
        guard descriptor >= 0 else { throw BookmarkAccessError.unavailable("Não foi possível obter o bloqueio do perfil Firefox.") }
        var lock = flock()
        lock.l_start = 0; lock.l_len = 0; lock.l_type = Int16(F_WRLCK); lock.l_whence = Int16(SEEK_SET)
        guard fcntl(descriptor, F_SETLK, &lock) != -1 else {
            close(descriptor); descriptor = -1
            throw BookmarkAccessError.browserRunning("Firefox")
        }
    }
    func release() { if descriptor >= 0 { close(descriptor); descriptor = -1 } }
    deinit { release() }
}
