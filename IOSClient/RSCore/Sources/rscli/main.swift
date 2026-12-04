import Foundation
import RSCore
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// rscli – testovací klient protokolu RemoteScreen (macOS).
// Použití: rscli <host> --password <heslo> [--port 47800] [--fingerprint AB:CD:…]
//          [--seconds 5] [--frame /tmp/frame.png] [--discover]

var argv = Array(CommandLine.arguments.dropFirst())
var host = ""
var port: UInt16 = RSProtocolInfo.defaultPort
var password = ""
var fingerprint: String?
var seconds = 5
var framePath: String?
var discoverOnly = false
var delta = true

var i = 0
while i < argv.count {
    let a = argv[i]
    func next() -> String? { i + 1 < argv.count ? argv[i + 1] : nil }
    switch a {
    case "--port", "-p": if let v = next(), let n = UInt16(v) { port = n; i += 1 }
    case "--password", "-w": if let v = next() { password = v; i += 1 }
    case "--fingerprint": if let v = next() { fingerprint = v; i += 1 }
    case "--seconds", "-s": if let v = next(), let n = Int(v) { seconds = n; i += 1 }
    case "--frame": if let v = next() { framePath = v; i += 1 }
    case "--discover", "-d": discoverOnly = true
case "--selftest":
    // Deterministický test kompozice záplat: červené plátno 64×64 + modrá záplata 16×16 vlevo nahoře.
    func makeJpeg(_ rgb: [UInt8], _ w: Int, _ h: Int) -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: CGFloat(rgb[0]) / 255, green: CGFloat(rgb[1]) / 255, blue: CGFloat(rgb[2]) / 255, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let img = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
    func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> [Int] {
        var buf = [UInt8](repeating: 0, count: img.width * img.height * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let c = CGContext(data: &buf, width: img.width, height: img.height, bitsPerComponent: 8,
                          bytesPerRow: img.width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        // CGContext data: řádek 0 v paměti = horní řádek obrazu → y je přímo řádek
        return [Int(buf[(y * img.width + x) * 4]), Int(buf[(y * img.width + x) * 4 + 1]), Int(buf[(y * img.width + x) * 4 + 2])]
    }
    let red = makeJpeg([220, 20, 20], 64, 64)
    let blue = makeJpeg([20, 20, 230], 16, 16)
    let comp = FrameCompositor()
    precondition(comp.applyFullFrame(red))
    var px = pixel(comp.currentImage()!, 40, 40)
    precondition(px[0] > 180 && px[1] < 60, "full frame červená: \(px)")
    precondition(comp.applyPatch((width: 64, height: 64, reset: false, rects: [Bin.PatchRect(x: 0, y: 0, w: 16, h: 16, jpeg: blue)])))
    px = pixel(comp.currentImage()!, 8, 8)
    precondition(px[2] > 180 && px[0] < 60, "záplata vlevo nahoře: \(px)")
    px = pixel(comp.currentImage()!, 8, 56)
    precondition(px[0] > 180 && px[2] < 60, "pod záplatou zůstává červená: \(px)")
    print("SELFTEST: kompozice záplat OK (orientace i pozicování)")
    exit(0)
    case "--no-delta": delta = false
    default: if !a.hasPrefix("-") { host = a }
    }
    i += 1
}

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data("CHYBA: \(msg)\n".utf8))
    exit(1)
}

if discoverOnly {
    print("Vyhledávám servery ve síti…")
    let hosts = rsDiscover(timeout: 2.5)
    for h in hosts {
        print("  \(h.name) — \(h.ip):\(h.port) [\(h.platform ?? "?")] otisk \(h.fingerprint.prefix(23))…")
    }
    print("Nalezeno: \(hosts.count)")
    exit(hosts.isEmpty ? 1 : 0)
}

guard !host.isEmpty, !password.isEmpty else {
    fail("zadej host a --password (nebo --discover)")
}

