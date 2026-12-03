import Foundation
import CryptoKit
import Darwin

struct ChromiumBridgeMessage: Codable {
    var command = "poll"
    var instanceID: String
    var profileID: String? = nil
    var snapshot: BookmarkTree
    var writeAck: ChromiumBridgeWriteAck? = nil
}

struct ChromiumBridgeWriteAck: Codable {
    var requestID: String
    var idMapping: [String: String]
    var error: String? = nil
}

struct ChromiumBridgeWriteRequest: Codable {
    var id: String
    var profileID: String
    var instanceID: String
    var tree: BookmarkTree
    var expectedTree: BookmarkTree
    var createdAt: Date = Date()
}

struct ChromiumBridgeProfileSummary: Codable {
    var id: String
    var name: String
    var browser: BrowserKind
}

struct ChromiumBridgeResponse: Codable {
    var profileID: String? = nil
    var profiles: [ChromiumBridgeProfileSummary] = []
    var write: ChromiumBridgeWriteRequest? = nil
    var error: String? = nil
}

struct ChromiumBridgeChannel: Codable {
    var instanceID: String
    var snapshot: BookmarkSnapshot
}

struct ChromiumBridgeAcknowledgement: Codable {
    var ack: ChromiumBridgeWriteAck
    var snapshot: BookmarkSnapshot
}

private struct ChromiumBridgeBinding: Codable {
    var profileID: String
    var browser: BrowserKind
}

/// Private, local IPC files. Browser-supplied profile IDs never become path components.
struct ChromiumBridgeStore {
    static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/iMackPeek/BookmarkBridge", isDirectory: true)
    }
    let directory: URL
    init(directory: URL = Self.defaultDirectory) { self.directory = directory }

    static func digest(_ value: Data) -> String {
        SHA256.hash(data: value).map { String(format: "%02x", $0) }.joined()
    }
    private func profileDirectory(_ id: String) -> URL {
        directory.appendingPathComponent(Self.digest(Data(id.utf8)), isDirectory: true)
    }
    func channelURL(profileID: String) -> URL { profileDirectory(profileID).appendingPathComponent("channel.json") }
    private func requestURL(_ id: String) -> URL { profileDirectory(id).appendingPathComponent("outbox.json") }
    private func ackURL(_ id: String) -> URL { profileDirectory(id).appendingPathComponent("ack.json") }
    private func bindingURL(_ id: String) -> URL {
        directory.appendingPathComponent("instances", isDirectory: true)
            .appendingPathComponent(Self.digest(Data(id.utf8)) + ".json")
    }
    func channel(profileID: String) throws -> ChromiumBridgeChannel? { try read(channelURL(profileID: profileID)) }
    func request(profileID: String) throws -> ChromiumBridgeWriteRequest? { try read(requestURL(profileID)) }
    func acknowledgement(profileID: String) throws -> ChromiumBridgeAcknowledgement? { try read(ackURL(profileID)) }
    func saveChannel(_ value: ChromiumBridgeChannel) throws { try write(value, to: channelURL(profileID: value.snapshot.profileID)) }
    func saveRequest(_ value: ChromiumBridgeWriteRequest) throws { try write(value, to: requestURL(value.profileID)) }
    fileprivate func binding(_ instanceID: String) throws -> ChromiumBridgeBinding? { try read(bindingURL(instanceID)) }
    fileprivate func bind(instanceID: String, profile: BrowserProfile) throws {
        try write(ChromiumBridgeBinding(profileID: profile.id, browser: profile.browser), to: bindingURL(instanceID))
    }
    fileprivate func acknowledge(_ value: ChromiumBridgeAcknowledgement, profileID: String, instanceID: String) throws {
        guard let request = try request(profileID: profileID), request.id == value.ack.requestID,
              request.instanceID == instanceID else { return }
        try write(value, to: ackURL(profileID))
        try FileManager.default.removeItem(at: requestURL(profileID))
    }
    func withProfileLock<T>(profileID: String, _ body: () throws -> T) throws -> T {
        let folder = profileDirectory(profileID)
        try Self.makePrivateDirectory(folder)
        let descriptor = open(folder.appendingPathComponent("channel.lock").path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw BookmarkAccessError.unavailable("Não foi possível acessar a conexão com o navegador.") }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw BookmarkAccessError.unavailable("A conexão com o navegador está ocupada. Tente novamente.") }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
    private func read<T: Decodable>(_ url: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard data.count <= ChromiumNativeFraming.maximumSize else { throw BookmarkAccessError.invalidData("A resposta do navegador excedeu o limite permitido.") }
        return try JSONDecoder().decode(T.self, from: data)
    }
    static func makePrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
    func write<T: Encodable>(_ value: T, to url: URL) throws {
        try Self.makePrivateDirectory(url.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard data.count <= ChromiumNativeFraming.maximumSize else { throw BookmarkAccessError.invalidData("A coleção de favoritos excedeu o limite permitido.") }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".pending-" + UUID().uuidString)
        let descriptor = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard descriptor >= 0 else { throw BookmarkAccessError.unavailable("Não foi possível guardar a conexão com o navegador.") }
        close(descriptor)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary)
        guard rename(temporary.path, url.path) == 0 else { throw BookmarkAccessError.unavailable("Não foi possível atualizar a conexão com o navegador.") }
    }
}

