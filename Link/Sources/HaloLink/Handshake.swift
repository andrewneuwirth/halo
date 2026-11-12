import CryptoKit
import Foundation

/// Both ways into an encrypted session. Paired devices mix their stored key into a fresh X25519
/// exchange; new devices run the code exchange and keep the key it produces. Either way each side
/// then proves it holds the session keys with one encrypted `ack`, client first.
enum Handshake {
    /// `key` nil means pair. `code` is asked for once the host has shown one.
    static func client(_ channel: Channel, device: LinkDevice, store: PairingStore, key: Data?,
                       code: @Sendable (LinkDevice) async throws -> String) async throws -> LinkDevice {
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let mode: Hello.Mode = key == nil ? .pair(share: nil) : .session(key: ephemeral.publicKey.rawRepresentation)
        var transcript = try await channel.send(.hello(Hello(device: device, nonce: randomBytes(16), mode: mode)))

        let reply = try await channel.receive()
        if case .error(let error) = reply.message { throw error }
        guard case .hello(let hello) = reply.message, isValid(hello) else { throw LinkError.protocolViolation }

        let keys: SessionKeys
        switch (hello.mode, key) {
        case (.session(let hostKey), let key?):
            transcript += reply.encoded
            guard let hostKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: hostKey),
                  let secret = try? ephemeral.sharedSecretFromKeyAgreement(with: hostKey) else { throw LinkError.protocolViolation }
            keys = SessionKeys(secret: secret.withUnsafeBytes { Data($0) }, salt: key, transcript: transcript)
        case (.pair(let hostShare?), nil):
            let generator = try CPace.generator(code: try await code(hello.device), sessionID: sessionID(clientHello: transcript, hostNonce: hello.nonce))
            let scalar = CPace.Scalar()
            transcript += reply.encoded
            transcript += try await channel.send(.pair(share: CPace.share(scalar, generator: generator)))
            keys = SessionKeys(secret: try CPace.secret(scalar, peerShare: hostShare), salt: Data(), transcript: transcript)
        default:
            throw LinkError.protocolViolation
        }

        await channel.secure(send: keys.clientToHost, receive: keys.hostToClient)
        try await channel.send(.ack(id: nil, error: nil))
        // A host without the right key or code cannot answer; it hangs up instead.
        guard let confirmation = try? await channel.receive(), case .ack(nil, nil) = confirmation.message else {
            throw key == nil ? LinkError.pairingFailed : LinkError.authenticationFailed
        }
        if key == nil { try store.setKey(keys.pairing, for: hello.device.id) }
        return hello.device
    }

    /// `beginPairing` shows a fresh code and returns it, or says why this device may not pair now.
    static func host(_ channel: Channel, device: LinkDevice, store: PairingStore,
                     beginPairing: @Sendable (LinkDevice) async -> Result<String, LinkError>) async throws -> LinkDevice {
        let first = try await channel.receive()
        guard case .hello(let hello) = first.message, isValid(hello) else { throw LinkError.protocolViolation }
        var transcript = first.encoded
        let nonce = randomBytes(16)

        func refuse(_ error: LinkError) async -> LinkError {
            _ = try? await channel.send(.error(error))
            return error
        }
        guard hello.version == HaloLink.protocolVersion else { throw await refuse(.unsupportedVersion) }

        let keys: SessionKeys
        let pairing: Bool
        switch hello.mode {
        case .session(let clientKey):
            pairing = false
            guard let key = try store.key(for: hello.device.id) else { throw await refuse(.notPaired) }
            let ephemeral = Curve25519.KeyAgreement.PrivateKey()
            guard let clientKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: clientKey),
                  let secret = try? ephemeral.sharedSecretFromKeyAgreement(with: clientKey) else { throw LinkError.protocolViolation }
            transcript += try await channel.send(.hello(Hello(device: device, nonce: nonce, mode: .session(key: ephemeral.publicKey.rawRepresentation))))
            keys = SessionKeys(secret: secret.withUnsafeBytes { Data($0) }, salt: key, transcript: transcript)
        case .pair:
            pairing = true
            let code: String
            switch await beginPairing(hello.device) {
            case .success(let shown): code = shown
            case .failure(let error): throw await refuse(error)
            }
            let generator = try CPace.generator(code: code, sessionID: sessionID(clientHello: transcript, hostNonce: nonce))
            let scalar = CPace.Scalar()
            transcript += try await channel.send(.hello(Hello(device: device, nonce: nonce, mode: .pair(share: CPace.share(scalar, generator: generator)))))
            let reply = try await channel.receive()
            guard case .pair(let share) = reply.message else { throw LinkError.protocolViolation }
            transcript += reply.encoded
            keys = SessionKeys(secret: try CPace.secret(scalar, peerShare: share), salt: Data(), transcript: transcript)
        }

        await channel.secure(send: keys.hostToClient, receive: keys.clientToHost)
        do {
            guard case .ack(nil, nil) = try await channel.receive().message else { throw LinkError.protocolViolation }
        } catch LinkError.authenticationFailed {
            // The client's first encrypted frame did not open: wrong code, or wrong stored key.
            throw pairing ? LinkError.pairingFailed : LinkError.authenticationFailed
        }
        if pairing { try store.setKey(keys.pairing, for: hello.device.id) }
        try await channel.send(.ack(id: nil, error: nil))
        return hello.device
    }

    private static func isValid(_ hello: Hello) -> Bool {
        !hello.device.id.isEmpty && hello.device.id.utf8.count <= 64 && hello.device.name.utf8.count <= 128 && hello.nonce.count == 16
    }

    /// Ties the code exchange to this one connection.
    private static func sessionID(clientHello: Data, hostNonce: Data) -> Data {
        Data(SHA256.hash(data: clientHello)) + hostNonce
    }
}
