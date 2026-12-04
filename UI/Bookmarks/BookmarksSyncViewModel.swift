import AppKit
import SwiftUI

@MainActor
final class BookmarksSyncViewModel: ObservableObject {
    @Published var profiles: [BrowserProfile] = []
    @Published var selectedProfileIDs: Set<String> = []
    @Published var initialMode: BookmarkInitialMode = .merge {
        didSet { if !restoring && oldValue != initialMode { persistSelection() } }
    }
    @Published var sourceProfileID = "" {
        didSet { if !restoring && oldValue != sourceProfileID { persistSelection() } }
    }
    @Published private(set) var isBusy = false
    @Published private(set) var isEnabled = false
    @Published private(set) var hasSession = false
    @Published private(set) var statusText = "Selecione os perfis e prepare a primeira sincronização."
    @Published private(set) var lastSyncDescription = ""
    @Published private(set) var profileStatuses: [String: String] = [:]
    @Published private(set) var preview: BookmarkSyncPreview?
    @Published var errorMessage: String?
    @Published var showingAccessHelp = false
    @Published private(set) var accessVerificationMessage: String?

    var needsFullDiskAccess: Bool {
        profiles.contains { $0.accessIssue == .permissionDenied }
    }

    var needsAccessForSelection: Bool {
        BookmarkPermissions.needsGuidance(profiles: profiles, selectedIDs: selectedProfileIDs)
    }

    private let coordinator: BookmarkCoordinator
    private let storageDirectory: URL
    private let discoveryHome: URL
    private var restoring = true
    private var started = false
    private var timer: Task<Void, Never>?
    private var selectionSave: Task<Void, Never>?
    private var didPresentAccessHelp = false

    init(storageDirectory: URL? = nil, discoveryHome: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.discoveryHome = discoveryHome
        self.storageDirectory = storageDirectory ?? discoveryHome.appendingPathComponent("Library/Application Support/iMackPeek", isDirectory: true)
        coordinator = BookmarkCoordinator(storageDirectory: self.storageDirectory) { profile, backups in
            let fileAdapter = BookmarkAdapterFactory.make(profile: profile, backupDirectory: backups)
            if profile.browser == .chrome || profile.browser == .canary {
                return ChromiumBridgeAdapter(profile: profile, backupDirectory: backups, fileAdapter: fileAdapter)
            }
            return fileAdapter
        }
    }

