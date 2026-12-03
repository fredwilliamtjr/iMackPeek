import Foundation

enum BookmarkInitialMode: String, Codable, CaseIterable, Identifiable {
    case merge, source
    var id: String { rawValue }
    var title: String { self == .merge ? "Juntar favoritos" : "Escolher uma origem" }
}

struct BookmarkSyncSettings: Codable, Equatable {
    var selectedProfileIDs: Set<String> = []
    var initialMode: BookmarkInitialMode = .merge
    var sourceProfileID = ""
    var enabled = false
}

struct BookmarkSavedSession: Codable {
    var version = 1
    var settings = BookmarkSyncSettings()
    var state: BookmarkSyncState?
    var lastSync: Date?
}

struct BookmarkPreviewRow: Identifiable {
    let id: String
    let name: String
    let beforeCount: Int
    let afterCount: Int
    let details: String
}

struct BookmarkSyncPreview: Identifiable {
    let id: UUID
    let summary: String
    let changes: [BookmarkPreviewRow]
    let replacesExisting: Bool
}

struct BookmarkCycleResult {
    let statuses: [String: String]
    let hasPending: Bool
    let completedAt: Date
}

struct BookmarkServiceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

extension BookmarkTree {
    var linkCount: Int {
        func count(_ nodes: [BookmarkNode]) -> Int {
            nodes.reduce(0) { $0 + ($1.isFolder ? count($1.children) : 1) }
        }
        return count(bar) + count(other)
    }
}

