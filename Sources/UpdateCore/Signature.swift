import CryptoKit
import Foundation

/// Ed25519 signatures over a release zip's exact bytes, written as base64, the same format as
/// Sparkle's EdDSA signatures (`sparkle:edSignature`, `SUPublicEDKey`, a 32-byte private seed).
public enum UpdateSignature {
    public enum Failure: LocalizedError, Equatable, CustomStringConvertible {
        case badPublicKey, badPrivateKey, badSignature

        public var description: String {
            switch self {
            case .badPublicKey: return "The update key built into Marble isn't a valid Ed25519 public key."
            case .badPrivateKey: return "The signing key isn't a valid Ed25519 private key."
            case .badSignature: return "The signature isn't valid base64 Ed25519."
            }
        }

        public var errorDescription: String? { description }
    }

    /// A new key pair: (private seed, public key), both base64.
    public static func makeKeyPair() -> (privateKey: String, publicKey: String) {
        let key = Curve25519.Signing.PrivateKey()
        return (key.rawRepresentation.base64EncodedString(), key.publicKey.rawRepresentation.base64EncodedString())
    }

    public static func publicKey(forPrivateKey privateKey: String) throws -> String {
        try signingKey(privateKey).publicKey.rawRepresentation.base64EncodedString()
    }

    public static func sign(_ data: Data, privateKey: String) throws -> String {
        try signingKey(privateKey).signature(for: data).base64EncodedString()
    }

    /// True only for a well-formed signature of exactly these bytes by this key.
    public static func isValid(_ signature: String, of data: Data, publicKey: String) throws -> Bool {
        guard let raw = decode(publicKey), raw.count == 32,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { throw Failure.badPublicKey }
        guard let sig = decode(signature), sig.count == 64 else { throw Failure.badSignature }
        return key.isValidSignature(sig, for: data)
    }

    private static func signingKey(_ privateKey: String) throws -> Curve25519.Signing.PrivateKey {
        guard let raw = decode(privateKey), raw.count == 32,
              let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { throw Failure.badPrivateKey }
        return key
    }

    /// Base64, ignoring surrounding whitespace (a `.sig` file ends with a newline).
    private static func decode(_ text: String) -> Data? {
        Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
