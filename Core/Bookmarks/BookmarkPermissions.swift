import Foundation

enum BookmarkPermissions {
    // Apple documents this URL for macOS 13+ in the Endpoint Security headers.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!

    static func needsGuidance(profiles: [BrowserProfile], selectedIDs: Set<String>) -> Bool {
        profiles.contains { selectedIDs.contains($0.id) && $0.accessIssue == .permissionDenied }
    }

    /// Resolve temporary discovery IDs even after restarting with newly granted access.
    static func resolveSelection(profiles: [BrowserProfile], selectedIDs: Set<String>, sourceID: String)
        -> (selectedIDs: Set<String>, sourceID: String) {
        let currentIDs = Set(profiles.map(\.id))
        let temporaryIDs = selectedIDs.union([sourceID]).filter {
            $0.contains(":unavailable:") && !currentIDs.contains($0)
        }
        var selection = selectedIDs
        var source = sourceID
        for oldID in temporaryIDs {
            let browser = BrowserKind(rawValue: String(oldID.prefix { $0 != ":" }))
            let candidates = profiles.filter { $0.browser == browser && $0.discoveryIssue == nil }
            let wasSelected = selection.remove(oldID) != nil
            if candidates.count == 1 {
                if wasSelected { selection.insert(candidates[0].id) }
                if source == oldID { source = candidates[0].id }
            } else if source == oldID {
                source = ""
            }
        }
        return (selection, source)
    }

}
