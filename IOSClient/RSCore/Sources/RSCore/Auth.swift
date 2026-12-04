import Foundation
import CryptoKit
import CommonCrypto

/// Odpovídá `RemoteScreen.Shared.AuthCrypto`:
/// klíč = PBKDF2-SHA256(heslo, salt, iterace, 32 B); proof = HMAC-SHA256(klíč, nonce).
public enum AuthCrypto {
    public static func deriveKey(password: String, salt: Data, iterations: Int, keyLength: Int = 32) -> Data {
        var out = Data(count: keyLength)
        let pw = Data(password.utf8)
        let status: Int32 = pw.withUnsafeBytes { pwPtr in
            salt.withUnsafeBytes { saltPtr in
                out.withUnsafeMutableBytes { outPtr in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        pwPtr.baseAddress?.assumingMemoryBound(to: Int8.self), pwPtr.count,
                        saltPtr.baseAddress?.assumingMemoryBound(to: UInt8.self), saltPtr.count,
                        CCPBKDFAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        outPtr.baseAddress?.assumingMemoryBound(to: UInt8.self), keyLength)
                }
            }
        }
        precondition(status == kCCSuccess, "PBKDF2 selhal (status \(status))")
        return out
    }

    public static func proof(key: Data, nonce: Data) -> Data {
        let symmetricKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: nonce, using: symmetricKey)
        return Data(mac)
    }

    /// SHA-256 otisk certifikátu ve tvaru AB:CD:EF…
    public static func fingerprint(_ der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    /// Úplný důkaz pro `AuthResponse`: odvodí klíč z hesla a spočítá HMAC nad noncem.
    public static func proof(password: String, saltBase64: String, iterations: Int, nonceBase64: String) -> String? {
        guard let salt = Data(base64Encoded: saltBase64), let nonce = Data(base64Encoded: nonceBase64) else { return nil }
        let key = deriveKey(password: password, salt: salt, iterations: iterations)
        return proof(key: key, nonce: nonce).base64EncodedString()
    }
}
