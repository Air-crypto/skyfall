// Verify using only the exact public key that ships to clients.
import CryptoKit
import Foundation

enum Verification: Error { case invalidSignature, malformedInput }

func verify(_ file: Data, signature: String, using key: Curve25519.Signing.PublicKey) throws {
    guard let bytes = Data(base64Encoded: signature), !file.isEmpty,
        key.isValidSignature(bytes, for: file) else { throw Verification.invalidSignature }
    var changed = file
    changed[changed.startIndex] ^= 1
    guard !key.isValidSignature(bytes, for: changed) else { throw Verification.invalidSignature }
}

func run() throws {
    let args = CommandLine.arguments
    guard args.count == 5, let raw = Data(base64Encoded: args[1]) else { throw Verification.malformedInput }
    let key = try Curve25519.Signing.PublicKey(rawRepresentation: raw)
    let xml = try Data(contentsOf: URL(fileURLWithPath: args[2]))
    guard let marker = xml.range(of: Data("<!-- sparkle-signatures:".utf8), options: .backwards),
          let footer = String(data: xml[marker.lowerBound...], encoding: .utf8)
    else { throw Verification.malformedInput }
    let fields = footer.split(separator: "\n").map(String.init)
    guard fields.count == 4, fields[0] == "<!-- sparkle-signatures:", fields[3] == "-->",
          fields[1].hasPrefix("edSignature: "), fields[2] == "length: \(marker.lowerBound)"
    else { throw Verification.malformedInput }
    try verify(Data(xml[..<marker.lowerBound]), signature: String(fields[1].dropFirst("edSignature: ".count)), using: key)
    try verify(try Data(contentsOf: URL(fileURLWithPath: args[3])), signature: args[4], using: key)
    print("Embedded public key verified the feed and disk image. Both modified samples were rejected.")
}

do { try run() } catch {
    FileHandle.standardError.write(Data("Update verification failed: \(error)\n".utf8))
    exit(1)
}