/// Owns local session persistence and per-browser acknowledgements. No browser
/// is changed before a concrete initial preview is applied.
actor BookmarkCoordinator {
    typealias AdapterFactory = (BrowserProfile, URL) -> any BookmarkBrowserAdapter
    private let storageDirectory: URL
    private let factory: AdapterFactory
    private var saved: BookmarkSavedSession?
    private var pending: PendingPreview?

    private struct PendingPreview {
        let presentation: BookmarkSyncPreview
        let profiles: [BrowserProfile]
        let snapshots: [BookmarkSnapshot]
        let state: BookmarkSyncState
        let settings: BookmarkSyncSettings
    }

    init(storageDirectory: URL, adapterFactory: @escaping AdapterFactory = { profile, backups in
        BookmarkAdapterFactory.make(profile: profile, backupDirectory: backups)
    }) {
        self.storageDirectory = storageDirectory
        self.factory = adapterFactory
    }

    func restore() throws -> BookmarkSavedSession {
        if let saved { return saved }
        let path = storageDirectory.appendingPathComponent("bookmark-session.json")
        guard FileManager.default.fileExists(atPath: path.path) else {
            let empty = BookmarkSavedSession()
            saved = empty
            return empty
        }
        let value = try JSONDecoder().decode(BookmarkSavedSession.self, from: Data(contentsOf: path))
        guard value.version == 1 else { throw BookmarkServiceError(message: "Esta configuração de favoritos foi criada por outra versão do app.") }
        saved = value
        return value
    }

    func updateSettings(_ settings: BookmarkSyncSettings, resetSession: Bool) throws {
        var session = try restore()
        session.settings = settings
        if resetSession {
            session.state = nil
            session.lastSync = nil
            session.settings.enabled = false
            pending = nil
        }
        try persist(session)
    }

    func setEnabled(_ enabled: Bool) throws {
        var session = try restore()
        guard !enabled || session.state != nil else { throw BookmarkServiceError(message: "Prepare e aplique a primeira sincronização antes de ativar.") }
        session.settings.enabled = enabled
        try persist(session)
    }

    func preparePreview(profiles: [BrowserProfile], mode: BookmarkInitialMode, sourceProfileID: String) throws -> BookmarkSyncPreview {
        guard profiles.count >= 2, Set(profiles.map(\.id)).count == profiles.count else {
            throw BookmarkServiceError(message: "Selecione pelo menos dois perfis diferentes.")
        }
        if mode == .source && !profiles.contains(where: { $0.id == sourceProfileID }) {
            throw BookmarkServiceError(message: "Escolha a origem entre os perfis selecionados.")
        }
        let snapshots = try profiles.map { try adapter(for: $0).read() }
        let state = try BookmarkEngine.initialize(snapshots: snapshots, sourceProfileID: mode == .source ? sourceProfileID : nil)
        let rows = try zip(profiles, snapshots).map { profile, snapshot -> BookmarkPreviewRow in
            let desired = try BookmarkEngine.desiredTree(for: profile.id, state: state)
            return BookmarkPreviewRow(id: profile.id, name: profile.displayName,
                                      beforeCount: snapshot.tree.linkCount, afterCount: desired.linkCount,
                                      details: desired == snapshot.tree ? "Já corresponde à prévia." : "Pastas, ordem e favoritos serão aplicados diretamente nas respectivas raízes.")
        }
        let sourceName = profiles.first { $0.id == sourceProfileID }?.displayName ?? "origem"
        let summary = mode == .merge
            ? "Os favoritos dos perfis selecionados serão reunidos, preservando as pastas. Links iguais na mesma pasta serão combinados."
            : "Os perfis selecionados receberão a estrutura de \(sourceName). Os favoritos que só existem nos destinos serão removidos, com backup antes da aplicação."
        let preview = BookmarkSyncPreview(id: UUID(), summary: summary, changes: rows,
                                          replacesExisting: mode == .source)
        let settings = BookmarkSyncSettings(selectedProfileIDs: Set(profiles.map(\.id)), initialMode: mode,
                                            sourceProfileID: sourceProfileID, enabled: true)
        pending = PendingPreview(presentation: preview, profiles: profiles, snapshots: snapshots, state: state, settings: settings)
        return preview
    }

    func cancelPreview() { pending = nil }

    func applyPreview(id: UUID) throws -> BookmarkCycleResult {
        guard let preview = pending, preview.presentation.id == id else {
            throw BookmarkServiceError(message: "A prévia expirou. Prepare uma nova prévia.")
        }
        // Read every participant again before committing any part of the
        // initial operation. A changed source invalidates the whole preview.
        for (profile, expected) in zip(preview.profiles, preview.snapshots) {
            guard try adapter(for: profile).read().revision == expected.revision else {
                pending = nil
                throw BookmarkAccessError.changedDuringSync
            }
        }
        try persist(BookmarkSavedSession(settings: preview.settings, state: preview.state))
        pending = nil
        return try synchronize(profiles: preview.profiles)
    }

    func synchronize(profiles: [BrowserProfile]) throws -> BookmarkCycleResult {
        var session = try restore()
        guard var state = session.state else { throw BookmarkServiceError(message: "A primeira sincronização ainda não foi configurada.") }
        let selected = profiles.filter { session.settings.selectedProfileIDs.contains($0.id) }
        var statuses: [String: String] = [:]
        var snapshots: [String: BookmarkSnapshot] = [:]
        var adapters: [String: any BookmarkBrowserAdapter] = [:]
        for id in session.settings.selectedProfileIDs where !selected.contains(where: { $0.id == id }) {
            statuses[id] = "Perfil não encontrado neste Mac."
        }
        for profile in selected {
            let client = adapter(for: profile)
            do {
                snapshots[profile.id] = try client.read()
                adapters[profile.id] = client
            } catch { statuses[profile.id] = Self.message(for: error, profile: profile) }
        }
        state = try BookmarkEngine.reconcile(snapshots: selected.compactMap { snapshots[$0.id] }, state: state)
        session.state = state
        try persist(session)
        var hasPending = !statuses.isEmpty
        for profile in selected {
            guard let current = snapshots[profile.id], let client = adapters[profile.id] else { continue }
            let desired = try BookmarkEngine.desiredTree(for: profile.id, state: state)
            do {
                let result: BookmarkWriteResult
                if desired == current.tree {
                    result = BookmarkWriteResult(snapshot: current, idMapping: [:])
                } else {
                    result = try client.write(desired, expectedRevision: current.revision)
                }
                state = try BookmarkEngine.acknowledge(profileID: profile.id, writeResult: result, state: state)
                statuses[profile.id] = "Sincronizado · \(result.snapshot.tree.linkCount) favoritos"
            } catch {
                statuses[profile.id] = Self.message(for: error, profile: profile)
                hasPending = true
            }
            // Save each client's successful acknowledgement independently. A
            // later unavailable browser must not discard earlier successes.
            session.state = state
            try persist(session)
        }
        session.lastSync = Date()
        try persist(session)
        return BookmarkCycleResult(statuses: statuses, hasPending: hasPending, completedAt: session.lastSync!)
    }

    private func adapter(for profile: BrowserProfile) -> any BookmarkBrowserAdapter {
        factory(profile, storageDirectory.appendingPathComponent("BookmarkBackups", isDirectory: true))
    }

    private func persist(_ session: BookmarkSavedSession) throws {
        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let path = storageDirectory.appendingPathComponent("bookmark-session.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(session).write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        saved = session
    }

    static func message(for error: Error, profile: BrowserProfile? = nil) -> String {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(ns.code) {
            return "Sem permissão para acessar os favoritos. Autorize o iMackPeek em Privacidade e Segurança → Acesso Total ao Disco."
        }
        if ns.domain == NSPOSIXErrorDomain && [1, 13].contains(ns.code) {
            return "Sem permissão para acessar os favoritos. Confira o Acesso Total ao Disco do iMackPeek."
        }
        return error.localizedDescription
    }
}
