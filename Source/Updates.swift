import Foundation
import CryptoKit

enum UpdateProblem: Error, LocalizedError {
    case github, invalid, unsigned, location, installation, changed

    var errorDescription: String? {
        switch self {
        case .github: return "Couldn’t get the latest release from GitHub. Check your connection or try again later."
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

    // Public releases need no account. Nothing is cached, and no cookies or credentials are stored or sent.
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        return URLSession(configuration: config)
    }()

    static func fetch(_ address: String, session: URLSession = session) async throws -> Data {
        guard let url = URL(string: address) else { throw UpdateProblem.invalid }
        var request = URLRequest(url: url)
        request.setValue("Stay-On", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateProblem.github }
        return data
    }

    static func run(_ path: String, _ args: [String], failure: UpdateProblem) throws -> Data {
        let child = Process(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: path)
        child.arguments = args
        child.currentDirectoryURL = URL(fileURLWithPath: "/")
        child.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { throw failure }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { throw failure }
        return data
    }

    static func latest(installed: String, session: URLSession = session) async throws -> AppRelease? {
        let json = try await fetch("https://api.github.com/repos/\(repository)/releases/latest", session: session)
        guard let release = try? JSONDecoder().decode(AppRelease.self, from: json)
        else { throw UpdateProblem.invalid }
        return try release.newer(than: installed)
    }

    // Returns the ZIP only after its digest and signature match.
    static func download(_ release: AppRelease, publicKey: String, session: URLSession = session) async throws -> Data {
        guard ReleaseTag(release.tag_name) != nil else { throw UpdateProblem.invalid }
        let zip = "https://github.com/\(repository)/releases/download/\(release.tag_name)/Stay-On.zip"
        let archive = try await fetch(zip, session: session)
        let signature = try await fetch(zip + ".sig", session: session)
        try release.verify(archive: archive, signature: signature, publicKey: publicKey)
        return archive
    }

    static func stage(_ release: AppRelease, installed: String, publicKey: String,
                      app: URL, backups: URL) async throws -> StagedUpdate {
        let fm = FileManager.default
        guard app.lastPathComponent == "Stay On.app", app.resolvingSymlinksInPath() == app.standardizedFileURL,
              fm.isWritableFile(atPath: app.deletingLastPathComponent().path),
              fm.isWritableFile(atPath: app.path) else { throw UpdateProblem.location }
        guard try await latest(installed: installed) == release else { throw UpdateProblem.changed }
        let archive = try await download(release, publicKey: publicKey)
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        do {
            let zip = work.appendingPathComponent("Stay-On.zip")
            try archive.write(to: zip)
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
