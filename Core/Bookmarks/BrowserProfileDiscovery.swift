import Foundation

/// Discovery runs in the app's own identity. Permission errors must remain
/// visible; absence and denial are different states, neither is an empty tree.
enum BrowserProfileDiscovery {
    struct Reader {
        var readData: (URL) throws -> Data
        var contentsOfDirectory: (URL) throws -> [URL]
        var fileExists: (URL) throws -> Bool
        var checkReadable: (URL) throws -> Void

        static var live: Reader {
            Reader(readData: { try Data(contentsOf: $0) }, contentsOfDirectory: {
                try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.isDirectoryKey])
            }, fileExists: {
                do {
                    _ = try FileManager.default.attributesOfItem(atPath: $0.path)
                    return true
                } catch {
                    if BookmarkFileIO.isMissing(error) { return false }
                    throw error
                }
            }, checkReadable: {
                let handle = try FileHandle(forReadingFrom: $0)
                defer { try? handle.close() }
                _ = try handle.read(upToCount: 1)
            })
        }
    }

    static func discover(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                         applicationsRoot: URL = URL(fileURLWithPath: "/Applications"),
                         reader: Reader = .live) -> [BrowserProfile] {
        var result: [BrowserProfile] = []
        let configurations: [(BrowserKind, String, String)] = [
            (.safari, "Library/Safari", "Safari.app"),
            (.chrome, "Library/Application Support/Google/Chrome", "Google Chrome.app"),
            (.canary, "Library/Application Support/Google/Chrome Canary", "Google Chrome Canary.app"),
            (.firefox, "Library/Application Support/Firefox", "Firefox.app")
        ]
        for (browser, suffix, application) in configurations {
            let directory = home.appendingPathComponent(suffix)
            var installed = false
            var installationError: Error?
            for applications in [applicationsRoot, home.appendingPathComponent("Applications")] {
                do { if try reader.fileExists(applications.appendingPathComponent(application)) { installed = true } }
                catch { installationError = error }
            }
            let exists: Bool
            do { exists = try reader.fileExists(directory) }
            catch {
                result.append(unavailable(browser, root: directory, error: error))
                continue
            }
            guard exists || installed || installationError != nil else { continue }
            guard exists else {
                let message = installationError.map { issue(browser, error: $0) } ?? missing(browser)
                result.append(unavailable(browser, root: directory, issue: message,
                                          accessIssue: installationError.flatMap(accessKind)))
                continue
            }
            switch browser {
            case .safari:
                let source = directory.appendingPathComponent("Bookmarks.plist")
                do {
                    guard try reader.fileExists(source) else {
                        result.append(unavailable(browser, root: directory, issue: missing(browser))); continue
                    }
                    try reader.checkReadable(source)
                    result.append(profile(browser, name: "Padrão", directory: directory))
                } catch { result.append(unavailable(browser, root: directory, error: error)) }
            case .chrome, .canary:
                result += chromium(browser, root: directory, reader: reader)
            case .firefox:
                result += firefox(root: directory, reader: reader)
            }
        }
        return result
    }

    private static func chromium(_ browser: BrowserKind, root: URL, reader: Reader) -> [BrowserProfile] {
        var info: [String: [String: Any]] = [:]
        var configurationIssue: String?
        var configurationAccessIssue: BrowserAccessIssue?
        do {
            let bytes = try reader.readData(root.appendingPathComponent("Local State"))
            guard let state = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
                throw BookmarkAccessError.invalidData("O arquivo Local State não contém uma configuração válida.")
            }
            info = (state["profile"] as? [String: Any])?["info_cache"] as? [String: [String: Any]] ?? [:]
        } catch {
            // Local State is optional for profiles with bookmark files. A missing
            // display-name cache is harmless; denial or corrupt JSON is visible.
            if !BookmarkFileIO.isMissing(error) {
                configurationIssue = issue(browser, error: error, file: "Local State")
                configurationAccessIssue = accessKind(error)
            }
        }
        let children: [URL]
        do { children = try reader.contentsOfDirectory(root) }
        catch { return [unavailable(browser, root: root, error: error)] }
        var profiles: [BrowserProfile] = []
        var inaccessibleCandidate: String?
        var inaccessibleKind: BrowserAccessIssue?
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var hasSource = false
            var accessIssue: String?
            var permissionKind: BrowserAccessIssue?
            for file in ["Bookmarks", "AccountBookmarks"] {
                let source = child.appendingPathComponent(file)
                do {
                    if try reader.fileExists(source) {
                        hasSource = true
                        try reader.checkReadable(source)
                    }
                } catch {
                    accessIssue = issue(browser, error: error, file: file)
                    permissionKind = accessKind(error)
                }
            }
            let known = info[child.lastPathComponent] != nil || child.lastPathComponent == "Default" || child.lastPathComponent.hasPrefix("Profile ")
            if hasSource || (known && accessIssue != nil) {
                profiles.append(profile(browser, name: info[child.lastPathComponent]?["name"] as? String ?? child.lastPathComponent,
                                        directory: child, discoveryIssue: accessIssue ?? configurationIssue,
                                        accessIssue: permissionKind ?? configurationAccessIssue))
            } else if let accessIssue { inaccessibleCandidate = accessIssue; inaccessibleKind = permissionKind }
        }
        if profiles.isEmpty {
            profiles.append(unavailable(browser, root: root, issue: configurationIssue ?? inaccessibleCandidate ?? missing(browser),
                                        accessIssue: configurationAccessIssue ?? inaccessibleKind))
        }
        return profiles
    }

    private static func firefox(root: URL, reader: Reader) -> [BrowserProfile] {
        let browser = BrowserKind.firefox
        let ini: String
        do {
            let bytes = try reader.readData(root.appendingPathComponent("profiles.ini"))
            guard let text = String(data: bytes, encoding: .utf8) else {
                throw BookmarkAccessError.invalidData("O arquivo profiles.ini não contém uma configuração UTF-8 válida.")
            }
            ini = text
        } catch { return [unavailable(browser, root: root, error: error, file: "profiles.ini")] }
        var profiles: [BrowserProfile] = []
        var fields: [String: String] = [:]
        var section = ""
        func appendProfile() {
            guard section.hasPrefix("Profile"), let path = fields["Path"], !path.isEmpty else { return }
            let directory = fields["IsRelative"] == "0" ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)
            var problem: String?
            var permissionKind: BrowserAccessIssue?
            do {
                let source = directory.appendingPathComponent("places.sqlite")
                if try reader.fileExists(source) { try reader.checkReadable(source) }
                else { problem = missing(browser) }
            } catch { problem = issue(browser, error: error, file: "places.sqlite"); permissionKind = accessKind(error) }
            profiles.append(profile(browser, name: fields["Name"] ?? directory.lastPathComponent, directory: directory,
                                    discoveryIssue: problem, accessIssue: permissionKind))
        }
        for raw in ini.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("["), line.hasSuffix("]") {
                appendProfile(); fields = [:]; section = String(line.dropFirst().dropLast())
            } else if !line.hasPrefix(";"), !line.hasPrefix("#"), let equal = line.firstIndex(of: "=") {
                fields[String(line[..<equal]).trimmingCharacters(in: .whitespaces)] = String(line[line.index(after: equal)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        appendProfile()
        return profiles.isEmpty ? [unavailable(browser, root: root, issue: missing(browser))] : profiles
    }

    private static func issue(_ browser: BrowserKind, error: Error, file: String? = nil) -> String {
        if BookmarkFileIO.isPermissionDenied(error) {
            return "O macOS bloqueou a leitura dos dados do \(browser.name). Autorize o Acesso Total ao Disco para o iMackPeek em Ajustes do Sistema > Privacidade e Segurança e atualize os perfis."
        }
        if BookmarkFileIO.isMissing(error) { return missing(browser) }
        let target = file.map { " (\($0))" } ?? ""
        return "Não foi possível descobrir os perfis do \(browser.name)\(target): \(error.localizedDescription)"
    }
    private static func missing(_ browser: BrowserKind) -> String {
        "Os dados de favoritos do \(browser.name) não foram encontrados. Abra o navegador para criar ou conferir seus perfis e atualize a lista."
    }
    private static func accessKind(_ error: Error) -> BrowserAccessIssue? {
        BookmarkFileIO.isPermissionDenied(error) ? .permissionDenied : nil
    }
    private static func unavailable(_ browser: BrowserKind, root: URL, error: Error, file: String? = nil) -> BrowserProfile {
        unavailable(browser, root: root, issue: issue(browser, error: error, file: file), accessIssue: accessKind(error))
    }
    private static func unavailable(_ browser: BrowserKind, root: URL, issue: String, accessIssue: BrowserAccessIssue? = nil) -> BrowserProfile {
        BrowserProfile(id: browser.rawValue + ":unavailable:" + root.standardizedFileURL.path,
                       browser: browser, name: "Perfis indisponíveis", directory: root, discoveryIssue: issue, accessIssue: accessIssue)
    }
    private static func profile(_ browser: BrowserKind, name: String, directory: URL, discoveryIssue: String? = nil,
                                accessIssue: BrowserAccessIssue? = nil) -> BrowserProfile {
        BrowserProfile(id: browser.rawValue + ":" + directory.standardizedFileURL.path,
                       browser: browser, name: name, directory: directory, discoveryIssue: discoveryIssue, accessIssue: accessIssue)
    }
}

enum BookmarkAdapterFactory {
    static func make(profile: BrowserProfile, backupDirectory: URL) -> any BookmarkBrowserAdapter {
        if let issue = profile.discoveryIssue { return UnavailableBookmarkAdapter(profile: profile, issue: issue) }
        switch profile.browser {
        case .safari: return SafariBookmarkAdapter(profile: profile, backupDirectory: backupDirectory)
        case .chrome, .canary: return ChromiumBookmarkAdapter(profile: profile, backupDirectory: backupDirectory)
        case .firefox: return FirefoxBookmarkAdapter(profile: profile, backupDirectory: backupDirectory)
        }
    }
}

private struct UnavailableBookmarkAdapter: BookmarkBrowserAdapter {
    let profile: BrowserProfile
    let issue: String
    func read() throws -> BookmarkSnapshot { throw BookmarkAccessError.unavailable(issue) }
    func write(_ tree: BookmarkTree, expectedRevision: String) throws -> BookmarkWriteResult { throw BookmarkAccessError.unavailable(issue) }
}
