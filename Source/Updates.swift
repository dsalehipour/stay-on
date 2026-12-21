import Foundation
import CryptoKit

enum UpdateProblem: Error, LocalizedError {
    case cli, github, invalid, unsigned, location, installation, changed

    var errorDescription: String? {
        switch self {
        case .cli: return "Install GitHub CLI and sign in with gh auth login to access this private repository."
        case .github: return "Couldn’t reach the private release. Check your connection and GitHub CLI sign-in."
        case .invalid: return "GitHub returned an unexpected Stay On release. Try checking again."
        case .unsigned: return "The update couldn’t be verified. Your installed app is unchanged."
        case .location: return "Stay On needs a writable location. Move it to Applications and reopen it."
        case .installation: return "Couldn’t install the update. Check disk space and app permissions."
        case .changed: return "The release changed. Check for updates again."
        }
    }
}

// Tags are vMAJOR.MINOR.PATCH, optionally followed by the workflow run and attempt.
struct ReleaseTag: Comparable {
    let version: String
    let revision: [Int]
    private let numbers: [Int]

    init?(_ tag: String) {
        guard tag.first == "v" else { return nil }
        let parts = String(tag.dropFirst()).components(separatedBy: "-r")
        guard parts.count <= 2 else { return nil }
        func parse(_ text: String, count: Int) -> [Int]? {
            let values = text.components(separatedBy: ".").compactMap(Int.init)
            guard values.count == count, values.allSatisfy({ $0 >= 0 }),
                  values.map(String.init).joined(separator: ".") == text else { return nil }
            return values
        }
        guard let base = parse(parts[0], count: 3),
              let build = parse(parts.count == 2 ? parts[1] : "0.0", count: 2) else { return nil }
        version = parts[0]
        revision = build
        numbers = base + build
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.numbers.lexicographicallyPrecedes(rhs.numbers)
    }
}

struct AppRelease: Decodable, Equatable {
    struct Asset: Decodable, Equatable {
        let name: String
        let digest: String?
        let state: String
    }
    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]
    var label: String { String(tag_name.dropFirst()) }

    func newer(than installed: String) throws -> AppRelease? {
        guard !draft, !prerelease, let incoming = ReleaseTag(tag_name),
              let current = ReleaseTag(installed) else { throw UpdateProblem.invalid }
        guard incoming > current else { return nil }
        guard let hash = archiveDigest, hash.hasPrefix("sha256:"), hash.count == 71,
              assets.contains(where: { $0.name == "Stay-On.zip.sig" && $0.state == "uploaded" })
        else { throw UpdateProblem.unsigned }
        return self
    }

    var archiveDigest: String? {
        assets.first { $0.name == "Stay-On.zip" && $0.state == "uploaded" }?.digest
    }

    func verify(archive: Data, signature: Data, publicKey: String) throws {
        let hash = SHA256.hash(data: archive).map { String(format:"%02x", $0) }.joined()
        guard "sha256:" + hash == archiveDigest,
              let bytes = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: bytes),
              key.isValidSignature(signature, for: archive) else { throw UpdateProblem.unsigned }
    }

    func verifyBundle(_ info: [String: Any]) throws {
        guard let tag = ReleaseTag(tag_name),
              info["CFBundleIdentifier"] as? String == "com.dsalehipour.stayon",
              info["CFBundleExecutable"] as? String == "Stay On",
              info["CFBundleShortVersionString"] as? String == tag.version,
              info["StayOnReleaseTag"] as? String == tag_name else { throw UpdateProblem.unsigned }
    }
}

enum GitHubUpdates {
    static let repository = "dsalehipour/stay-on"

    static func due(hours: Int, last: Date, now: Date = Date()) -> Bool {
        hours > 0 && now.timeIntervalSince(last) >= Double(hours) * 3600
    }

