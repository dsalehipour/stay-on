import Foundation

enum StayOnStorage {
    // Upgrade without changing the old installation or bringing executable files
    // and process-specific locks into the new app's data directory.
    static func prepare(_ destination: URL) throws {
        let fm = FileManager.default
        let legacy = destination.deletingLastPathComponent()
            .appendingPathComponent("Codex Lid Awake", isDirectory: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let settings = destination.appendingPathComponent("settings.plist")
        guard !fm.fileExists(atPath: settings.path) else { return }
        for filename in ["activity.log", "Exports", "settings.plist"] {
            let old = legacy.appendingPathComponent(filename)
            let new = destination.appendingPathComponent(filename)
            guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { continue }
            try fm.copyItem(at: old, to: new)
        }
    }
}
