import Foundation

/// Připojená a přihlášená relace k serveru.
/// Třída (ne actor): všechny metody odesílání jsou thread-safe přes NWConnection,
/// čtecí smyčka je přes AsyncStream.
public final class RemoteSession: @unchecked Sendable {
    public let peerFingerprint: String
    public let auth: AuthResultDTO
    public let host: String
    public let messages: AsyncStream<Message>

    private let stream: ByteStream
    private let continuation: AsyncStream<Message>.Continuation
    private nonisolated(unsafe) var receiveTask: Task<Void, Never>?
    private let closed = BoolBox()

    init(host: String, stream: ByteStream, fingerprint: String, auth: AuthResultDTO) {
        self.host = host
        self.stream = stream
        self.peerFingerprint = fingerprint
        self.auth = auth
        var cont: AsyncStream<Message>.Continuation!
        self.messages = AsyncStream { c in cont = c }
        self.continuation = cont
    }

    public var isClosed: Bool { closed.get() }

    func startReceiving() {
        receiveTask = Task.detached(priority: .userInitiated) { [stream, continuation, closed] in
            do {
                while !Task.isCancelled {
                    guard let msg = try await stream.readMessage() else { break }
                    continuation.yield(msg)
                }
            } catch {
                // chyba čtení = spojení spadlo; ukončíme stream
            }
            closed.set(true)
            continuation.finish()
        }
    }

    // ---------- odesílání (thread-safe) ----------

    public func send(_ type: MsgType, _ payload: Data = Data()) {
        stream.send(Message(type, payload))
    }

    public func sendJSON<T: Encodable>(_ type: MsgType, _ value: T) {
        guard let data = try? RSJson.encoder.encode(value) else { return }
        send(type, data)
    }

    // ---------- vstup ----------

    /// Posun kurzoru; souřadnice normalizované 0…1 v rámci přenášeného displeje.
    public func mouseMove(x: Float, y: Float) {
        send(.mouseMove, Bin.mouseMove(x: x, y: y))
    }

    /// button: 0 = levé, 1 = pravé, 2 = prostřední
    public func mouseButton(_ button: UInt8, down: Bool, clicks: UInt8 = 1, x: Float, y: Float) {
        send(.mouseButton, Bin.mouseButton(button, down: down, clicks: clicks, x: x, y: y))
    }

    public func scroll(dy: Int16, dx: Int16 = 0) {
        send(.mouseScroll, Bin.scroll(dy: dy, dx: dx))
    }

    /// macOS virtual key code (kVK_*)
    public func key(_ macKeyCode: UInt16, down: Bool) {
        send(.key, Bin.key(macKeyCode, down: down))
    }

    public func type(_ text: String) {
        guard !text.isEmpty else { return }
        send(.text, Bin.text(text))
    }

    public func releaseAll() { send(.releaseAll) }

    // ---------- obraz ----------

    public func streamStart(displayIndex: Int = 0, fps: Int = 24, quality: Int = 75,
                            maxWidth: Int = 0, delta: Bool = true) {
        sendJSON(.streamStart, StreamStartDTO(displayIndex: displayIndex, fps: fps, quality: quality,
                                              maxWidth: maxWidth, delta: delta))
    }

    public func streamStop() { send(.streamStop) }
    public func frameAck() { send(.frameAck) }

    public func thumbGet(displayIndex: Int = 0) {
        send(.thumbGet, Data([UInt8(displayIndex)]))
    }

    // ---------- systém ----------

    public func ping() {
        send(.ping, Bin.text(String(Date().timeIntervalSince1970)))
    }

    public func action(_ name: String, arg: String? = nil) {
        sendJSON(.action, ActionRequestDTO(name: name, arg: arg))
    }

    public func clipboardGet() { send(.clipboardGet) }

    public func clipboardSet(_ text: String) {
        sendJSON(.clipboardSet, ClipboardTextDTO(text: text))
    }

    public func clipboardWatch(_ on: Bool) {
        send(.clipboardWatch, Data([on ? 1 : 0]))
    }

    // ---------- soubory (základ, UI přijde později) ----------

    public func listDir(_ path: String) {
        sendJSON(.listDir, PathRequestDTO(path: path))
    }

    // ---------- konec ----------

    public func disconnect() {
        receiveTask?.cancel()
        stream.close()
        closed.set(true)
        continuation.finish()
    }
}
