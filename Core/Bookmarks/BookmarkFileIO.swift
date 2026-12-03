import Foundation
import CryptoKit
import AppKit
import Darwin

/// Shared file primitives. Browser files are never created when their source is missing.
enum BookmarkFileIO {
    static func read(_ url: URL) throws -> Data {
        do { return try Data(contentsOf: url) }
        catch {
            let denied = isPermissionDenied(error)
            let guidance = denied ? " Autorize o Acesso Total ao Disco para o iMackPeek em Ajustes do Sistema > Privacidade e Segurança." : ""
            throw BookmarkAccessError.unavailable("Não foi possível ler \(url.lastPathComponent): \(error.localizedDescription)" + guidance)
        }
    }

    static func isPermissionDenied(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(ns.code) { return true }
        if ns.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains(ns.code) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError { return isPermissionDenied(underlying) }
        return false
    }

    static func isMissing(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(ns.code) { return true }
        if ns.domain == NSPOSIXErrorDomain && [Int(ENOENT), Int(ENOTDIR)].contains(ns.code) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError { return isMissing(underlying) }
        return false
    }

    static func revision(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func revision(_ sources: [(String, Data?)]) -> String {
        var bytes = Data()
        for (name, value) in sources {
            bytes.append(Data(name.utf8)); bytes.append(0)
            if let value { bytes.append(Data(revision(value).utf8)) } else { bytes.append(Data("missing".utf8)) }
            bytes.append(0)
        }
        return revision(bytes)
    }

    static func isRunning(_ browser: BrowserKind) -> Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            let identifier = app.bundleIdentifier ?? ""
            return identifier == browser.bundleIdentifier || identifier.hasPrefix(browser.bundleIdentifier + ".")
        }
    }

    static func backup(_ data: Data, source: URL, directory: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let destination = directory.appendingPathComponent("\(stamp)-\(UUID().uuidString)-\(source.lastPathComponent)")
        try data.write(to: destination, options: .withoutOverwriting)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }

    /// Atomic replacement with a last-moment byte comparison. There is no public
    /// compare-and-swap primitive shared with Safari/iCloud; callers retry a conflict.
    static func replace(_ url: URL, original: Data, replacement: Data, validate: () throws -> Void = {}) throws {
        let manager = FileManager.default
        let staging = url.deletingLastPathComponent().appendingPathComponent(".imackpeek-\(UUID().uuidString).tmp")
        defer { try? manager.removeItem(at: staging) }
        try replacement.write(to: staging, options: .withoutOverwriting)
        let attributes = try manager.attributesOfItem(atPath: url.path)
        if let mode = attributes[.posixPermissions] { try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: staging.path) }
        let handle = try FileHandle(forWritingTo: staging)
        try handle.synchronize(); try handle.close()
        try validate()
        guard try read(url) == original else { throw BookmarkAccessError.changedDuringSync }
        guard rename(staging.path, url.path) == 0 else { throw BookmarkAccessError.unavailable("Falha ao substituir \(url.lastPathComponent): \(String(cString: strerror(errno)))") }
    }

    static func validate(_ tree: BookmarkTree) throws {
        var identifiers = Set<String>()
        func visit(_ nodes: [BookmarkNode], depth: Int) throws {
            guard depth < 256 else { throw BookmarkAccessError.invalidData("Árvore de favoritos profunda demais.") }
            for node in nodes {
                guard !node.id.isEmpty, identifiers.insert(node.id).inserted else { throw BookmarkAccessError.invalidData("Identidade de favorito vazia ou duplicada.") }
                if let url = node.url {
                    guard !url.isEmpty, node.children.isEmpty else { throw BookmarkAccessError.invalidData("Favorito com URL inválida ou filhos inesperados.") }
                }
                try visit(node.children, depth: depth + 1)
            }
        }
        try visit(tree.bar + tree.other, depth: 0)
    }
}
