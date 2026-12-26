import Foundation
import CryptoKit
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath:CommandLine.arguments[1]))
print(key.publicKey.rawRepresentation.base64EncodedString())
