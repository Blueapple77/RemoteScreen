import Foundation

/// Typy zpráv – odpovídá `RemoteScreen.Shared.MsgType`.
/// Formát rámce: [1 B typ][4 B délka LE][payload].
public enum MsgType: UInt8, Sendable {
    // autentizace
    case authChallenge = 1
    case authResponse = 2
    case authResult = 3

    // obraz
    case streamStart = 10
    case streamStop = 11
    case frame = 12
    case frameAck = 13

    // vstup
    case mouseMove = 20
    case mouseButton = 21
    case mouseScroll = 22
    case key = 23
    case text = 24
    case releaseAll = 25

    // příkazy
    case exec = 30
    case execOutput = 31
    case execExit = 32
    case execKill = 33

    // soubory
    case listDir = 40
    case dirListing = 41
    case download = 42
    case fileStart = 43
    case fileChunk = 44
    case fileEnd = 45
    case uploadStart = 46
    case uploadChunk = 47
    case uploadEnd = 48
    case fileOpResult = 49
    case delete = 50
    case makeDir = 51
    case dropTargetGet = 52
    case dropTargetInfo = 53
    case dragQuery = 54
    case dragFiles = 55
    case cursorShape = 56
    case framePatch = 57
    case thumbGet = 58
    case thumb = 59

    // systém
    case action = 60
    case actionResult = 61
    case clipboardGet = 62
    case clipboardData = 63
    case clipboardSet = 64
    case clipboardWatch = 65

    case ping = 70
    case pong = 71
    case error = 99
}

public struct Message: Sendable {
    public let type: MsgType
    public let payload: Data
    public init(_ type: MsgType, _ payload: Data = Data()) {
        self.type = type
        self.payload = payload
    }

    public func json<T: Decodable>(_ type: T.Type) throws -> T {
        try RSJson.decoder.decode(type, from: payload)
    }
}

public enum RSJson {
    /// Shodné s `JsonSerializerDefaults.Web` (camelCase, case-insensitive).
    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let s = try c.decode(String.self)
            if let date = RSJson.isoNoFrac.date(from: s) { return date }
            // .NET může poslat víc než 3 desetinná místa („…:00.1234567+01:00“) → zkrátit na 3
            if let r = s.range(of: #"\.\d+"#, options: .regularExpression) {
                let digits = s[r].dropFirst().prefix(3)
                let s2 = s.replacingCharacters(in: r, with: digits.isEmpty ? "" : "." + digits)
                if let date = RSJson.isoFrac.date(from: s2) ?? RSJson.isoNoFrac.date(from: s2) { return date }
            }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Nepodařilo se načíst datum: \(s)")
        }
        return d
    }()

    public static let encoder = JSONEncoder()

    static let isoNoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

public enum RSProtocolInfo {
    public static let version = 4
    public static let defaultPort: UInt16 = 47800
    public static let discoveryPort: UInt16 = 47801
    public static let discoveryRequest = "REMOTESCREEN_DISCOVER_V1"
    public static let maxPayload = 64 * 1024 * 1024
    public static let fileChunkSize = 256 * 1024
}

/// Binární kódování často posílaných zpráv – odpovídá `RemoteScreen.Shared.Bin`.
public enum Bin {
    static func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
    static func le32(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)] }

    static func readU16(_ b: [UInt8], _ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
    static func readI16(_ b: [UInt8], _ o: Int) -> Int16 { Int16(truncatingIfNeeded: readU16(b, o)) }
    static func readI32(_ b: [UInt8], _ o: Int) -> Int {
        Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24
    }
    static func readF32(_ b: [UInt8], _ o: Int) -> Float {
        Float(bitPattern: UInt32(truncatingIfNeeded: readI32(b, o)))
    }
    static func f32(_ v: Float) -> [UInt8] {
        let u = v.bitPattern
        return [UInt8(u & 0xFF), UInt8((u >> 8) & 0xFF), UInt8((u >> 16) & 0xFF), UInt8((u >> 24) & 0xFF)]
    }

    // --- vstup ---

    public static func mouseMove(x: Float, y: Float) -> Data {
        Data(f32(x) + f32(y))
    }

    public static func readMouseMove(_ b: [UInt8]) -> (x: Float, y: Float)? {
        guard b.count >= 8 else { return nil }
        return (readF32(b, 0), readF32(b, 4))
    }

    /// button: 0 = levé, 1 = pravé, 2 = prostřední
    public static func mouseButton(_ button: UInt8, down: Bool, clicks: UInt8, x: Float, y: Float) -> Data {
        Data([button, down ? 1 : 0, clicks] + f32(x) + f32(y))
    }

    /// Delta ve stylu Windows (120 = jeden zub kolečka).
    public static func scroll(dy: Int16, dx: Int16) -> Data {
        Data([UInt8(truncatingIfNeeded: dy), UInt8(truncatingIfNeeded: dy >> 8),
              UInt8(truncatingIfNeeded: dx), UInt8(truncatingIfNeeded: dx >> 8)])
    }

    /// macKeyCode = macOS virtual key code (kVK_*)
    public static func key(_ macKeyCode: UInt16, down: Bool) -> Data {
        Data(le16(Int(macKeyCode)) + [down ? 1 : 0])
    }

    public static func text(_ s: String) -> Data { Data(s.utf8) }

    // --- záplaty obrazu ---

    public struct PatchRect: Sendable {
        public let x: Int, y: Int, w: Int, h: Int
        public let jpeg: Data
        public init(x: Int, y: Int, w: Int, h: Int, jpeg: Data) {
            self.x = x; self.y = y; self.w = w; self.h = h; self.jpeg = jpeg
        }
    }

    public static func readFramePatch(_ b: [UInt8]) -> (width: Int, height: Int, reset: Bool, rects: [PatchRect])? {
        guard b.count >= 7 else { return nil }
        let w = readU16(b, 0), h = readU16(b, 2)
        let reset = (b[4] & 1) != 0
        let count = readU16(b, 5)
        var rects: [PatchRect] = []
        rects.reserveCapacity(count)
        var o = 7
        for _ in 0..<count where o + 12 <= b.count {
            let x = readU16(b, o), y = readU16(b, o + 2)
            let rw = readU16(b, o + 4), rh = readU16(b, o + 6)
            let len = readI32(b, o + 8)
            guard len >= 0, o + 12 + len <= b.count else { break }
            rects.append(PatchRect(x: x, y: y, w: rw, h: rh, jpeg: Data(b[(o + 12)..<(o + 12 + len)])))
            o += 12 + len
        }
        return (w, h, reset, rects)
    }

    /// Tvar kurzoru: hotspot a velikost v bodech + PNG.
    public static func readCursorShape(_ b: [UInt8]) -> (hotX: Float, hotY: Float, widthPt: Float, heightPt: Float, png: Data)? {
        guard b.count >= 16 else { return nil }
        return (readF32(b, 0), readF32(b, 4), readF32(b, 8), readF32(b, 12), Data(b[16...]))
    }

    // --- soubory ---

    public static func fileChunk(transferId: Int, data: Data) -> Data {
        Data(le32(transferId)) + data
    }
}