let t0 = Date()
do {
    print("[1] Připojuji TLS na \(host):\(port)…")
    var params = ConnectParams(host: host, port: port, password: password, expectedFingerprint: fingerprint)
    params.clientName = "rscli-test"
    let session = try await rsConnect(params)
    let auth = session.auth
    print("[2] Přihlášen za \(params.clientName): host=\(auth.hostName ?? "?") os=\(auth.osVersion ?? "?") platform=\(auth.platform ?? "?")")
    print("    otisk serveru: \(session.peerFingerprint)")
    print("    domov: \(auth.homeDir ?? "?"), displeje: \((auth.displays ?? []).map { "\($0.index)+\($0.width)x\($0.height)" }.joined(separator: ", "))")

    // Ping/Pong
    var pings = 0
    var pongs = 0
    var lastLatency: Double = 0
    var sentAt = Date()

    let compositor = FrameCompositor()
    var frames = 0, patches = 0, cursors = 0, errors: [String] = []
    var firstFrameSize: (Int, Int)?

    // jediná konzumentská úloha čte stream (compositor není thread-safe)
    let consumer = Task.detached {
        for await msg in await session.messages {
            switch msg.type {
            case .frame:
                if compositor.applyFullFrame(msg.payload) { frames += 1; firstFrameSize = firstFrameSize ?? (compositor.width, compositor.height) }
                await session.frameAck()
            case .framePatch:
                if let p = Bin.readFramePatch([UInt8](msg.payload)), compositor.applyPatch(p) {
                    patches += 1
                    firstFrameSize = firstFrameSize ?? (p.width, p.height)
                }
                await session.frameAck()
            case .cursorShape:
                cursors += 1
            case .pong:
                pongs += 1
                lastLatency = Date().timeIntervalSince(sentAt) * 1000
            case .dirListing:
                if let l = try? msg.json(DirListingDTO.self) {
                    print("[4] Výpis \(l.path): ok=\(l.ok), položek \(l.entries.count) (\(l.entries.prefix(3).map(\.name).joined(separator: ", "))…)")
                }
            case .clipboardData:
                if let c = try? msg.json(ClipboardTextDTO.self) {
                    print("[6] Schránka serveru: \"\(c.text.prefix(60))\"")
                }
            case .actionResult:
                if let r = try? msg.json([ActionResultDTO].self) {
                    for a in r { print("[3b] ActionResult \(a.name): ok=\(a.ok) \(a.output.prefix(80))") }
                } else if let r = try? msg.json(ActionResultDTO.self) {
                    print("[3b] ActionResult \(r.name): ok=\(r.ok) \(r.output.prefix(80))")
                }
            case .error:
                if let e = try? msg.json(ErrorInfoDTO.self) { errors.append(e.message) }
            default:
                break
            }
        }
    }

    print("[3] Ping…")
    for _ in 0..<3 {
        sentAt = Date()
        pings += 1
        await session.ping()
        try await Task.sleep(for: .milliseconds(300))
    }
    try await Task.sleep(for: .milliseconds(300))
    print("    ping\(pings)/pong\(pongs), poslední RTT \(Int(lastLatency)) ms")

    // [3b] vstupní zprávy: myš, klávesy, text, akce – server je musí ACCEPTovat
    session.mouseButton(0, down: true, x: 0.5, y: 0.5)
    session.mouseButton(0, down: false, x: 0.5, y: 0.5)
    session.key(0x31, down: true); session.key(0x31, down: false)   // mezerník
    session.type("a")
    session.scroll(dy: 120)
    session.action("volume_get")
    try await Task.sleep(for: .milliseconds(600))

    await session.listDir("~")
    try await Task.sleep(for: .milliseconds(400))

    print("[5] Stream obrazu (\(seconds) s, delta)…")
    await session.streamStart(displayIndex: 0, fps: 24, quality: 75, maxWidth: 1280, delta: delta)
    // pohyb myši doprostřed (ověření, že server zprávy ACCEPTuje bez chyby)
    await session.mouseMove(x: 0.5, y: 0.5)
    try await Task.sleep(for: .seconds(TimeInterval(seconds)))
    await session.clipboardGet()
    try await Task.sleep(for: .milliseconds(400))
    await session.streamStop()
    await session.disconnect()
    try? await Task.sleep(for: .milliseconds(200))
    consumer.cancel()

    print("    snímky: \(frames) FullFrame, \(patches) Patch, kurzor \(cursors)×")
    if let (w, h) = firstFrameSize { print("    rozlišení obrazu: \(w)×\(h)") }
    if !errors.isEmpty {
        print("    chyby serveru: \(errors.joined(separator: " | "))")
    }

    if let path = framePath, let img = compositor.currentImage() {
        let url = URL(fileURLWithPath: path)
        if let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, img, nil)
            if CGImageDestinationFinalize(dest) { print("[7] Složený obraz uložen: \(path)") }
            else { print("[7] Uložení PNG selhalo") }
        }
    }

    // celkové verdikt
    var missing: [String] = []
    if pongs < 1 { missing.append("pong") }
    if frames + patches == 0 { missing.append("snímky") }
    print(missing.isEmpty
          ? "VÝSLEDEK: OK (\(Int(Date().timeIntervalSince(t0) * 1000)) ms celkem"
          : "VÝSLEDEK: ČÁSTEČNÝ — chybí: \(missing.joined(separator: ", ")) (server bez oprávnění k nahrávání obrazovky?)")
    exit(0)
} catch {
    fail("\(error)")
}
