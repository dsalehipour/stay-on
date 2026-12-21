import CryptoKit
import Foundation

// GitHub Actions exposes this secret only to the signing step.
let archive = URL(fileURLWithPath: CommandLine.arguments[1])
let plist = try Data(contentsOf: URL(fileURLWithPath: "Assets/Info.plist"))
let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
guard let encoded = ProcessInfo.processInfo.environment["STAY_ON_UPDATE_SIGNING_KEY"],
      let bytes = Data(base64Encoded: encoded),
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: bytes),
      key.publicKey.rawRepresentation.base64EncodedString() == info?["StayOnUpdatePublicKey"] as? String
else {
    print("Missing update signing key or public key mismatch.")
    exit(1)
}
let data = try Data(contentsOf: archive)
let signature = try key.signature(for: data)
guard key.publicKey.isValidSignature(signature, for: data) else { exit(1) }
try signature.write(to: archive.appendingPathExtension("sig"), options: .atomic)
