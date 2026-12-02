import Foundation

public enum DCPStandard: String, Codable, Sendable {
    case interop
    case smpte

    public var displayName: String {
        switch self {
        case .interop: return "InterOp"
        case .smpte: return "SMPTE"
        }
    }
}