struct ChromiumBridgeHost {
    var store = ChromiumBridgeStore()
    var freshness: TimeInterval = 45

    func handle(message: ChromiumBridgeMessage, browser: BrowserKind, candidates: [BrowserProfile],
                readCandidate: (BrowserProfile) throws -> BookmarkSnapshot) throws -> ChromiumBridgeResponse {
        guard browser == .chrome || browser == .canary, message.command == "poll",
              UUID(uuidString: message.instanceID) != nil else {
            throw BookmarkAccessError.invalidData("A conexão do navegador não foi reconhecida.")
        }
        try validateNativeTree(message.snapshot)
        let profiles = candidates.filter { $0.browser == browser }
        let summaries = profiles.map { ChromiumBridgeProfileSummary(id: $0.id, name: $0.displayName, browser: browser) }
        var selected: BrowserProfile?
        if let requested = message.profileID {
            guard let valid = profiles.first(where: { $0.id == requested }) else {
                throw BookmarkAccessError.unavailable("O perfil escolhido não foi encontrado neste navegador. Selecione um perfil novamente na extensão.")
            }
            selected = valid
        } else if let binding = try store.binding(message.instanceID), binding.browser == browser {
            selected = profiles.first { $0.id == binding.profileID }
        }
        if selected == nil {
            let matches = profiles.filter { candidate in
                guard let snapshot = try? readCandidate(candidate) else { return false }
                return pairingIdentity(snapshot.tree) == pairingIdentity(message.snapshot)
            }
            if matches.count == 1 { selected = matches[0] }
        }
        guard let selected else { return ChromiumBridgeResponse(profiles: summaries) }
        return try store.withProfileLock(profileID: selected.id) {
            if let channel = try store.channel(profileID: selected.id),
               channel.instanceID != message.instanceID,
               Date().timeIntervalSince(channel.snapshot.capturedAt) < freshness {
                return ChromiumBridgeResponse(profileID: selected.id, profiles: summaries,
                    error: "Este perfil já está conectado por outra instância da extensão. Aguarde e tente novamente.")
            }
            try store.bind(instanceID: message.instanceID, profile: selected)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let snapshot = BookmarkSnapshot(profileID: selected.id, tree: message.snapshot,
                revision: ChromiumBridgeStore.digest(try encoder.encode(message.snapshot)))
            try store.saveChannel(ChromiumBridgeChannel(instanceID: message.instanceID, snapshot: snapshot))
            if let ack = message.writeAck {
                try store.acknowledge(ChromiumBridgeAcknowledgement(ack: ack, snapshot: snapshot), profileID: selected.id, instanceID: message.instanceID)
            }
            var pending = try store.request(profileID: selected.id)
            if let request = pending,
               request.instanceID != message.instanceID || Date().timeIntervalSince(request.createdAt) > 30 {
                // A delayed command must never migrate to a replacement extension
                // instance or apply an obsolete intent after a long disconnection.
                let error = request.instanceID != message.instanceID
                    ? "A conexão com o navegador mudou. A sincronização será tentada novamente."
                    : "A solicitação de favoritos expirou. A sincronização será tentada novamente."
                try store.acknowledge(ChromiumBridgeAcknowledgement(
                    ack: ChromiumBridgeWriteAck(requestID: request.id, idMapping: [:], error: error), snapshot: snapshot),
                    profileID: selected.id, instanceID: request.instanceID)
                pending = nil
            }
            return ChromiumBridgeResponse(profileID: selected.id, profiles: summaries, write: pending)
        }
    }

    /// Account and local roots are enumerated in different orders by the file
    /// codec and the browser API. Identity matching therefore uses native IDs,
    /// content and parent relationships, while sync snapshots retain actual order.
    private func pairingIdentity(_ tree: BookmarkTree) -> [String: [String: String]] {
        var records: [String: [String: String]] = [:]
        func visit(_ nodes: [BookmarkNode], parent: String) {
            for node in nodes {
                records[node.id] = ["title": node.title, "url": node.url ?? "", "parent": parent]
                visit(node.children, parent: node.id)
            }
        }
        visit(tree.bar, parent: "__bar")
        visit(tree.other, parent: "__other")
        return records
    }

    private func validateNativeTree(_ tree: BookmarkTree) throws {
        var ids = Set<String>()
        func visit(_ nodes: [BookmarkNode], depth: Int) throws {
            guard depth < 100 else { throw BookmarkAccessError.invalidData("A organização de favoritos tem pastas demais.") }
            for node in nodes {
                guard !node.id.isEmpty, node.id.allSatisfy({ $0.isASCII && $0.isNumber }),
                      ids.insert(node.id).inserted, node.url == nil || node.children.isEmpty else {
                    throw BookmarkAccessError.invalidData("O navegador enviou favoritos inválidos.")
                }
                try visit(node.children, depth: depth + 1)
            }
        }
        try visit(tree.bar + tree.other, depth: 0)
    }
}

