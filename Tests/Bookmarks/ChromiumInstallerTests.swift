import XCTest
@testable import BookmarkSyncCore

final class ChromiumInstallerTests: XCTestCase {
    func testRegistersOnlyOurHostAndWrapperPreservesPathsWithQuotes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("imackpeek-installer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appendingPathComponent("App's copy/Helpers/bridge")
        let connection = root.appendingPathComponent("connection")
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: connection, withIntermediateDirectories: true)
        try Data("#!/bin/sh\nprintf '%s' \"$1\"\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let key = Data("test public key".utf8).base64EncodedString()
        try JSONSerialization.data(withJSONObject: ["key": key]).write(to: connection.appendingPathComponent("manifest.json"))
        let id = try ChromiumConnectionInstaller.register(home: root, helperURL: helper, extensionDirectory: connection)
        XCTAssertEqual(id.count, 32)
        XCTAssertTrue(id.allSatisfy { ("a"..."p").contains(String($0)) })
        for (folder, browser) in [("Google/Chrome", "chrome"), ("Google/Chrome Canary", "canary")] {
            let hostURL = root.appendingPathComponent("Library/Application Support/\(folder)/NativeMessagingHosts/com.smartfull.imackpeek.bookmarks.json")
            let host = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: hostURL)) as? [String: Any])
            XCTAssertEqual(host["allowed_origins"] as? [String], ["chrome-extension://\(id)/"])
            XCTAssertEqual(host["name"] as? String, "com.smartfull.imackpeek.bookmarks")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: try XCTUnwrap(host["path"] as? String))
            let output = Pipe(); process.standardOutput = output
            try process.run(); process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            XCTAssertEqual(String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8), browser)
        }
    }
}
