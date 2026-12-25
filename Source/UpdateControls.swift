import AppKit

enum UpdateState: Equatable {
    case idle, checking, current, available(AppRelease), installing, failed(String)

    var busy: Bool { self == .checking || self == .installing }
    var available: Bool { if case .available = self { return true }; return false }
    var action: String {
        switch self {
        case .idle, .current: return "Check for Updates"
        case .checking: return "Checking for Updates…"
        case .available(let release): return "Update to \(release.label)"
        case .installing: return "Preparing Update…"
        case .failed: return "Retry Update Check"
        }
    }
}

extension Engine {
    static var installedTag: String {
        Bundle.main.object(forInfoDictionaryKey: "StayOnReleaseTag") as? String ?? "v" + version
    }
    var updateHours: Int { settings["UpdateCheckHours"] ?? 1 }
    var updateInterval: String {
        switch updateHours {
        case 0: return "Manually"
        case 1: return "Hourly"
        case 24: return "Daily"
        case 168: return "Weekly"
        default: return "Every \(updateHours) hr"
        }
    }

    func changeUpdateInterval() {
        let next = [1:24,24:168,168:0,0:1][updateHours] ?? 1
        set("UpdateCheckHours", next)
        checkIfDue()
    }

    func checkIfDue() {
        guard !confirmUpdate, GitHubUpdates.due(hours: updateHours, last: lastUpdateAttempt) else { return }
        checkUpdates()
    }

    func checkUpdates() {
        guard !updates.busy else { return }
        lastUpdateAttempt = Date()
        let installed = Self.installedTag
        let previous = updates
        updates = .checking
        Task {
            do {
                let result = try await Task.detached(priority: .utility) {
                    try await GitHubUpdates.latest(installed: installed)
                }.value
                updates = result.map(UpdateState.available) ?? .current
            } catch {
                updates = previous.available ? previous : .failed(error.localizedDescription)
            }
        }
    }

    func installUpdate() {
        guard confirmUpdate, case let .available(release) = updates, !exporting else { return }
        confirmUpdate = false
        focus = nil
        guard !reading.closed else { error = "Open the lid before restarting Stay On."; return }
        guard let key = Bundle.main.object(forInfoDictionaryKey: "StayOnUpdatePublicKey") as? String
        else { updates = .failed(UpdateProblem.unsigned.localizedDescription); return }
        error = nil
        updates = .installing
        let current = Bundle.main.bundleURL, installed = Self.installedTag
        let backups = Self.support.appendingPathComponent("Previous Versions", isDirectory: true)
        Task {
            do {
                let staged = try await Task.detached(priority: .userInitiated) {
                    try await GitHubUpdates.stage(release, installed: installed, publicKey: key, app: current, backups: backups)
                }.value
                guard !reading.closed else {
                    staged.discard()
                    updates = .available(release)
                    error = "Open the lid before restarting Stay On."
                    return
                }
                refreshLogin()
                updateGate = try staged.restart(login: login)
                NSApp.terminate(nil)
            } catch {
                updates = .failed((error as? UpdateProblem ?? .installation).localizedDescription)
            }
        }
    }
}
