import Foundation

enum BrowserKind: String, Codable, CaseIterable {
    case safari, chrome, canary, firefox

    var name: String {
        switch self {
        case .safari: return "Safari"
        case .chrome: return "Google Chrome"
        case .canary: return "Chrome Canary"
        case .firefox: return "Firefox"
        }
    }

    var bundleIdentifier: String {
        switch self {
        case .safari: return "com.apple.Safari"
        case .chrome: return "com.google.Chrome"
        case .canary: return "com.google.Chrome.canary"
        case .firefox: return "org.mozilla.firefox"
        }
    }
}

enum BrowserAccessIssue: String, Codable {
    case permissionDenied
}

struct BrowserProfile: Codable, Hashable, Identifiable {
    let id: String
    let browser: BrowserKind
    let name: String
    let directory: URL
    /// Discovery failures are shown as unavailable candidates, never empty trees.
    let discoveryIssue: String?
    let accessIssue: BrowserAccessIssue?

    init(id: String, browser: BrowserKind, name: String, directory: URL, discoveryIssue: String? = nil,
         accessIssue: BrowserAccessIssue? = nil) {
        self.id = id; self.browser = browser; self.name = name; self.directory = directory
        self.discoveryIssue = discoveryIssue
        self.accessIssue = accessIssue
    }

    var displayName: String { browser == .safari ? browser.name : "\(browser.name) — \(name)" }
}

struct BookmarkNode: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var url: String?
    var children: [BookmarkNode]

    init(id: String = UUID().uuidString, title: String, url: String? = nil, children: [BookmarkNode] = []) {
        self.id = id
        self.title = title
        self.url = url
        self.children = children
    }

    var isFolder: Bool { url == nil }
}

struct BookmarkTree: Codable, Equatable {
    var bar: [BookmarkNode] = []
    var other: [BookmarkNode] = []
}

struct BookmarkSnapshot: Codable, Equatable {
    var profileID: String
    var tree: BookmarkTree
    var revision: String
    var capturedAt: Date = Date()
}

struct BookmarkWriteResult {
    var snapshot: BookmarkSnapshot
    /// IDs requested by the sync engine → native IDs actually written.
    var idMapping: [String: String]
}

enum BookmarkAccessError: LocalizedError {
    case unavailable(String)
    case browserRunning(String)
    case changedDuringSync
    case invalidData(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let message), .invalidData(let message): return message
        case .browserRunning(let name): return "Aguardando fechar \(name) para aplicar as alterações com segurança."
        case .changedDuringSync: return "Os favoritos mudaram durante a sincronização. O app tentará novamente."
        }
    }
}

protocol BookmarkBrowserAdapter {
    var profile: BrowserProfile { get }
    func read() throws -> BookmarkSnapshot
    func write(_ tree: BookmarkTree, expectedRevision: String) throws -> BookmarkWriteResult
}
