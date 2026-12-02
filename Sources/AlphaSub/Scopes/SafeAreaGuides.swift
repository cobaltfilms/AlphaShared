import Foundation
import CoreGraphics

// MARK: - Safe-area and framing guides
//
// Pure geometry, so the numbers can be pinned to the standards they come from
// rather than eyeballed against a screenshot.
//
// The percentages here are SMPTE RP 218's, which is a television document —
// there is no cinema equivalent that gives different ones, and every mastering
// house uses these. They are fractions of the PICTURE, centred, so a guide on
// a Scope frame sits inside 2048x858 and not inside the 2048x1080 container:
// the black bars are not part of the image and putting a title "inside" them
// puts it off screen.

public struct SafeAreaGuides: Sendable, Equatable {

    public enum Guide: String, CaseIterable, Sendable, Codable, Identifiable {
        /// RP 218: 93% of width and height. Nothing essential outside it.
        case actionSafe
        /// RP 218: 90%. Titles and graphics.
        case titleSafe
        /// Where a DCP's subtitles are allowed to land. Narrower than title
        /// safe by convention rather than by standard — a subtitle that runs
        /// the full title-safe width is unreadable at the front of a room.
        case subtitleSafe
        /// The centre cross.
        case centre
        /// The frame edge itself, which is not always obvious over dark
        /// picture on a dark background.
        case frame

        public var id: String { rawValue }

        /// Inset as a fraction of the picture, per axis. Nil for the guides
        /// that are not rectangles.
        public var inset: Double? {
            switch self {
            case .actionSafe: return 0.93
            case .titleSafe: return 0.90
            case .subtitleSafe: return 0.80
            case .centre, .frame: return nil
            }
        }
    }

    public var enabled: Set<Guide>
    /// Show the alternative aspect a package could be cropped to, so a Full
    /// container can be checked against the Flat and Scope frames a cinema
    /// might actually mask to.
    public var maskAspect: Double?

    public init(enabled: Set<Guide> = [], maskAspect: Double? = nil) {
        self.enabled = enabled
        self.maskAspect = maskAspect
    }

    public static let off = SafeAreaGuides()
    public static let standard = SafeAreaGuides(enabled: [.actionSafe, .titleSafe, .centre])

    /// The rect for one guide inside `picture`, in the same coordinate space.
    public static func rect(for guide: Guide, in picture: CGRect) -> CGRect? {
        guard let inset = guide.inset else { return nil }
        let width = picture.width * inset
        let height = picture.height * inset
        return CGRect(x: picture.midX - width / 2,
                      y: picture.midY - height / 2,
                      width: width, height: height)
    }

    /// The largest rect of `ratio` that fits centred inside `picture` — the
    /// mask a projector would put on this frame.
    public static func maskRect(ratio: Double, in picture: CGRect) -> CGRect {
        guard ratio > 0, picture.width > 0, picture.height > 0 else { return picture }
        let current = picture.width / picture.height
        if ratio > current {
            // Wider than the frame: letterbox.
            let height = picture.width / ratio
            return CGRect(x: picture.minX, y: picture.midY - height / 2,
                          width: picture.width, height: height)
        }
        let width = picture.height * ratio
        return CGRect(x: picture.midX - width / 2, y: picture.minY,
                      width: width, height: picture.height)
    }
}
