import Foundation
import Network

/// TLS hotové, Challenge přijatý – otisk známe, heslo ještě ne.
/// Aplikace tak uživatel může ověřit otisk certifikátu (TOFU) DRÍVE, než zašle heslo.
public final class PendingConnection: @unchecked Sendable {
    public let host: String
    public let peerFingerprint: String
    public let challenge: AuthChallengeDTO
    private let stream: ByteStream

    init(host: String, stream: ByteStream, fingerprint: String, challenge: AuthChallengeDTO) {
        self.host = host
        self.stream = stream
        self.peerFingerprint = fingerprint
        self.challenge = challenge
    }

    public func abort() {
        stream.close()
    }

    public func authenticate(password: String, clientName: String = "iPhone") async throws -> RemoteSession {
        // PBKDF2 (200k iterací) mimo hlavní vlákno
        let challenge = self.challenge
        let proof: String? = await Task.detached(priority: .userInitiated) {
            AuthCrypto.proof(password: password, saltBase64: challenge.salt,
                             iterations: challenge.iterations, nonceBase64: challenge.nonce)
        }.value
        guard let proof else {
            stream.close()
            throw RSError.badFrame("neplatný salt/nonce od serveru")
        }

        stream.send(Message(MsgType.authResponse,
                            try RSJson.encoder.encode(AuthResponseDTO(proof: proof, clientName: clientName))))

        guard let resultMsg = try await stream.readMessage(), resultMsg.type == MsgType.authResult else {
            stream.close()
            throw RSError.badFrame("server neodpověděl na AuthResponse")
        }
        let result = try resultMsg.json(AuthResultDTO.self)
        if !result.ok {
            stream.close()
            throw RSError.authFailed(result.message)
        }

        let session = RemoteSession(host: host, stream: stream, fingerprint: peerFingerprint, auth: result)
        session.startReceiving()
        return session
    }
}

/// TLS připojení + ověření otisku + přijetí AuthChallenge (ještě bez hesla).
public func rsTLSConnect(host: String, port: UInt16, expectedFingerprint: String?,
                         timeout: TimeInterval = 15) async throws -> PendingConnection {
    let box = FingerprintBox()
    let nwParams = TLSTrust.makeParameters(expectedFingerprint: expectedFingerprint, box: box)
    let conn = NWConnection(host: NWEndpoint.Host(host),
                            port: NWEndpoint.Port(rawValue: port) ?? 47800,
                            using: nwParams)
    let stream = ByteStream(connection: conn)
    do {
        try await stream.start(timeout: timeout)
    } catch {
        stream.close()
        if let expected = expectedFingerprint, let got = box.observed,
           got.caseInsensitiveCompare(expected) != .orderedSame {
            throw RSError.wrongFingerprint(expected: expected, got: got)
        }
        throw error
    }

    guard let challengeMsg = try await stream.readMessage(), challengeMsg.type == MsgType.authChallenge else {
        stream.close()
        throw RSError.badFrame("server neposlal AuthChallenge")
    }
    let challenge: AuthChallengeDTO
    do {
        challenge = try challengeMsg.json(AuthChallengeDTO.self)
    } catch {
        stream.close()
        throw RSError.badFrame("neplatný AuthChallenge")
    }
    return PendingConnection(host: host, stream: stream, fingerprint: box.observed ?? "", challenge: challenge)
}

public struct ConnectParams: Sendable {
    public var host: String
    public var port: UInt16 = RSProtocolInfo.defaultPort
    public var password: String
    /// Očekávaný SHA-256 otisk certifikátu („AB:CD:…“); nil = první připojení (TOFU).
    public var expectedFingerprint: String?
    public var clientName: String = "iPhone"
    public var connectTimeout: TimeInterval = 15

    public init(host: String, port: UInt16 = RSProtocolInfo.defaultPort, password: String,
                expectedFingerprint: String? = nil, clientName: String = "iPhone") {
        self.host = host
        self.port = port
        self.password = password
        self.expectedFingerprint = expectedFingerprint
        self.clientName = clientName
    }
}

/// Připojení + přihlášení v jednom kroce (pro případ, kdy otisk už byl ověřený).
public func rsConnect(_ params: ConnectParams) async throws -> RemoteSession {
    let pending = try await rsTLSConnect(host: params.host, port: params.port,
                                         expectedFingerprint: params.expectedFingerprint,
                                         timeout: params.connectTimeout)
    return try await pending.authenticate(password: params.password, clientName: params.clientName)
}
