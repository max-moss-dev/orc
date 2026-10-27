import CryptoKit
import Foundation

// Prints "<private seed base64>\n<public key base64>". Sparkle's sign_update accepts the seed via --ed-key-file,
// so the signing key can live in a plain file instead of the login Keychain.
let key = Curve25519.Signing.PrivateKey()
print(key.rawRepresentation.base64EncodedString())
print(key.publicKey.rawRepresentation.base64EncodedString())