    func start() async {
        guard !started else { return }
        started = true
        do {
            let saved = try await coordinator.restore()
            selectedProfileIDs = saved.settings.selectedProfileIDs
            initialMode = saved.settings.initialMode
            sourceProfileID = saved.settings.sourceProfileID
            hasSession = saved.state != nil
            isEnabled = saved.settings.enabled && hasSession
            if let last = saved.lastSync { lastSyncDescription = Self.dateDescription(last) }
        } catch { present(error) }
        let hadSavedSelection = !selectedProfileIDs.isEmpty
        profiles = BrowserProfileDiscovery.discover(home: discoveryHome)
        let selectionChanged = resolveUnavailableSelection()
        do { try registerConnections() } catch { present(error) }
        if selectedProfileIDs.isEmpty && !hasSession && !hadSavedSelection {
            selectedProfileIDs = Set(profiles.filter { $0.browser == .safari || $0.browser == .chrome }.prefix(2).map(\.id))
        }
        if sourceProfileID.isEmpty {
            sourceProfileID = profiles.first { $0.browser == .chrome && selectedProfileIDs.contains($0.id) }?.id ?? ""
        }
        restoring = false
        if selectionChanged { persistSelection() }
        updateIdleStatus()
        if isEnabled { await syncNow() }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 3_600_000_000_000) } catch { break }
                guard let self else { break }
                if self.isEnabled && !self.isBusy && self.preview == nil { await self.syncNow() }
            }
        }
    }

    func refreshProfiles() {
        guard !isBusy else { return }
        profiles = BrowserProfileDiscovery.discover(home: discoveryHome)
        if resolveUnavailableSelection() { persistSelection() }
        if profiles.allSatisfy({ $0.discoveryIssue == nil }) { errorMessage = nil }
        if !needsAccessForSelection && !selectedProfileIDs.isEmpty {
            showingAccessHelp = false
            accessVerificationMessage = nil
        }
    }

    @discardableResult
    private func resolveUnavailableSelection() -> Bool {
        let resolved = BookmarkPermissions.resolveSelection(profiles: profiles, selectedIDs: selectedProfileIDs,
                                                            sourceID: sourceProfileID)
        guard resolved.selectedIDs != selectedProfileIDs || resolved.sourceID != sourceProfileID else { return false }
        let wasRestoring = restoring
        restoring = true
        selectedProfileIDs = resolved.selectedIDs
        sourceProfileID = resolved.sourceID
        restoring = wasRestoring
        return true
    }

    func presentAccessHelpIfNeeded() {
        guard needsAccessForSelection, !didPresentAccessHelp, !isBusy, preview == nil else { return }
        didPresentAccessHelp = true
        accessVerificationMessage = nil
        showingAccessHelp = true
    }

    func showAccessHelp() {
        didPresentAccessHelp = true
        accessVerificationMessage = nil
        showingAccessHelp = true
    }

    func openFullDiskAccessSettings() {
        if !NSWorkspace.shared.open(BookmarkPermissions.settingsURL) {
            accessVerificationMessage = "Não foi possível abrir os Ajustes. Acesse Ajustes do Sistema → Privacidade e Segurança → Acesso Total ao Disco."
        }
    }

    func revealCurrentApplication() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func verifyAccess() {
        refreshProfiles()
        if needsAccessForSelection || (selectedProfileIDs.isEmpty && needsFullDiskAccess) {
            accessVerificationMessage = "O acesso aos favoritos ainda está bloqueado. Ative o iMackPeek nos Ajustes e, se o macOS pedir, encerre e reabra o aplicativo."
        } else {
            accessVerificationMessage = nil
            showingAccessHelp = false
        }
    }

    func setSelected(_ id: String, selected: Bool) {
        guard !isBusy else { return }
        if selected { selectedProfileIDs.insert(id) } else { selectedProfileIDs.remove(id) }
        persistSelection()
    }

    func preparePreview() async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        await selectionSave?.value
        do {
            let selected = profiles.filter { selectedProfileIDs.contains($0.id) }
            if let issue = selected.compactMap(\.discoveryIssue).first {
                throw BookmarkServiceError(message: issue)
            }
            guard Set(selected.map(\.id)) == selectedProfileIDs else {
                throw BookmarkServiceError(message: "Um perfil selecionado não foi encontrado. Atualize a lista e revise a seleção.")
            }
            preview = try await coordinator.preparePreview(profiles: selected, mode: initialMode, sourceProfileID: sourceProfileID)
        } catch { present(error) }
    }

    func applyPreview() async {
        guard !isBusy, let prepared = preview else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let result = try await coordinator.applyPreview(id: prepared.id)
            preview = nil
            hasSession = true
            isEnabled = true
            accept(result)
        } catch {
            preview = nil
            // An initial application can have already saved its session before
            // a later destination or disk failure. Reflect the persisted state.
            if let saved = try? await coordinator.restore() {
                hasSession = saved.state != nil
                isEnabled = saved.settings.enabled && hasSession
            }
            present(error)
        }
    }

    func cancelPreview() {
        guard !isBusy else { return }
        preview = nil
        Task { await coordinator.cancelPreview() }
    }

    func toggleAutomatic() {
        guard !isBusy, hasSession else { return }
        let next = !isEnabled
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                try await coordinator.setEnabled(next)
                isEnabled = next
                errorMessage = nil
                updateIdleStatus()
            } catch { present(error) }
        }
    }

    func syncNow() async {
        guard !isBusy, hasSession else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let result = try await coordinator.synchronize(profiles: profiles)
            errorMessage = nil
            accept(result)
        } catch {
            // Conflicting simultaneous edits require a deliberate new preview,
            // rather than retrying indefinitely and choosing an arbitrary win.
            if error is BookmarkSyncError {
                try? await coordinator.setEnabled(false)
                isEnabled = false
            }
            present(error)
        }
    }

    func reconfigure() {
        guard !isBusy else { return }
        persistSelection()
    }

    func revealBackups() {
        let directory = storageDirectory.appendingPathComponent("BookmarkBackups", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            NSWorkspace.shared.open(directory)
        } catch { present(error) }
    }

    func revealConnectionFiles() {
        do {
            try registerConnections()
            guard let folder = Bundle.main.resourceURL?.appendingPathComponent("Chromium", isDirectory: true) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } catch { present(error) }
    }

    private func registerConnections() throws {
        guard let resources = Bundle.main.resourceURL else { return }
        _ = try ChromiumConnectionInstaller.register(home: discoveryHome,
            helperURL: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/iMackPeekBookmarkBridge"),
            extensionDirectory: resources.appendingPathComponent("Chromium", isDirectory: true))
    }

    private func persistSelection() {
        guard !restoring else { return }
        isEnabled = false
        hasSession = false
        preview = nil
        profileStatuses = [:]
        lastSyncDescription = ""
        updateIdleStatus()
        let settings = BookmarkSyncSettings(selectedProfileIDs: selectedProfileIDs, initialMode: initialMode,
                                            sourceProfileID: sourceProfileID, enabled: false)
        let precedingSave = selectionSave
        selectionSave = Task {
            await precedingSave?.value
            do { try await coordinator.updateSettings(settings, resetSession: true) }
            catch { present(error) }
        }
    }

    private func accept(_ result: BookmarkCycleResult) {
        profileStatuses = result.statuses
        lastSyncDescription = Self.dateDescription(result.completedAt)
        if result.hasPending {
            statusText = isEnabled
                ? "Há alterações pendentes. O app tentará novamente no próximo ciclo de 60 minutos ou ao clicar em Sincronizar agora."
                : "Há alterações pendentes. A sincronização automática está pausada; use Sincronizar agora para tentar novamente."
        } else {
            statusText = isEnabled ? "Os perfis selecionados estão sincronizados. A próxima verificação automática será no ciclo de 60 minutos." : "Sincronização manual concluída. A sincronização automática está pausada."
        }
    }

    private func updateIdleStatus() {
        statusText = !hasSession ? "Selecione os perfis e prepare a primeira sincronização."
            : isEnabled ? "Sincronização ao iniciar o iMackPeek e a cada 60 minutos."
            : "A sincronização automática está pausada. Você pode sincronizar manualmente."
    }

    private func present(_ error: Error) {
        errorMessage = BookmarkCoordinator.message(for: error)
        statusText = "A sincronização precisa de atenção. Nenhum perfil indisponível será tratado como vazio."
    }

    private static func dateDescription(_ date: Date) -> String {
        "Última verificação: \(date.formatted(date: .abbreviated, time: .standard))"
    }
}
