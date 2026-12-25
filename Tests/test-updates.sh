#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d "${TMPDIR:-/tmp}/StayOnUpdates.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
import CryptoKit

func rejects(_ operation: () throws -> Void) {
    do { try operation(); fatalError("Unexpectedly accepted invalid update") } catch {}
}

let start = Date(timeIntervalSince1970: 100)
precondition(!GitHubUpdates.due(hours: 0, last: .distantPast))
precondition(GitHubUpdates.due(hours: 1, last: .distantPast))
for hours in [1, 24, 168] {
    let next = start.addingTimeInterval(Double(hours) * 3600)
    precondition(!GitHubUpdates.due(hours: hours, last: start, now: next.addingTimeInterval(-1)))
    precondition(GitHubUpdates.due(hours: hours, last: start, now: next))
}
print("Launch, manual, hourly, daily and weekly schedules passed")

let key = Curve25519.Signing.PrivateKey()
let trust = key.publicKey.rawRepresentation.base64EncodedString()
let bytes = Data("Stay On fixture".utf8)
let digest = "sha256:" + SHA256.hash(data: bytes).map { String(format: "%02x",$0) }.joined()
let signature = try key.signature(for: bytes)
let archive = AppRelease.Asset(name: "Stay-On.zip", digest: digest, state: "uploaded")
let sig = AppRelease.Asset(name: "Stay-On.zip.sig", digest: nil, state: "uploaded")
func fixture(tag: String = "v1.10.0", draft: Bool = false, preview: Bool = false,
             files: [AppRelease.Asset] = [archive,sig]) -> AppRelease {
    AppRelease(tag_name: tag, draft: draft, prerelease: preview, assets: files)
}
let release = fixture()
let newer = try release.newer(than: "v1.9.9-r10.2")
let same = try release.newer(than: "v1.10.0")
let older = try fixture(files: []).newer(than: "v2.0.0")
let updated = try fixture(tag:"v1.10.0-r11.1").newer(than:"v1.10.0-r9.3")
let rerun = try fixture(tag:"v1.10.0-r11.2").newer(than:"v1.10.0-r11.1")
precondition(newer == release && same == nil && older == nil && updated != nil && rerun != nil)
for bad in [fixture(draft:true),fixture(preview:true),fixture(files:[archive]),fixture(files:[sig]),
            fixture(tag:"v1.20.0-alpha"),fixture(tag:"1.20"),fixture(tag:"v1.20.0/../../test")] {
    rejects { _ = try bad.newer(than:"v1.2.1") }
}
print("Release ordering, reruns, missing assets and invalid tags passed")

try release.verify(archive:bytes,signature:signature,publicKey:trust)
rejects { try release.verify(archive:bytes + Data([1]),signature:signature,publicKey:trust) }
rejects { try release.verify(archive:bytes,signature:Data(),publicKey:trust) }
rejects { try release.verify(archive:bytes,signature:signature,
                             publicKey:Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()) }
let info = ["CFBundleIdentifier":"com.dsalehipour.stayon","CFBundleExecutable":"Stay On",
            "CFBundleShortVersionString":"1.10.0","StayOnReleaseTag":"v1.10.0"]
try release.verifyBundle(info)
for field in info.keys {
    var bad = info
    bad[field] = "wrong"
    rejects { try release.verifyBundle(bad) }
}
print("Archive, signature, key, bundle identity and version checks passed")

// Canned responses only. No live requests.
final class Stub: URLProtocol {
    static var replies: [String: (Int, Data)] = [:]
    static var requests: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        guard let (status, body) = Self.replies[request.url!.absoluteString] else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        }
        let reply = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
final class Box<T> { var result: Result<T, Error>? }
func wait<T>(_ operation: @escaping () async throws -> T) throws -> T {
    let box = Box<T>(), done = DispatchSemaphore(value: 0)
    Task.detached {
        do { box.result = .success(try await operation()) } catch { box.result = .failure(error) }
        done.signal()
    }
    done.wait()
    return try box.result!.get()
}
func fails<T>(_ expected: UpdateProblem, _ operation: @escaping () async throws -> T) {
    do { _ = try wait(operation); fatalError("Unexpectedly succeeded") }
    catch { precondition(error as? UpdateProblem == expected, "\(error)") }
}
let config = GitHubUpdates.session.configuration
precondition(config.httpCookieStorage == nil && config.urlCredentialStorage == nil)
config.protocolClasses = [Stub.self]
let network = URLSession(configuration: config)
let api = "https://api.github.com/repos/dsalehipour/stay-on/releases/latest"
let base = "https://github.com/dsalehipour/stay-on/releases/download/v1.10.0/Stay-On.zip"
let json = Data("""
{"tag_name":"v1.10.0","draft":false,"prerelease":false,"name":"ignored","assets":[
{"name":"Stay-On.zip","digest":"\(digest)","state":"uploaded","size":15},
{"name":"Stay-On.zip.sig","digest":null,"state":"uploaded","size":64}]}
""".utf8)
Stub.replies = [api: (200,json), base: (200,bytes), base + ".sig": (200,signature)]
let found = try wait { try await GitHubUpdates.latest(installed: "v1.9.0", session: network) }
let none = try wait { try await GitHubUpdates.latest(installed: "v1.10.0", session: network) }
let saved = try wait { try await GitHubUpdates.download(release, publicKey: trust, session: network) }
precondition(found == release && none == nil && saved == bytes)
precondition(Stub.requests.compactMap { $0.url?.absoluteString } == [api,api,base,base + ".sig"])
for request in Stub.requests {
    precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
    precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
}
Stub.replies[base] = (200,bytes + Data([1]))
fails(.unsigned) { try await GitHubUpdates.download(release, publicKey: trust, session: network) }
Stub.replies[base] = (404,Data())
fails(.github) { try await GitHubUpdates.download(release, publicKey: trust, session: network) }
for status in [403,404,429,500] {
    Stub.replies[api] = (status,json)
    fails(.github) { try await GitHubUpdates.latest(installed: "v1.9.0", session: network) }
}
Stub.replies[api] = (200,Data("<html>".utf8))
fails(.invalid) { try await GitHubUpdates.latest(installed: "v1.9.0", session: network) }
Stub.replies[api] = nil
fails(.github) { try await GitHubUpdates.latest(installed: "v1.9.0", session: network) }
print("Signed-out release checks, downloads and network errors passed")

let folder = URL(fileURLWithPath:CommandLine.arguments[1])
let current = folder.appendingPathComponent("Stay On.app")
let candidate = folder.appendingPathComponent("candidate.app")
try FileManager.default.createDirectory(at:current,withIntermediateDirectories:false)
try FileManager.default.createDirectory(at:candidate,withIntermediateDirectories:false)
let marker = current.appendingPathComponent("original")
try Data().write(to:marker)
let staged = StagedUpdate(current:current, candidate:candidate)
rejects { try staged.install { _ in throw UpdateProblem.installation } }
precondition(FileManager.default.fileExists(atPath:marker.path))
try staged.install { executable in
    precondition(executable.path == current.path + "/Contents/MacOS/Stay On")
    precondition(!FileManager.default.fileExists(atPath:marker.path))
}
print("Atomic installation and rollback on launch error passed")
SWIFT
xcrun swiftc -swift-version 5 Source/Updates.swift "$tmp/main.swift" -o "$tmp/test"
"$tmp/test" "$tmp"