    // Only gh reads the existing GitHub credentials. No login tokens in URLs, logs or settings.
    static func run(_ path: String, _ args: [String], failure: UpdateProblem) throws -> Data {
        let child = Process(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: path)
        child.arguments = args
        child.currentDirectoryURL = URL(fileURLWithPath: "/")
        child.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                             "GH_HOST": "github.com", "GH_PROMPT_DISABLED": "1",
                             "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1"]
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { throw failure }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { throw failure }
        return data
    }

    static func gh(_ args: [String]) throws -> Data {
        guard let cli = ["/opt/homebrew/bin/gh","/usr/local/bin/gh","/opt/local/bin/gh"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        else { throw UpdateProblem.cli }
        return try run(cli, args, failure: .github)
    }

    static func latest(installed: String) throws -> AppRelease? {
        let json = try gh(["api", "--hostname", "github.com", "repos/\(repository)/releases/latest"])
        guard let release = try? JSONDecoder().decode(AppRelease.self, from: json)
        else { throw UpdateProblem.invalid }
        return try release.newer(than: installed)
    }

    static func stage(_ release: AppRelease, installed: String, publicKey: String,
                      app: URL, backups: URL) throws -> StagedUpdate {
        let fm = FileManager.default
        guard app.lastPathComponent == "Stay On.app", app.resolvingSymlinksInPath() == app.standardizedFileURL,
              fm.isWritableFile(atPath: app.deletingLastPathComponent().path),
              fm.isWritableFile(atPath: app.path) else { throw UpdateProblem.location }
        guard try latest(installed: installed) == release else { throw UpdateProblem.changed }
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        do {
            _ = try gh(["release", "download", release.tag_name, "--repo", "github.com/" + repository,
                        "--pattern", "Stay-On.zip", "--pattern", "Stay-On.zip.sig", "--dir", work.path])
            let zip = work.appendingPathComponent("Stay-On.zip")
            try release.verify(archive: Data(contentsOf: zip),
                               signature: Data(contentsOf: zip.appendingPathExtension("sig")), publicKey: publicKey)
            _ = try run("/usr/bin/ditto", ["-x","-k",zip.path,work.path], failure: .unsigned)
            let next = work.appendingPathComponent("Stay On.app", isDirectory: true)
            _ = try run("/usr/bin/codesign", ["--verify","--deep","--strict",next.path], failure: .unsigned)
            let data = try Data(contentsOf: next.appendingPathComponent("Contents/Info.plist"))
            guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String:Any]
            else { throw UpdateProblem.unsigned }
            try release.verifyBundle(info)
            try fm.createDirectory(at: backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let backup = backups.appendingPathComponent("Stay On \(installed) \(UUID().uuidString).zip")
            let tempBackup = work.appendingPathComponent("previous.zip")
            _ = try run("/usr/bin/ditto", ["-c","-k","--keepParent","--norsrc",app.path,tempBackup.path], failure: .installation)
            try fm.moveItem(at: tempBackup, to: backup)
            return StagedUpdate(current: app, candidate: next)
        } catch {
            try? fm.removeItem(at: work)
            throw error
        }
    }
}

struct StagedUpdate {
    let current: URL
    let candidate: URL

    func discard() {
        try? FileManager.default.removeItem(at: candidate.deletingLastPathComponent())
    }

    // The replacement waits for the old helper to exit before starting its own.
    func restart(login: Bool) throws -> Pipe {
        defer { discard() }
        let gate = Pipe()
        try install { executable in
            let child = Process()
            child.executableURL = executable
            child.arguments = ["--after-update"] + (login ? ["--restore-login"] : [])
            child.standardInput = gate
            try child.run()
        }
        return gate
    }

    // Both locations are on the app's volume. A failed launch swaps the old bundle back.
    func install(launch: (URL) throws -> Void) throws {
        func swap() throws {
            guard renamex_np(current.path, candidate.path, UInt32(RENAME_SWAP)) == 0
            else { throw UpdateProblem.installation }
        }
        try swap()
        do { try launch(current.appendingPathComponent("Contents/MacOS/Stay On")) }
        catch { try swap(); throw UpdateProblem.installation }
    }
}
