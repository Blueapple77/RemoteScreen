import Foundation

// DTO zprávy – odpovídá `RemoteScreen.Shared` (JSON records, camelCase).

public struct AuthChallengeDTO: Decodable, Sendable {
    public let version: Int
    public let salt: String
    public let nonce: String
    public let iterations: Int
    public let serverName: String
}

public struct AuthResponseDTO: Encodable, Sendable {
    public let proof: String
    public let clientName: String
    public init(proof: String, clientName: String) {
        self.proof = proof
        self.clientName = clientName
    }
}

public struct DisplayInfoDTO: Decodable, Sendable, Equatable {
    public let index: Int
    public let id: UInt32
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let isMain: Bool
}

public struct AuthResultDTO: Decodable, Sendable {
    public let ok: Bool
    public let message: String
    public let hostName: String?
    public let osVersion: String?
    public let homeDir: String?
    public let displays: [DisplayInfoDTO]?
    public let macAddresses: [String]?
    public let platform: String?
}

public struct StreamStartDTO: Encodable, Sendable {
    public let displayIndex: Int
    public let fps: Int
    public let quality: Int
    public let maxWidth: Int
    public let delta: Bool
    public init(displayIndex: Int, fps: Int, quality: Int, maxWidth: Int, delta: Bool) {
        self.displayIndex = displayIndex
        self.fps = fps
        self.quality = quality
        self.maxWidth = maxWidth
        self.delta = delta
    }
}

public struct ActionRequestDTO: Encodable, Sendable {
    public let name: String
    public let arg: String?
    public init(name: String, arg: String? = nil) {
        self.name = name
        self.arg = arg
    }
}

public struct ActionResultDTO: Decodable, Sendable {
    public let name: String
    public let ok: Bool
    public let output: String
}

public struct ClipboardTextDTO: Codable, Sendable {
    public let text: String
    public let auto: Bool
    public init(text: String, auto: Bool = false) {
        self.text = text
        self.auto = auto
    }
}

public struct ErrorInfoDTO: Decodable, Sendable {
    public let message: String
}

// --- soubory (připraveno pro pozdější rozšíření klienta) ---

public struct PathRequestDTO: Encodable, Sendable {
    public let path: String
    public init(path: String) { self.path = path }
}

public struct DirEntryDTO: Decodable, Sendable {
    public let name: String
    public let isDir: Bool
    public let size: Int64
    public let modified: Date
}

public struct DirListingDTO: Decodable, Sendable {
    public let path: String
    public let ok: Bool
    public let error: String?
    public let entries: [DirEntryDTO]
}

public struct DiscoveryReplyDTO: Decodable, Sendable {
    public let name: String
    public let port: Int
    public let fingerprint: String
    public let macAddresses: [String]?
    public let platform: String?
}
