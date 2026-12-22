import CryptoKit
import Foundation

// Only the public key is needed on the GitHub runner.
let args = CommandLine.arguments
guard args.count == 4, let rawKey = Data(base64Encoded: args[1]),
      let signature = Data(base64Encoded: args[2]) else {
    exit(1)
}
let key = try Curve25519.Signing.PublicKey(rawRepresentation: rawKey)
let dmg = try Data(contentsOf: URL(fileURLWithPath: args[3]), options: .mappedIfSafe)
guard key.isValidSignature(signature, for: dmg) else {
    FileHandle.standardError.write(Data("Invalid Sparkle signature\n".utf8))
    exit(1)
}