/// A connected extension owns all writes. The file adapter is read-only fallback.
final class ChromiumBridgeAdapter: BookmarkBrowserAdapter {
    let profile: BrowserProfile
    private let backupDirectory: URL
    private let fileAdapter: (any BookmarkBrowserAdapter)?
    private let store: ChromiumBridgeStore
    private let freshness: TimeInterval
    private let writeTimeout: TimeInterval

    init(profile: BrowserProfile, backupDirectory: URL, fileAdapter: (any BookmarkBrowserAdapter)? = nil,
         bridgeDirectory: URL = ChromiumBridgeStore.defaultDirectory, freshness: TimeInterval = 45, writeTimeout: TimeInterval = 8) {
        self.profile = profile
        self.backupDirectory = backupDirectory
        self.fileAdapter = fileAdapter
        self.store = ChromiumBridgeStore(directory: bridgeDirectory)
        self.freshness = freshness
        self.writeTimeout = writeTimeout
    }

    func read() throws -> BookmarkSnapshot {
        if let channel = try freshChannel() { return channel.snapshot }
        if let fileAdapter { return try fileAdapter.read() }
        throw disconnected()
    }

    func write(_ tree: BookmarkTree, expectedRevision: String) throws -> BookmarkWriteResult {
        let request: ChromiumBridgeWriteRequest = try store.withProfileLock(profileID: profile.id) {
            guard let channel = try freshChannel() else { throw disconnected() }
            guard channel.snapshot.revision == expectedRevision else { throw BookmarkAccessError.changedDuringSync }
            guard try store.request(profileID: profile.id) == nil else {
                throw BookmarkAccessError.unavailable("Há uma alteração de favoritos aguardando resposta do \(profile.browser.name).")
            }
            let request = ChromiumBridgeWriteRequest(id: UUID().uuidString, profileID: profile.id,
                instanceID: channel.instanceID, tree: tree, expectedTree: channel.snapshot.tree)
            // Leave room for the profile summaries in the native host response.
            guard try JSONEncoder().encode(request).count < ChromiumNativeFraming.maximumResponseSize - 65_536 else {
                throw BookmarkAccessError.unavailable("A coleção de favoritos é grande demais para esta conexão com o navegador.")
            }
            let backupName = "chromium-" + ChromiumBridgeStore.digest(Data(profile.id.utf8)).prefix(12) + "-" + request.id + ".json"
            try store.write(channel.snapshot, to: backupDirectory.appendingPathComponent(String(backupName)))
            try store.saveRequest(request)
            return request
        }
        let deadline = Date().addingTimeInterval(writeTimeout)
        repeat {
            if let acknowledgement = try store.acknowledgement(profileID: profile.id), acknowledgement.ack.requestID == request.id {
                if let error = acknowledgement.ack.error {
                    if error == "changedDuringSync" { throw BookmarkAccessError.changedDuringSync }
                    throw BookmarkAccessError.unavailable(error)
                }
                return BookmarkWriteResult(snapshot: acknowledgement.snapshot, idMapping: acknowledgement.ack.idMapping)
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        throw BookmarkAccessError.unavailable("Aguardando resposta da extensão no \(profile.browser.name). Mantenha o navegador aberto para concluir a sincronização.")
    }

    private func freshChannel() throws -> ChromiumBridgeChannel? {
        guard let channel = try store.channel(profileID: profile.id), channel.snapshot.profileID == profile.id,
              Date().timeIntervalSince(channel.snapshot.capturedAt) <= freshness else { return nil }
        return channel
    }
    private func disconnected() -> BookmarkAccessError {
        .unavailable("Aguardando a extensão iMackPeek no \(profile.browser.name). Abra o navegador e conecte o perfil para sincronizar os favoritos.")
    }
}

enum ChromiumNativeFraming {
    static let maximumSize = 16 * 1024 * 1024
    static let maximumResponseSize = 1024 * 1024
    static func encode(_ data: Data) throws -> Data {
        guard data.count <= maximumResponseSize else { throw BookmarkAccessError.invalidData("A coleção de favoritos é grande demais para esta conexão com o navegador.") }
        var length = UInt32(data.count).littleEndian
        var result = withUnsafeBytes(of: &length) { Data($0) }
        result.append(data)
        return result
    }
    static func read(_ receive: (Int) throws -> Data) throws -> Data? {
        func exact(_ count: Int, allowEOF: Bool = false) throws -> Data? {
            var value = Data()
            while value.count < count {
                let next = try receive(count - value.count)
                if next.isEmpty {
                    if value.isEmpty && allowEOF { return nil }
                    throw BookmarkAccessError.invalidData("A mensagem do navegador foi interrompida.")
                }
                guard next.count <= count - value.count else { throw BookmarkAccessError.invalidData("A mensagem do navegador é inválida.") }
                value.append(next)
            }
            return value
        }
        guard let header = try exact(4, allowEOF: true) else { return nil }
        let size = header.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << ($1.offset * 8) }
        guard size > 0, size <= maximumSize else { throw BookmarkAccessError.invalidData("O tamanho da mensagem do navegador é inválido.") }
        return try exact(Int(size))
    }
}
