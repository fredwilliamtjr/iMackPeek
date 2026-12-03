import Foundation
import CryptoKit

/// Registers only our local native-messaging host. Browser extension activation
/// remains an explicit browser action; no browser preferences/policies change.
enum ChromiumConnectionInstaller {
    static let hostName = "com.smartfull.imackpeek.bookmarks"

    static func register(home: URL, helperURL: URL, extensionDirectory: URL) throws -> String {
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            throw BookmarkServiceError(message: "A conexão dos navegadores não foi incluída nesta instalação. Reinstale o iMackPeek.")
        }
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: extensionDirectory.appendingPathComponent("manifest.json"))) as? [String: Any]
        guard let encoded = manifest?["key"] as? String, let publicKey = Data(base64Encoded: encoded) else {
            throw BookmarkServiceError(message: "A conexão do Chrome está incompleta nesta instalação.")
        }
        let extensionID = SHA256.hash(data: publicKey).prefix(16).flatMap { byte in
            [Character(UnicodeScalar(97 + Int(byte >> 4))!), Character(UnicodeScalar(97 + Int(byte & 15))!)]
        }.map(String.init).joined()
        let support = home.appendingPathComponent("Library/Application Support/iMackPeek/NativeMessagingHosts", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (kind, browserDirectory) in [(BrowserKind.chrome, "Google/Chrome"), (.canary, "Google/Chrome Canary")] {
            let wrapper = support.appendingPathComponent("bridge-\(kind.rawValue).sh")
            let script = "#!/bin/sh\nexec \(shellQuote(helperURL.path)) \(shellQuote(kind.rawValue)) \"$@\"\n"
            try Data(script.utf8).write(to: wrapper, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
            let directory = home.appendingPathComponent("Library/Application Support/\(browserDirectory)/NativeMessagingHosts", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let host: [String: Any] = ["name": hostName, "description": "Conexão local de favoritos do iMackPeek",
                                       "path": wrapper.path, "type": "stdio",
                                       "allowed_origins": ["chrome-extension://\(extensionID)/"]]
            let url = directory.appendingPathComponent(hostName + ".json")
            try JSONSerialization.data(withJSONObject: host, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        return extensionID
    }

    private static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
