// Build host only. Production uses a non-exportable signing key in the login Keychain.
// The staging path accepts only an ephemeral P-256 test key, never the production key.
import Foundation
import Security
import CryptoKit

let args = CommandLine.arguments
let action = args.dropFirst().first ?? ""
let beta = ["check-beta", "sign-beta", "prepare-beta"].contains(action)
let tag = Data((beta ? "app.folio.htmltoepub.beta.universal.v2" : "app.folio.htmltoepub.universal.v1").utf8)
let type = kSecAttrKeyTypeECSECPrimeRandom
let alg = SecKeyAlgorithm.ecdsaSignatureMessageX962SHA256
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
func findKey() -> SecKey? {
    let query: [CFString: Any] = [kSecClass: kSecClassKey, kSecAttrApplicationTag: tag,
        kSecAttrKeyType: type, kSecAttrKeyClass: kSecAttrKeyClassPrivate, kSecReturnRef: true]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { fail("Architecture signing key unavailable") }
    return (result as! SecKey)
}
func publicData(_ key: SecKey) -> Data {
    guard let pub = SecKeyCopyPublicKey(key), let bytes = SecKeyCopyExternalRepresentation(pub, nil)
        else { fail("Missing public key") }
    return bytes as Data
}
func requireProtectedBetaKey(_ key: SecKey) {
    guard beta else { return }
    guard let attrs = SecKeyCopyAttributes(key) as? [CFString: Any],
          attrs[kSecAttrIsPermanent] as? Bool == true,
          attrs[kSecAttrIsExtractable] as? Bool == false else {
        fail("Expected a permanent, non-exportable beta key")
    }
}
func checkedKey(_ expected: String) -> SecKey {
    guard let key = findKey(), SecKeyIsAlgorithmSupported(key, .sign, alg),
          let attrs = SecKeyCopyAttributes(key) as? [CFString: Any],
          attrs[kSecAttrKeySizeInBits] as? Int == 256,
          publicData(key).base64EncodedString() == expected else { fail("Missing or incorrect architecture key") }
    requireProtectedBetaKey(key)
    return key
}
switch action {
case "check", "check-beta":
    guard args.count == 3 else { fail("Expected public key") }
    _ = checkedKey(args[2])
case "prepare-production", "prepare-beta":
    guard args.count == 2 else { fail("Unexpected argument") }
    if let key = findKey() {
        requireProtectedBetaKey(key)
        print(publicData(key).base64EncodedString())
    } else {
        var options: [CFString: Any] = [kSecAttrKeyType: type, kSecAttrKeySizeInBits: 256,
            kSecPrivateKeyAttrs: [kSecAttrApplicationTag: tag, kSecAttrIsPermanent: true, kSecAttrIsExtractable: false] as [CFString: Any]]
        // The login Keychain can ignore the nested extractability setting.
        if beta { options[kSecAttrIsExtractable] = false }
        guard let key = SecKeyCreateRandomKey(options as CFDictionary, nil) else { fail("Key creation failed") }
        requireProtectedBetaKey(key)
        print(publicData(key).base64EncodedString())
    }
case "test-key" where !beta && args.count == 3:
    let key = P256.Signing.PrivateKey()
    try key.rawRepresentation.write(to: URL(fileURLWithPath: args[2]), options: .withoutOverwriting)
    print(key.publicKey.x963Representation.base64EncodedString())
case "sign", "sign-beta":
    guard args.count == 3 || (!beta && args.count == 4) else { fail("Unexpected signing arguments") }
    let message = FileHandle.standardInput.readDataToEndOfFile()
    if args.count == 4 {
        let key = try P256.Signing.PrivateKey(rawRepresentation: Data(contentsOf: URL(fileURLWithPath: args[3])))
        guard key.publicKey.x963Representation.base64EncodedString() == args[2] else { fail("Wrong test key") }
        print(try key.signature(for: message).derRepresentation.base64EncodedString())
    } else {
        let key = checkedKey(args[2])
        guard let sig = SecKeyCreateSignature(key, alg, message as CFData, nil) else { fail("Architecture signing failed") }
        print((sig as Data).base64EncodedString())
    }
default: fail("Unknown architecture key operation")
}
