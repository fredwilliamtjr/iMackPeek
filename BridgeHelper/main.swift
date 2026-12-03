import Foundation

// A per-browser wrapper supplies argv[1]. The browser's extension origin is the
// next argument supplied by Native Messaging; it never selects a browser/profile.
let arguments = CommandLine.arguments
let input = FileHandle.standardInput
let output = FileHandle.standardOutput
let store = ChromiumBridgeStore()
let host = ChromiumBridgeHost(store: store)
let browser = arguments.count > 1 ? BrowserKind(rawValue: arguments[1]) : nil
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]

func reply(_ value: ChromiumBridgeResponse) throws {
    let data = try encoder.encode(value)
    try output.write(contentsOf: ChromiumNativeFraming.encode(data))
}

guard let browser, browser == .chrome || browser == .canary else { exit(2) }
while true {
    do {
        guard let data = try ChromiumNativeFraming.read({ try input.read(upToCount: $0) ?? Data() }) else { break }
        do {
            let message = try JSONDecoder().decode(ChromiumBridgeMessage.self, from: data)
            let candidates = BrowserProfileDiscovery.discover().filter { $0.browser == browser }
            let response = try host.handle(message: message, browser: browser, candidates: candidates) { profile in
                try BookmarkAdapterFactory.make(profile: profile, backupDirectory: store.directory.appendingPathComponent("unused-backups")).read()
            }
            try reply(response)
        } catch {
            // No paths or raw decoding/system errors are sent to the extension.
            let message = (error as? BookmarkAccessError)?.errorDescription
                ?? "Não foi possível conectar os favoritos. Abra o iMackPeek e revise o perfil escolhido."
            try reply(ChromiumBridgeResponse(error: message))
        }
    } catch { break }
}
