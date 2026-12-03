import XCTest
import Foundation
import SQLite3
@testable import BookmarkSyncCore

final class BrowserAdapterTests: XCTestCase {
    var temporary: URL!
    override func setUpWithError() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent("bookmark-adapter-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: temporary) }
    func profile(_ kind: BrowserKind) -> BrowserProfile {
        BrowserProfile(id: kind.rawValue + ":fixture", browser: kind, name: "Fixture", directory: temporary)
    }
    var backups: URL { temporary.appendingPathComponent("backups") }
    func plist(_ value: [String: Any]) throws {
        try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
            .write(to: temporary.appendingPathComponent("Bookmarks.plist"))
    }
    func safariFixture() throws {
        try plist([
            "WebBookmarkType": "WebBookmarkTypeList", "WebBookmarkUUID": "root", "Sync": ["opaque": "root-state"],
            "Children": [
                ["Title": "History", "WebBookmarkType": "WebBookmarkTypeProxy", "WebBookmarkUUID": "history", "WebBookmarkIdentifier": "History"],
                ["Title": "BookmarksBar", "WebBookmarkType": "WebBookmarkTypeList", "WebBookmarkUUID": "bar", "Sync": ["opaque": "bar-state"], "Children": [
                    ["WebBookmarkType": "WebBookmarkTypeLeaf", "WebBookmarkUUID": "existing", "URLString": "https://old.test/", "URIDictionary": ["title": "Original", "extra": "keep"], "Sync": ["opaque": "leaf-state"]]
                ]],
                ["Title": "BookmarksMenu", "WebBookmarkType": "WebBookmarkTypeList", "WebBookmarkUUID": "menu"],
                ["Title": "com.apple.ReadingList", "WebBookmarkType": "WebBookmarkTypeList", "WebBookmarkUUID": "reading", "ShouldOmitFromUI": true, "Children": [["URLString": "https://reading.test/", "ReadingList": ["DateAdded": Date(timeIntervalSince1970: 0)]]]],
                ["Title": "Tab Groups", "WebBookmarkType": "WebBookmarkTypeList", "WebBookmarkUUID": "tabs", "ShouldOmitFromUI": true, "customTabData": "keep"]
            ]
        ])
    }
    func testSafariMapsRootsAndPreservesNativeIdentityAndSpecialMetadata() throws {
        try safariFixture()
        let adapter = SafariBookmarkAdapter(profile: profile(.safari), backupDirectory: backups)
        let before = try adapter.read()
        XCTAssertEqual(before.tree.bar.map(\.id), ["existing"])
        XCTAssertTrue(before.tree.other.isEmpty)
        var desired = before.tree
        desired.bar[0].title = "Edited"
        desired.other = [BookmarkNode(id: "requested-folder", title: "Folder", children: [BookmarkNode(id: "requested-url", title: "New", url: "https://new.test/")])]
        let result = try adapter.write(desired, expectedRevision: before.revision)
        XCTAssertEqual(result.snapshot.tree.bar[0].id, "existing")
        XCTAssertEqual(result.snapshot.tree.bar[0].title, "Edited")
        XCTAssertEqual(result.snapshot.tree.other[0].id, result.idMapping["requested-folder"])
        let data = try Data(contentsOf: temporary.appendingPathComponent("Bookmarks.plist"))
        var format = PropertyListSerialization.PropertyListFormat.xml
        let root = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: &format) as? [String: Any])
        XCTAssertEqual(format, .binary)
        XCTAssertEqual((root["Sync"] as? [String: String])?["opaque"], "root-state")
        let children = try XCTUnwrap(root["Children"] as? [[String: Any]])
        XCTAssertEqual(children.first?["WebBookmarkUUID"] as? String, "history")
        XCTAssertEqual(children.filter { $0["customTabData"] != nil }.count, 1)
        XCTAssertEqual(children.filter { $0["Title"] as? String == "com.apple.ReadingList" }.count, 1)
        let bar = try XCTUnwrap(children.first { $0["Title"] as? String == "BookmarksBar" })
        let leaf = try XCTUnwrap((bar["Children"] as? [[String: Any]])?.first)
        XCTAssertEqual((leaf["Sync"] as? [String: String])?["opaque"], "leaf-state")
        XCTAssertEqual((leaf["URIDictionary"] as? [String: String])?["extra"], "keep")
        XCTAssertTrue(children.contains { $0["WebBookmarkUUID"] as? String == result.idMapping["requested-folder"] })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil).count, 1)
    }
    func testSafariRejectsConcurrentChangeAndInvalidInput() throws {
        try safariFixture()
        let adapter = SafariBookmarkAdapter(profile: profile(.safari), backupDirectory: backups)
        let before = try adapter.read()
        try plist(["unexpected": "do not overwrite"])
        let changed = try Data(contentsOf: temporary.appendingPathComponent("Bookmarks.plist"))
        XCTAssertThrowsError(try adapter.write(before.tree, expectedRevision: before.revision))
        XCTAssertEqual(try Data(contentsOf: temporary.appendingPathComponent("Bookmarks.plist")), changed)
        XCTAssertThrowsError(try adapter.read())
    }
    func chromiumFixture(file: String = "AccountBookmarks", suffix: String = "account", metadata: String? = nil) throws {
        func root(_ name: String, id: String, children: [[String: Any]] = []) -> [String: Any] {
            ["id": id, "guid": UUID().uuidString.lowercased(), "name": name, "type": "folder", "children": children, "date_added": "1", "date_modified": "2"]
        }
        var document: [String: Any] = ["version": 1, "checksum": "old", "custom": "preserve", "roots": [
            "bookmark_bar": root("Bookmarks bar", id: "1", children: [["id": suffix == "local" ? "5" : "4", "guid": suffix, "name": suffix, "type": "url", "url": "https://example.test/", "meta_info": ["opaque": "keep"], "date_added": "1"]]),
            "other": root("Other bookmarks", id: "2"), "synced": root("Mobile bookmarks", id: "3")
        ]]
        if let metadata { document["sync_metadata"] = metadata }
        try JSONSerialization.data(withJSONObject: document).write(to: temporary.appendingPathComponent(file))
    }
    func testChromiumSupportsAccountOnlyAndPreservesMetadataAndChecksum() throws {
        try chromiumFixture()
        let adapter = ChromiumBookmarkAdapter(profile: profile(.chrome), backupDirectory: backups, isBrowserRunning: { false })
        let before = try adapter.read()
        XCTAssertEqual(before.tree.bar.map(\.title), ["account"])
        var desired = before.tree
        desired.bar[0].title = "Edited 🦊"
        desired.other.append(BookmarkNode(id: "new", title: "New", url: "https://new.test/"))
        let result = try adapter.write(desired, expectedRevision: before.revision)
        XCTAssertEqual(result.snapshot.tree.bar[0].id, before.tree.bar[0].id)
        XCTAssertEqual(result.snapshot.tree.other[0].id, result.idMapping["new"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.appendingPathComponent("Bookmarks").path))
        let data = try Data(contentsOf: temporary.appendingPathComponent("AccountBookmarks"))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(document["custom"] as? String, "preserve")
        XCTAssertEqual((document["checksum"] as? String)?.count, 32)
        XCTAssertNotEqual(document["checksum"] as? String, "old")
        let roots = try XCTUnwrap(document["roots"] as? [String: [String: Any]])
        let leaf = try XCTUnwrap((roots["bookmark_bar"]?["children"] as? [[String: Any]])?.first)
        XCTAssertEqual(leaf["guid"] as? String, "account")
        XCTAssertEqual((leaf["meta_info"] as? [String: String])?["opaque"], "keep")
    }
    func testChromiumReadsBothStoresAndKeepsExistingStoreWhenMoved() throws {
        try chromiumFixture()
        try chromiumFixture(file: "Bookmarks", suffix: "local")
        let adapter = ChromiumBookmarkAdapter(profile: profile(.chrome), backupDirectory: backups, isBrowserRunning: { false })
        let before = try adapter.read()
        XCTAssertEqual(Set(before.tree.bar.map(\.title)), ["account", "local"])
        var tree = before.tree
        let local = try XCTUnwrap(tree.bar.first { $0.title == "local" })
        tree.bar.removeAll { $0.id == local.id }
        tree.other.append(local)
        let result = try adapter.write(tree, expectedRevision: before.revision)
        XCTAssertEqual(result.snapshot.tree.other.first?.id, local.id)
        let localDoc = try JSONSerialization.jsonObject(with: Data(contentsOf: temporary.appendingPathComponent("Bookmarks"))) as! [String: Any]
        let roots = localDoc["roots"] as! [String: [String: Any]]
        XCTAssertEqual((roots["other"]?["children"] as? [[String: Any]])?.count, 1)
    }
    func testChromiumRunningGuardLeavesFilesUntouched() throws {
        try chromiumFixture()
        let adapter = ChromiumBookmarkAdapter(profile: profile(.chrome), backupDirectory: backups, isBrowserRunning: { true })
        let before = try adapter.read()
        let bytes = try Data(contentsOf: temporary.appendingPathComponent("AccountBookmarks"))
        XCTAssertThrowsError(try adapter.write(BookmarkTree(), expectedRevision: before.revision)) { error in
            guard case BookmarkAccessError.browserRunning = error else { return XCTFail("Unexpected: \(error)") }
        }
        XCTAssertEqual(try Data(contentsOf: temporary.appendingPathComponent("AccountBookmarks")), bytes)
    }
    func testMissingBookmarkFilesNeverBecomeEmptySnapshots() throws {
        XCTAssertThrowsError(try SafariBookmarkAdapter(profile: profile(.safari), backupDirectory: backups).read())
        XCTAssertThrowsError(try ChromiumBookmarkAdapter(profile: profile(.chrome), backupDirectory: backups, isBrowserRunning: { false }).read())
        XCTAssertThrowsError(try FirefoxBookmarkAdapter(profile: profile(.firefox), backupDirectory: backups, isBrowserRunning: { false }).read())
    }
    func testDiscoveryFindsAccountOnlyAndFirefoxINIProfiles() throws {
        let home = temporary.appendingPathComponent("home")
        let chrome = home.appendingPathComponent("Library/Application Support/Google/Chrome/Profile 2")
        let firefox = home.appendingPathComponent("Library/Application Support/Firefox")
        try FileManager.default.createDirectory(at: chrome, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: chrome.appendingPathComponent("AccountBookmarks"))
        try FileManager.default.createDirectory(at: firefox.appendingPathComponent("Profiles/fixture"), withIntermediateDirectories: true)
        try Data().write(to: firefox.appendingPathComponent("Profiles/fixture/places.sqlite"))
        try Data("[Profile0]\nName=Work\nIsRelative=1\nPath=Profiles/fixture\n".utf8).write(to: firefox.appendingPathComponent("profiles.ini"))
        let profiles = BrowserProfileDiscovery.discover(home: home, applicationsRoot: temporary.appendingPathComponent("Applications"))
        XCTAssertTrue(profiles.contains { $0.browser == .chrome && $0.directory.resolvingSymlinksInPath().path == chrome.resolvingSymlinksInPath().path }, "Found: \(profiles.map { $0.directory.path }); expected: \(chrome.path)")
        XCTAssertTrue(profiles.contains { $0.browser == .firefox && $0.name == "Work" })
    }
    func installedBrowserFixture(_ app: String) throws -> URL {
        let applications = temporary.appendingPathComponent("Applications")
        try FileManager.default.createDirectory(at: applications.appendingPathComponent(app), withIntermediateDirectories: true)
        return applications
    }
    func testDiscoveryShowsInstalledBrowsersWhenAppIdentityCannotReadTheirData() throws {
        let applications = try installedBrowserFixture("Google Chrome.app")
        _ = try installedBrowserFixture("Firefox.app")
        let home = temporary.appendingPathComponent("home")
        for suffix in ["Google/Chrome", "Firefox"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Application Support/" + suffix), withIntermediateDirectories: true)
        }
        let live = BrowserProfileDiscovery.Reader.live
        var denied = live
        denied.readData = { url in
            if ["Local State", "profiles.ini"].contains(url.lastPathComponent) { throw NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)) }
            return try live.readData(url)
        }
        denied.contentsOfDirectory = { url in
            if url.lastPathComponent == "Chrome" { throw NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)) }
            return try live.contentsOfDirectory(url)
        }
        let profiles = BrowserProfileDiscovery.discover(home: home, applicationsRoot: applications, reader: denied)
        XCTAssertEqual(Set(profiles.map(\.browser)), [.chrome, .firefox])
        for profile in profiles {
            XCTAssertTrue(profile.id.contains(":unavailable:"))
            XCTAssertEqual(profile.name, "Perfis indisponíveis")
            XCTAssertTrue(profile.discoveryIssue?.contains("Acesso Total ao Disco") == true)
            XCTAssertFalse(profile.directory.lastPathComponent == "Default")
        }
        XCTAssertEqual(profiles.map(\.id), BrowserProfileDiscovery.discover(home: home, applicationsRoot: applications, reader: denied).map(\.id))
    }
    func testDiscoveryDistinguishesMissingDataFromPermissionDenied() throws {
        let applications = try installedBrowserFixture("Google Chrome.app")
        let profiles = BrowserProfileDiscovery.discover(home: temporary.appendingPathComponent("unused-home"), applicationsRoot: applications)
        let chrome = try XCTUnwrap(profiles.first { $0.browser == .chrome })
        XCTAssertNotNil(chrome.discoveryIssue)
        XCTAssertFalse(chrome.discoveryIssue?.contains("Acesso Total ao Disco") == true)
        XCTAssertTrue(chrome.id.contains(":unavailable:"))
    }
    func testDiscoveryRefreshReplacesDeniedPlaceholderWithRealProfiles() throws {
        let applications = try installedBrowserFixture("Google Chrome.app")
        let home = temporary.appendingPathComponent("home")
        let root = home.appendingPathComponent("Library/Application Support/Google/Chrome")
        let actual = root.appendingPathComponent("Profile 2")
        try FileManager.default.createDirectory(at: actual, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: actual.appendingPathComponent("AccountBookmarks"))
        let live = BrowserProfileDiscovery.Reader.live
        var denied = live
        denied.contentsOfDirectory = { _ in throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)) }
        let blocked = BrowserProfileDiscovery.discover(home: home, applicationsRoot: applications, reader: denied)
        XCTAssertEqual(blocked.count, 1)
        XCTAssertNotNil(blocked[0].discoveryIssue)
        let refreshed = BrowserProfileDiscovery.discover(home: home, applicationsRoot: applications)
        XCTAssertEqual(refreshed.count, 1)
        XCTAssertNil(refreshed[0].discoveryIssue)
        XCTAssertEqual(refreshed[0].directory.resolvingSymlinksInPath().path, actual.resolvingSymlinksInPath().path)
        XCTAssertNotEqual(refreshed[0].id, blocked[0].id)
    }
    func testDiscoveryRetainsKnownProfileWhenBookmarkAccessIsDenied() throws {
        let applications = try installedBrowserFixture("Google Chrome.app")
        let home = temporary.appendingPathComponent("home")
        let actual = home.appendingPathComponent("Library/Application Support/Google/Chrome/Profile 7")
        try FileManager.default.createDirectory(at: actual, withIntermediateDirectories: true)
        let file = actual.appendingPathComponent("AccountBookmarks")
        try Data("{}".utf8).write(to: file)
        let live = BrowserProfileDiscovery.Reader.live
        var denied = live
        denied.checkReadable = { url in
            if url.lastPathComponent == "AccountBookmarks" { throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError) }
            try live.checkReadable(url)
        }
        let profiles = BrowserProfileDiscovery.discover(home: home, applicationsRoot: applications, reader: denied)
        let profile = try XCTUnwrap(profiles.first)
        XCTAssertEqual(profile.directory.resolvingSymlinksInPath().path, actual.resolvingSymlinksInPath().path)
        XCTAssertFalse(profile.id.contains(":unavailable:"))
        XCTAssertTrue(profile.discoveryIssue?.contains("Acesso Total ao Disco") == true)
    }
    func testDiscoveryDoesNotTreatInvalidConfigurationAsNoInstalledBrowser() throws {
        let applications = try installedBrowserFixture("Firefox.app")
        let home = temporary.appendingPathComponent("home")
        let root = home.appendingPathComponent("Library/Application Support/Firefox")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data([0xff, 0xfe, 0xff]).write(to: root.appendingPathComponent("profiles.ini"))
        let profiles = BrowserProfileDiscovery.discover(home: home, applicationsRoot: applications)
        XCTAssertEqual(profiles.count, 1)
        XCTAssertEqual(profiles[0].browser, .firefox)
        XCTAssertNotNil(profiles[0].discoveryIssue)
        XCTAssertFalse(profiles[0].discoveryIssue?.contains("Acesso Total ao Disco") == true)
    }
    func testUnavailableDiscoveryProfileCannotCreateOrReadEmptySnapshot() throws {
        let profile = BrowserProfile(id: "chrome:unavailable:test", browser: .chrome, name: "Perfis indisponíveis", directory: temporary, discoveryIssue: "Acesso bloqueado pelo macOS. Autorize Acesso Total ao Disco.")
        let adapter = BookmarkAdapterFactory.make(profile: profile, backupDirectory: backups)
        XCTAssertThrowsError(try adapter.read()) { error in
            XCTAssertTrue(error.localizedDescription.contains("Acesso bloqueado"))
        }
        XCTAssertThrowsError(try adapter.write(BookmarkTree(), expectedRevision: "empty"))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil).isEmpty)
    }
    func testBrowserProfileDecodesSavedStateWithoutDiscoveryIssue() throws {
        let original = profile(.chrome)
        let encoded = try JSONEncoder().encode(original)
        var json = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        json.removeValue(forKey: "discoveryIssue")
        let decoded = try JSONDecoder().decode(BrowserProfile.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.id, original.id)
        XCTAssertNil(decoded.discoveryIssue)
    }
    func database(_ body: (OpaquePointer) throws -> Void) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(temporary.appendingPathComponent("places.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        try body(try XCTUnwrap(db))
    }
    func sql(_ db: OpaquePointer, _ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(db, sql, nil, nil, &error)
        let message = error.map { String(cString: $0) } ?? "SQL failed"
        sqlite3_free(error)
        guard result == SQLITE_OK else { throw NSError(domain: message, code: Int(result)) }
    }
    func scalar(_ db: OpaquePointer, _ sql: String) -> Int64 {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { XCTFail("SQLite fixture query: \(String(cString: sqlite3_errmsg(db)))"); return -999 }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return -998 }
        return sqlite3_column_int64(statement, 0)
    }
    func firefoxFixture() throws {
        try database { db in
            try sql(db, """
                PRAGMA user_version=88;
                CREATE TABLE moz_places(id INTEGER PRIMARY KEY,url TEXT,title TEXT,rev_host TEXT,visit_count INTEGER DEFAULT 0,hidden INTEGER NOT NULL DEFAULT 0,typed INTEGER DEFAULT 0,frecency INTEGER NOT NULL DEFAULT -1,last_visit_date INTEGER,guid TEXT,foreign_count INTEGER NOT NULL DEFAULT 0,url_hash INTEGER NOT NULL DEFAULT 0,description TEXT,preview_image_url TEXT,site_name TEXT,origin_id INTEGER,recalc_frecency INTEGER NOT NULL DEFAULT 0,alt_frecency INTEGER,recalc_alt_frecency INTEGER NOT NULL DEFAULT 0);
                CREATE TABLE moz_origins(id INTEGER PRIMARY KEY,prefix TEXT NOT NULL,host TEXT NOT NULL,frecency INTEGER NOT NULL,recalc_frecency INTEGER NOT NULL DEFAULT 0,alt_frecency INTEGER,recalc_alt_frecency INTEGER NOT NULL DEFAULT 0,block_until_ms INTEGER,block_pages_until_ms INTEGER, UNIQUE(host,prefix));
                CREATE TABLE moz_bookmarks(id INTEGER PRIMARY KEY,type INTEGER,fk INTEGER,parent INTEGER,position INTEGER,title TEXT,keyword_id INTEGER,folder_type TEXT,dateAdded INTEGER,lastModified INTEGER,guid TEXT,syncStatus INTEGER NOT NULL DEFAULT 0,syncChangeCounter INTEGER NOT NULL DEFAULT 1);
                CREATE TABLE moz_bookmarks_deleted(guid TEXT PRIMARY KEY,dateRemoved INTEGER NOT NULL DEFAULT 0);
                INSERT INTO moz_bookmarks VALUES(1,2,NULL,0,0,'root',NULL,NULL,1,1,'root________',2,0),(2,2,NULL,1,0,'menu',NULL,NULL,1,1,'menu________',2,0),(3,2,NULL,1,1,'toolbar',NULL,NULL,1,1,'toolbar_____',2,0),(4,2,NULL,1,2,'tags',NULL,NULL,1,1,'tags________',2,0),(5,2,NULL,1,3,'unfiled',NULL,NULL,1,1,'unfiled_____',2,0),(6,2,NULL,1,4,'mobile',NULL,NULL,1,1,'mobile______',2,0);
                INSERT INTO moz_places(id,url,guid,foreign_count) VALUES(1,'https://old.test/','place_______',1),(2,'https://delete.test/','deleteplace_',1);
                INSERT INTO moz_bookmarks VALUES(7,1,1,3,0,'Old',NULL,NULL,1,1,'existing____',2,0),(8,1,2,3,1,'Delete',NULL,NULL,1,1,'delete______',2,0),(9,3,NULL,3,2,NULL,NULL,NULL,1,1,'separator___',2,0);
                """)
        }
    }
    func testFirefoxTransactionalAddEditDeletePreservesSyncAndSeparators() throws {
        try firefoxFixture()
        let adapter = FirefoxBookmarkAdapter(profile: profile(.firefox), backupDirectory: backups, isBrowserRunning: { false })
        let before = try adapter.read()
        XCTAssertEqual(before.tree.bar.map(\.id), ["existing____", "delete______"])
        var desired = before.tree
        desired.bar.removeLast()
        desired.bar[0].title = "Edited"
        desired.bar[0].url = "https://edited.test/"
        desired.other = [BookmarkNode(id: "new-request", title: "New", url: "https://new.test/")]
        let result = try adapter.write(desired, expectedRevision: before.revision)
        XCTAssertEqual(result.snapshot.tree.bar[0].id, "existing____")
        XCTAssertEqual(result.snapshot.tree.other[0].id, result.idMapping["new-request"])
        try database { db in
            XCTAssertEqual(scalar(db, "SELECT count(*) FROM moz_bookmarks WHERE guid='separator___' AND type=3"), 1)
            XCTAssertEqual(scalar(db, "SELECT count(*) FROM moz_bookmarks_deleted WHERE guid='delete______'"), 1)
            XCTAssertEqual(scalar(db, "SELECT syncStatus FROM moz_bookmarks WHERE guid='existing____'"), 2)
            XCTAssertGreaterThan(scalar(db, "SELECT syncChangeCounter FROM moz_bookmarks WHERE guid='existing____'"), 0)
            XCTAssertGreaterThan(scalar(db, "SELECT syncChangeCounter FROM moz_bookmarks WHERE guid='toolbar_____'"), 0)
            XCTAssertGreaterThan(scalar(db, "SELECT lastModified FROM moz_bookmarks WHERE guid='unfiled_____'"), 1)
            XCTAssertEqual(scalar(db, "SELECT foreign_count FROM moz_places WHERE id=1"), 0)
            XCTAssertEqual(scalar(db, "SELECT foreign_count FROM moz_places WHERE id=2"), 0)
            XCTAssertEqual(scalar(db, "SELECT syncStatus FROM moz_bookmarks WHERE title='New'"), 1)
            XCTAssertEqual(scalar(db, "SELECT foreign_count FROM moz_places WHERE url='https://new.test/'"), 1)
            XCTAssertNotEqual(scalar(db, "SELECT url_hash FROM moz_places WHERE url='https://new.test/'"), 0)
        }
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil).isEmpty)
    }
    func testSafariPreservesRequestedOrderAcrossLegacyMenuAndRootSiblings() throws {
        try safariFixture()
        let file = temporary.appendingPathComponent("Bookmarks.plist")
        var raw = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), options: [], format: nil) as! [String: Any]
        var children = raw["Children"] as! [[String: Any]]
        let leaf: [String: Any] = ["WebBookmarkType": "WebBookmarkTypeLeaf", "WebBookmarkUUID": "menu-item", "URLString": "https://menu.test/", "URIDictionary": ["title": "Menu"], "Sync": ["keep": true]]
        let i = children.firstIndex { $0["Title"] as? String == "BookmarksMenu" }!
        children[i]["Children"] = [leaf]
        var sibling = leaf
        sibling["WebBookmarkUUID"] = "root-item"
        children.append(sibling)
        raw["Children"] = children
        try plist(raw)
        let adapter = SafariBookmarkAdapter(profile: profile(.safari), backupDirectory: backups)
        let before = try adapter.read()
        var desired = before.tree
        desired.other.reverse()
        let result = try adapter.write(desired, expectedRevision: before.revision)
        XCTAssertEqual(result.snapshot.tree, desired)
    }
    func testChromiumRefusesOpaqueSyncMetadataWithoutChangingSource() throws {
        try chromiumFixture(metadata: "opaque-google-sync-protobuf")
        let file = temporary.appendingPathComponent("AccountBookmarks")
        let bytes = try Data(contentsOf: file)
        let adapter = ChromiumBookmarkAdapter(profile: profile(.chrome), backupDirectory: backups, isBrowserRunning: { false })
        let before = try adapter.read()
        XCTAssertThrowsError(try adapter.write(BookmarkTree(), expectedRevision: before.revision))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
    func testChromiumChecksumsMatchIndependentChromiumCodecVector() {
        let roots: [String: [String: Any]] = [
            "bookmark_bar": ["id": "1", "name": "Bookmarks bar", "type": "folder", "children": [["id": "4", "name": "Edited 🦊", "type": "url", "url": "https://example.test/"]]],
            "other": ["id": "2", "name": "Other bookmarks", "type": "folder", "children": []],
            "synced": ["id": "3", "name": "Mobile bookmarks", "type": "folder", "children": []]
        ]
        let result = ChromiumBookmarkAdapter.checksum(roots: roots)
        XCTAssertEqual(result.md5, "5ddc4db11073b07957fddad789828d7d")
        XCTAssertEqual(result.sha256, "d8cfc10b283a9778dd6818ce0a66af7d4e0360bda9a2f928158cf792b618d884")
    }
    func testChromiumRejectsUnrepresentableCrossStoreOrderBeforeWriting() throws {
        try chromiumFixture()
        try chromiumFixture(file: "Bookmarks", suffix: "local")
        let adapter = ChromiumBookmarkAdapter(profile: profile(.chrome), backupDirectory: backups, isBrowserRunning: { false })
        let before = try adapter.read()
        let account = try Data(contentsOf: temporary.appendingPathComponent("AccountBookmarks"))
        let local = try Data(contentsOf: temporary.appendingPathComponent("Bookmarks"))
        var desired = before.tree
        desired.bar.reverse()
        XCTAssertThrowsError(try adapter.write(desired, expectedRevision: before.revision))
        XCTAssertEqual(try Data(contentsOf: temporary.appendingPathComponent("AccountBookmarks")), account)
        XCTAssertEqual(try Data(contentsOf: temporary.appendingPathComponent("Bookmarks")), local)
    }
    func testFirefoxReadsWALAndCreatesConsistentBackupIncludingUncheckpointedRows() throws {
        try firefoxFixture()
        try database { db in
            try sql(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; INSERT INTO moz_bookmarks VALUES(10,2,NULL,5,0,'From WAL',NULL,NULL,1,1,'wal-folder__',1,1)")
            let adapter = FirefoxBookmarkAdapter(profile: profile(.firefox), backupDirectory: backups, isBrowserRunning: { false })
            let before = try adapter.read()
            XCTAssertEqual(before.tree.other.first?.title, "From WAL")
            var desired = before.tree
            desired.other[0].title = "Changed WAL folder"
            let result = try adapter.write(desired, expectedRevision: before.revision)
            XCTAssertEqual(result.snapshot.tree.other[0].id, "wal-folder__")
            let saved = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasSuffix("places.sqlite") })
            var backupDB: OpaquePointer?
            XCTAssertEqual(sqlite3_open_v2(saved.path, &backupDB, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
            defer { sqlite3_close(backupDB) }
            XCTAssertEqual(scalar(backupDB!, "SELECT count(*) FROM moz_bookmarks WHERE title='From WAL'"), 1)
            XCTAssertEqual(scalar(backupDB!, "SELECT count(*) FROM moz_bookmarks WHERE title='Changed WAL folder'"), 0)
        }
    }
    func testFirefoxKeepsSpecialRootsAndTagsAndOmitsTombstonesForNeverSyncedItems() throws {
        try firefoxFixture()
        try database { db in
            try sql(db, "UPDATE moz_bookmarks SET syncStatus=1 WHERE id=8; INSERT INTO moz_bookmarks VALUES(10,2,NULL,4,0,'Tag folder',NULL,NULL,1,1,'tagfolder___',2,0); INSERT INTO moz_bookmarks VALUES(11,1,1,10,0,'Tag link',NULL,NULL,1,1,'taglink_____',2,0); UPDATE moz_places SET foreign_count=2 WHERE id=1")
        }
        let adapter = FirefoxBookmarkAdapter(profile: profile(.firefox), backupDirectory: backups, isBrowserRunning: { false })
        let before = try adapter.read()
        var desired = before.tree
        desired.bar.removeLast()
        _ = try adapter.write(desired, expectedRevision: before.revision)
        try database { db in
            XCTAssertEqual(scalar(db, "SELECT count(*) FROM moz_bookmarks_deleted WHERE guid='delete______'"), 0)
            XCTAssertEqual(scalar(db, "SELECT count(*) FROM moz_bookmarks WHERE id IN (1,2,3,4,5,6,10,11)"), 8)
            XCTAssertEqual(scalar(db, "SELECT foreign_count FROM moz_places WHERE id=1"), 2)
        }
    }
    func testFirefoxURLChangesReassignKeywordsAndDeletionRemovesOrphanKeywords() throws {
        try firefoxFixture()
        try database { db in
            try sql(db, "CREATE TABLE moz_keywords(id INTEGER PRIMARY KEY AUTOINCREMENT,keyword TEXT UNIQUE,place_id INTEGER,post_data TEXT); INSERT INTO moz_keywords(keyword,place_id,post_data) VALUES('keep-keyword',1,'secret=retained'),('delete-keyword',2,NULL); UPDATE moz_places SET foreign_count=2 WHERE id IN (1,2)")
        }
        let adapter = FirefoxBookmarkAdapter(profile: profile(.firefox), backupDirectory: backups, isBrowserRunning: { false })
        let before = try adapter.read()
        var desired = before.tree
        desired.bar.removeLast()
        desired.bar[0].url = "https://new.test/"
        _ = try adapter.write(desired, expectedRevision: before.revision)
        try database { db in
            XCTAssertEqual(scalar(db, "SELECT count(*) FROM moz_keywords k JOIN moz_places p ON k.place_id=p.id WHERE k.keyword='keep-keyword' AND p.url='https://new.test/' AND k.post_data='secret=retained'"), 1)
            XCTAssertEqual(scalar(db, "SELECT count(*) FROM moz_keywords WHERE keyword='delete-keyword'"), 0)
            XCTAssertEqual(scalar(db, "SELECT foreign_count FROM moz_places WHERE id IN (1,2) ORDER BY id LIMIT 1"), 0)
            XCTAssertEqual(scalar(db, "SELECT foreign_count FROM moz_places WHERE id=2"), 0)
            XCTAssertEqual(scalar(db, "SELECT foreign_count FROM moz_places WHERE url='https://new.test/'"), 2)
        }
    }
    func testFirefoxKeywordMoveMarksAllRelatedBookmarksForSync() throws {
        try firefoxFixture()
        try database { db in
            try sql(db, "CREATE TABLE moz_keywords(id INTEGER PRIMARY KEY AUTOINCREMENT,keyword TEXT UNIQUE,place_id INTEGER,post_data TEXT); INSERT INTO moz_keywords(keyword,place_id) VALUES('keyword',1); INSERT INTO moz_places(id,url,guid,foreign_count) VALUES(3,'https://new.test/','newplace____',1); INSERT INTO moz_bookmarks VALUES(10,1,1,5,0,'Old counterpart',NULL,NULL,1,1,'oldother____',2,0),(11,1,3,5,1,'New counterpart',NULL,NULL,1,1,'newother____',2,0); UPDATE moz_places SET foreign_count=3 WHERE id=1")
        }
        let adapter = FirefoxBookmarkAdapter(profile: profile(.firefox), backupDirectory: backups, isBrowserRunning: { false })
        let before = try adapter.read()
        var desired = before.tree
        desired.bar[0].url = "https://new.test/"
        _ = try adapter.write(desired, expectedRevision: before.revision)
        try database { db in
            XCTAssertGreaterThan(scalar(db, "SELECT syncChangeCounter FROM moz_bookmarks WHERE id=10"), 0)
            XCTAssertGreaterThan(scalar(db, "SELECT syncChangeCounter FROM moz_bookmarks WHERE id=11"), 0)
            XCTAssertEqual(scalar(db, "SELECT foreign_count FROM moz_places WHERE id=1"), 1)
            XCTAssertEqual(scalar(db, "SELECT foreign_count FROM moz_places WHERE id=3"), 3)
        }
    }
    func testFirefoxRollsBackWholeBatchOnUnsafeTypeChange() throws {
        try firefoxFixture()
        let adapter = FirefoxBookmarkAdapter(profile: profile(.firefox), backupDirectory: backups, isBrowserRunning: { false })
        let before = try adapter.read()
        var desired = before.tree
        desired.bar.removeLast()
        desired.bar[0].url = nil
        desired.bar[0].children = [BookmarkNode(title: "Child", url: "https://child.test/")]
        XCTAssertThrowsError(try adapter.write(desired, expectedRevision: before.revision))
        XCTAssertEqual(try adapter.read().tree, before.tree)
        try database { db in
            XCTAssertEqual(scalar(db, "SELECT count(*) FROM moz_bookmarks_deleted"), 0)
            XCTAssertEqual(scalar(db, "SELECT foreign_count FROM moz_places WHERE id=2"), 1)
        }
    }
    func testFirefoxHashMatchesPersistedMozillaPlacesVector() {
        XCTAssertEqual(FirefoxBookmarkAdapter.urlHash("https://new.test/"), 47_359_225_034_748)
    }
    func testFirefoxRejectsChangedRevisionUnknownSchemaAndRunningBrowser() throws {
        try firefoxFixture()
        let adapter = FirefoxBookmarkAdapter(profile: profile(.firefox), backupDirectory: backups, isBrowserRunning: { false })
        let before = try adapter.read()
        try database { try sql($0, "UPDATE moz_bookmarks SET title='External' WHERE id=7") }
        XCTAssertThrowsError(try adapter.write(BookmarkTree(), expectedRevision: before.revision))
        let running = FirefoxBookmarkAdapter(profile: profile(.firefox), backupDirectory: backups, isBrowserRunning: { true })
        XCTAssertThrowsError(try running.write(BookmarkTree(), expectedRevision: try running.read().revision))
        try database { try sql($0, "PRAGMA user_version=999") }
        XCTAssertThrowsError(try adapter.write(BookmarkTree(), expectedRevision: "anything"))
    }
}
