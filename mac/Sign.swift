import Foundation
import CryptoKit

// A release job is the only place where the private key is available.
guard let encoded = ProcessInfo.processInfo.environment["RELAY_RELEASE_P256"],
      let der = Data(base64Encoded:encoded) else { fatalError("Missing release signing key") }
let key = try P256.Signing.PrivateKey(derRepresentation:der)
let pinPath = CommandLine.arguments.count == 2 ? CommandLine.arguments[1] : "mac/update-public.der.b64"
let pinned = try String(contentsOfFile:pinPath,encoding:.utf8).filter { !$0.isWhitespace }
guard key.publicKey.derRepresentation.base64EncodedString() == pinned else { fatalError("Unexpected release key") }
let zip = URL(fileURLWithPath:"outputs/Relay-macOS.zip")
let sig = try key.signature(for:Data(contentsOf:zip))
try sig.derRepresentation.write(to:zip.appendingPathExtension("sig"))
