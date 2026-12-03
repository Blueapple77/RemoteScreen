import Foundation
import Network
import Security
import CryptoKit

public enum RSError: Error, LocalizedError, CustomStringConvertible {
    case closed
    case timeout
    case badFrame(String)
    case authFailed(String)
    case wrongFingerprint(expected: String, got: String)
    case notConnected
    case server(String)

    public var errorDescription: String? {
        switch self {
        case .closed: return "Spojení bylo ukončeno."
        case .timeout: return "Spojení vypršelo (timeout)."
        case .badFrame(let m): return "Neplatná zpráva: \(m)"
        case .authFailed(let m): return "Přihlášení selhalo: \(m)"
        case .wrongFingerprint: return "Otisk certifikátu neodpovídá uloženému."
        case .notConnected: return "Nejsme připojení."
        case .server(let m): return m
        }
    }

    public var description: String { errorDescription ?? "RSError" }
}

/// Bezpečné „pouze jednou“ razítko pro resume continuationů.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if used { return false }
        used = true
        return true
    }
}

final class BoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ v: Bool = false) { value = v }
    func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// Snímá otisk certifikátu z TLS handshake (sdílený mezi verify blokem a volajícím).
final class FingerprintBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    var observed: String? {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

enum TLSTrust {
    /// TLS parametry, které přijímají self-signed certifikát serveru, ale hlídají jeho SHA-256 otisk.
    /// `expectedFingerprint == nil` → přijmout cokoli a otisk zaznamenat (první připojení = TOFU).
    static func makeParameters(expectedFingerprint: String?, box: FingerprintBox) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let queue = DispatchQueue(label: "com.remotescreen.ios.verify")
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let cert = SecTrustGetCertificateAtIndex(secTrust, 0) else {
                complete(false)
                return
            }
            let der = SecCertificateCopyData(cert) as Data
            let fp = AuthCrypto.fingerprint(der)
            box.observed = fp
            if let expected = expectedFingerprint {
                complete(fp.caseInsensitiveCompare(expected) == .orderedSame)
            } else {
                complete(true)
            }
        }, queue)
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(tls, at: 0)
        return params
    }
}

/// Rámcované čtení/zápis zpráv nad NWConnection ([1 B typ][4 B délka LE][payload]).
/// Číst má vždy jen jedno vlákno/smyčka najednou; zápis je thread-safe (NWConnection to garantuje).
public final class ByteStream: @unchecked Sendable {
    private let conn: NWConnection
    private let queue = DispatchQueue(label: "com.remotescreen.ios.conn")
    private var carry = Data()          // jen z read cesty
    private let down = BoolBox()

    init(connection: NWConnection) { self.conn = connection }

    /// Spustí spojení a čeká na TLS `ready` (nebo timeout / chybu).
    func start(timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let once = OnceFlag()
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { cont.resume() }
                case .failed(let e):
                    if once.claim() { cont.resume(throwing: e) }
                case .cancelled:
                    if once.claim() { cont.resume(throwing: RSError.closed) }
                default:
                    break // .waiting – např. čeká na povolení lokální sítě; rozhodne timeout níže
                }
            }
            conn.start(queue: queue)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [conn] in
                if once.claim() {
                    cont.resume(throwing: RSError.timeout)
                    conn.cancel()
                }
            }
        }
    }

    /// Přesně `n` bajtů; `nil` = spojení korektně skončilo.
    func readExactly(_ n: Int) async throws -> Data? {
        if n == 0 { return Data() }
        var out = Data(capacity: n)
        if !carry.isEmpty {
            let take = min(carry.count, n)
            out.append(carry[carry.startIndex..<carry.startIndex + take])
            carry.removeSubrange(carry.startIndex..<carry.startIndex + take)
        }
        while out.count < n {
            guard let chunk = try await receiveChunk(min: n - out.count) else {
                if out.isEmpty { return nil }
                throw RSError.badFrame("Spojení přerušeno uprostřed zprávy.")
            }
            out.append(chunk)
        }
        if out.count > n {
            carry = out[(out.startIndex + n)...]
            out = out[out.startIndex..<(out.startIndex + n)]
        }
        return out
    }

    private func receiveChunk(min need: Int) async throws -> Data? {
        let conn = self.conn
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data?, Error>) in
                conn.receive(minimumIncompleteLength: max(1, need), maximumLength: max(1 << 20, need)) { data, _, isComplete, error in
                    if let error {
                        cont.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        cont.resume(returning: data)
                    } else {
                        cont.resume(returning: isComplete ? nil : Data())
                    }
                }
            }
        } onCancel: {
            conn.cancel()
        }
    }

    public func readMessage() async throws -> Message? {
        guard let header = try await readExactly(5) else { return nil }
        let typeByte = header[header.startIndex]
        guard let type = MsgType(rawValue: typeByte) else {
            throw RSError.badFrame("neznámý typ zprávy \(typeByte)")
        }
        let len = Int(header[header.startIndex + 1])
            | Int(header[header.startIndex + 2]) << 8
            | Int(header[header.startIndex + 3]) << 16
            | Int(header[header.startIndex + 4]) << 24
        guard len >= 0, len <= RSProtocolInfo.maxPayload else {
            throw RSError.badFrame("neplatná délka zprávy \(len)")
        }
        let payload = try await readExactly(len) ?? Data()
        return Message(type, payload)
    }

    /// Požár-a-zapomeň; NWConnection garantuje pořadí fronty.
    public func send(_ message: Message) {
        guard !down.get() else { return }
        let payload = message.payload
        var header = Data([message.type.rawValue])
        let len = payload.count
        header.append(UInt8(len & 0xFF))
        header.append(UInt8((len >> 8) & 0xFF))
        header.append(UInt8((len >> 16) & 0xFF))
        header.append(UInt8((len >> 24) & 0xFF))
        if len <= 64 * 1024 {
            // malé zprávy jedním zápisem = jeden TLS záznam (jako server)
            conn.send(content: header + payload, completion: .contentProcessed { [down] error in
                if error != nil { down.set(true) }
            })
        } else {
            conn.send(content: header + payload, completion: .contentProcessed { [down] error in
                if error != nil { down.set(true) }
            })
        }
    }

    public func close() {
        down.set(true)
        conn.cancel()
    }
}
