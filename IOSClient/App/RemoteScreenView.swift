import SwiftUI
import UIKit
import RSCore

/// Zobrazení vzdálené obrazovky + ovládání.
struct RemoteScreenView: View {
    @ObservedObject var model: AppModel
    @StateObject private var engine: ScreenEngine

    init(model: AppModel, session: RemoteSession) {
        self.model = model
        _engine = StateObject(wrappedValue: ScreenEngine(session: session))
    }

    var body: some View {
        VStack(spacing: 0) {
            ScreenUIView(engine: engine)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
            if engine.showKeyboard {
                KeyboardBar(engine: engine)
                    .background(Color(white: 0.12))
            }
            Toolbar(engine: engine) { model.disconnect() }
                .background(Color(white: 0.08))
        }
        .ignoresSafeArea(.all, edges: .top)
        .overlay(alignment: .top) { StatusBar(engine: engine).padding(.top, 4) }
        .onAppear { engine.start() }
        .alert("Odpojeno", isPresented: Binding(
            get: { engine.droppedReason != nil },
            set: { if !$0 { engine.droppedReason = nil; model.disconnect() } })) {
            Button("OK") { engine.droppedReason = nil; model.disconnect() }
        } message: {
            Text(engine.droppedReason ?? "")
        }
    }
}

final class DateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date.distantPast
    func set(_ v: Date) { lock.lock(); value = v; lock.unlock() }
    func get() -> Date { lock.lock(); defer { lock.unlock() }; return value }
}

/// Pohyb se streamem a stav – poza hlavní vlákno kvůli výkonu.
@MainActor
final class ScreenEngine: ObservableObject {
    let session: RemoteSession
    @Published var frame: CGImage?
    @Published var fpsValue = 0
    @Published var latencyMs: Int?
    @Published var showKeyboard = false
    @Published var droppedReason: String?
    @Published var toast: String?
    // volby
    @Published var directTouch = true       // přímé ukazování prstem vs. trackpad
    @Published var dragMode = false         // jednopalcové tažení = táhni s drženým levým tlačítkem
    @Published var showCursor = true
    @Published var clipboardAuto = false {
        didSet {
            let on = clipboardAuto
            Task { [weak self] in
                guard let s = self?.session else { return }
                await s.clipboardWatch(on)
            }
        }
    }
    @Published var quality = 70 { didSet { scheduleStreamChange() } }
    @Published var fps = 24 { didSet { scheduleStreamChange() } }
    @Published var maxWidthMode = 1 { didSet { scheduleStreamChange() } } // 0=960,1=1280,2=1920,3=plné
    @Published var displayIndex = 0 { didSet { scheduleStreamChange() } }
    var displays: [DisplayInfoDTO] = []

    // kurzor pro překreslení (pozice 0…1 nad obrazem)
    var cursorPos = CGPoint(x: 0.5, y: 0.5)
    var cursorPNG: Data?

    private var consumeTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    private let pingSentAt = DateBox()
    private var lastClipboard: String?
    private var started = false
    private var streamGeneration = 0

    init(session: RemoteSession) {
        self.session = session
        self.displays = session.auth.displays ?? []
    }

    var maxWidthPx: Int {
        switch maxWidthMode {
        case 0: return 960
        case 1: return 1280
        case 2: return 1920
        default: return 0
        }
    }

    func start() {
        guard !started else { return }
        started = true
        startConsume()
        startPing()
        scheduleStreamChange()
    }

    func stopStreaming() {
        consumeTask?.cancel(); pingTask?.cancel(); streamTask?.cancel()
        consumeTask = nil; pingTask = nil; streamTask = nil
    }

    /// Nový StreamStart (server nahradí běžící stream). Mírná debounce,
    /// aby změna tří voleb najednou neposílala tři příkazy.
    private func scheduleStreamChange() {
        guard started else { return }
        streamGeneration += 1
        let gen = streamGeneration
        streamTask?.cancel()
        streamTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, gen == self.streamGeneration else { return }
            await self.session.streamStart(displayIndex: self.displayIndex, fps: self.fps,
                                           quality: self.quality, maxWidth: self.maxWidthPx, delta: true)
        }
    }

    // ---------- příjem zpráv ----------

    private func startConsume() {
        let session = self.session
        let messages = session.messages
        consumeTask = Task.detached(priority: .userInitiated) { [weak self] in
            let compositor = FrameCompositor()
            var frameCount = 0
            var secondWindow = Date()
            for await msg in messages {
                if Task.isCancelled { break }
                switch msg.type {
                case .frame:
                    if compositor.applyFullFrame(msg.payload) { frameCount += 1 }
                    session.frameAck()
                    await self?.showFrame(compositor.currentImage())
                case .framePatch:
                    if let p = Bin.readFramePatch([UInt8](msg.payload)), compositor.applyPatch(p) { frameCount += 1 }
                    session.frameAck()
                    await self?.showFrame(compositor.currentImage())
                case .cursorShape:
                    if let shape = Bin.readCursorShape([UInt8](msg.payload)) {
                        await self?.showCursor(png: shape.png)
                    }
                case .pong:
                    if let self {
                        let ms = Int(Date().timeIntervalSince(self.pingSentAt.get()) * 1000)
                        await self.setLatency(max(0, ms))
                    }
                case .clipboardData:
                    if let c = try? msg.json(ClipboardTextDTO.self) {
                        await self?.clipboardFromServer(c.text)
                    }
                case .actionResult:
                    if let r = try? msg.json(ActionResultDTO.self) {
                        await self?.showToast((r.ok ? "✓ " : "✗ ") + r.output)
                    }
                case .error:
                    if let e = try? msg.json(ErrorInfoDTO.self) {
                        await self?.showToast(e.message)
                    }
                default:
                    break
                }
                if Date() >= secondWindow {
                    await self?.setFps(frameCount)
                    frameCount = 0
                    secondWindow = Date().addingTimeInterval(1)
                }
            }
            if !Task.isCancelled {
                await self?.markDropped("Spojení se serverem bylo ukončeno.")
            }
        }
    }

    private func showFrame(_ image: CGImage?) {
        guard let image else { return }
        frame = image
        objectWillChange.send()
    }

    private func showCursor(png: Data) { cursorPNG = png }
    private func setLatency(_ ms: Int) { latencyMs = ms }
    private func setFps(_ n: Int) { fpsValue = n }
    private func markDropped(_ why: String) { droppedReason = why }

    func showToast(_ text: String) {
        toast = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            if self?.toast == text { self?.toast = nil }
        }
    }

    private func clipboardFromServer(_ text: String) {
        guard !text.isEmpty, lastClipboard != text else { return }
        lastClipboard = text
        if UIPasteboard.general.string != text {
            UIPasteboard.general.string = text
        }
    }

    // ---------- odesílání ----------

    private func startPing() {
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.pingSentAt.set(Date())
                await self.session.ping()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func sendClipboardFromPhone() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            showToast("Schránka iPhone je prázdná.")
            return
        }
        lastClipboard = text
        Task { [weak self] in
            guard let self else { return }
            await self.session.clipboardSet(text)
            self.showToast("Odesláno na Mac")
        }
    }

    func pullClipboardFromMac() {
        Task { [weak self] in await self?.session.clipboardGet() }
    }

    func action(_ name: String, arg: String? = nil) {
        Task { [weak self] in await self?.session.action(name, arg: arg) }
    }

}
