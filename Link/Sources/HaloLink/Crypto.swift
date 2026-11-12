import CryptoKit
import Foundation

/// One direction of the encrypted session. The nonce is a frame counter that is never sent,
/// so a dropped, repeated or reordered frame fails to open just like a modified one.
struct CipherState {
    let key: SymmetricKey
    private var counter: UInt64 = 0

    init(key: SymmetricKey) { self.key = key }

    private mutating func nextNonce() throws -> ChaChaPoly.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        counter += 1
        return try ChaChaPoly.Nonce(data: bytes)
    }

    mutating func seal(_ plaintext: Data) throws -> Data {
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: nextNonce())
        // CryptoKit hands back slices; copy into a Data that starts at index 0.
        var frame = Data(capacity: plaintext.count + 16)
        frame.append(box.ciphertext)
        frame.append(box.tag)
        return frame
    }

    mutating func open(_ frame: Data) throws -> Data {
        do {
            guard frame.count >= 16 else { throw LinkError.authenticationFailed }
            let box = try ChaChaPoly.SealedBox(nonce: nextNonce(), ciphertext: frame.dropLast(16), tag: frame.suffix(16))
            return try ChaChaPoly.open(box, using: key)
        } catch {
            throw LinkError.authenticationFailed
        }
    }
}

struct SessionKeys {
    var clientToHost: SymmetricKey
    var hostToClient: SymmetricKey
    /// The long-term pairing key; only kept after a pairing handshake.
    var pairing: Data

    /// `secret` is the handshake's Diffie-Hellman output, `salt` the stored pairing key (empty when pairing),
    /// `transcript` every handshake message as sent, so both sides must have seen the same handshake.
    init(secret: Data, salt: Data, transcript: Data) {
        let info = Data("HaloLink v1 session".utf8) + SHA256.hash(data: transcript)
        let output = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: salt, info: info, outputByteCount: 96)
            .withUnsafeBytes { Data($0) }
        clientToHost = SymmetricKey(data: output[0..<32])
        hostToClient = SymmetricKey(data: output[32..<64])
        pairing = Data(output[64..<96])
    }
}

/// Password-authenticated key exchange for the 6-digit code, in the style of CPace over P-256,
/// built only from CryptoKit calls: both sides derive a curve point from the code, exchange
/// `scalar * point` (x coordinate only) and arrive at the same secret only if the codes match.
/// Someone who does not know the code gets one guess per attempt and learns nothing to test offline.
enum CPace {
    typealias Scalar = P256.KeyAgreement.PrivateKey

    /// Hash to a curve point by trying counters until the hash is a valid x coordinate (about half are).
    static func generator(code: String, sessionID: Data) throws -> P256.KeyAgreement.PublicKey {
        for counter in UInt8.min...UInt8.max {
            var hash = SHA256()
            hash.update(data: Data("HaloLink v1 pairing".utf8) + [counter, UInt8(truncatingIfNeeded: code.utf8.count)] + Data(code.utf8) + sessionID)
            if let point = try? P256.KeyAgreement.PublicKey(compressedRepresentation: [0x02] + Data(hash.finalize())) {
                return point
            }
        }
        throw LinkError.pairingFailed
    }

    static func share(_ scalar: Scalar, generator: P256.KeyAgreement.PublicKey) throws -> Data {
        try scalar.sharedSecretFromKeyAgreement(with: generator).withUnsafeBytes { Data($0) }
    }

    /// CryptoKit rejects a share that is not a point on the curve.
    static func secret(_ scalar: Scalar, peerShare: Data) throws -> Data {
        guard peerShare.count == 32, let point = try? P256.KeyAgreement.PublicKey(compressedRepresentation: [0x02] + peerShare) else {
            throw LinkError.protocolViolation
        }
        return try scalar.sharedSecretFromKeyAgreement(with: point).withUnsafeBytes { Data($0) }
    }
}

func randomBytes(_ count: Int) -> Data {
    Data((0..<count).map { _ in UInt8.random(in: .min ... .max) })
}
