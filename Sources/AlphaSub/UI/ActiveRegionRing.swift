import SwiftUI
import AppKit

// MARK: - Which part of the window has the keyboard
//
// Both apps are several panes that all answer to the keyboard, and which one
// answers depends on what was last clicked. Space plays or types a space; the
// arrow keys step a frame, move a table selection or move a caret; Delete
// removes a cue or a character. The key is the same, the effect is not, and
// nothing on screen said where the keystroke was going.
//
// So the region holding the keyboard is outlined in the accent colour. It is
// the same idea as the focus ring macOS draws around a single control, at the
// altitude a subtitling window actually needs it: the pane, not the button.
//
// Deliberately explicit rather than inferred. A probe view that tried to work
// out "is the first responder somewhere inside me" has to guess at how SwiftUI
// nests its backing views, and guesses wrong as soon as a pane is restructured.
// An AppKit view already knows the answer — `becomeFirstResponder` and
// `resignFirstResponder` are exactly that question — so it reports it, and the
// ring only draws what it was told.

public extension View {
    /// Outlines this region while it holds the keyboard.
    ///
    /// `cornerRadius` should match whatever the pane already draws, so the
    /// ring reads as the pane lighting up rather than as a box around it.
    func activeRegionRing(_ isActive: Bool, cornerRadius: CGFloat = 6) -> some View {
        modifier(ActiveRegionRing(isActive: isActive, cornerRadius: cornerRadius))
    }
}

public struct ActiveRegionRing: ViewModifier {
    public let isActive: Bool
    public var cornerRadius: CGFloat = 6

    public init(isActive: Bool, cornerRadius: CGFloat = 6) {
        self.isActive = isActive
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    // Inset by the line width so the stroke sits inside the
                    // pane. Drawn centred it would be clipped to half its
                    // weight by whatever contains the pane, and read as a
                    // one-pixel tint on one edge.
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .opacity(isActive ? 0.9 : 0)
                    .allowsHitTesting(false)
                    .animation(.easeOut(duration: 0.12), value: isActive)
            }
    }
}

/// An AppKit view that tells SwiftUI when it takes and loses the keyboard.
///
/// Adopted by the NSView-backed panes — the timeline, the cue table, the text
/// editor — none of which can use `@FocusState`, because that only sees
/// SwiftUI's own focus system.
public protocol ActiveRegionReporting: NSResponder {
    /// Called with true when this view becomes first responder, false when it
    /// resigns. Set by the SwiftUI wrapper.
    var onActiveRegionChange: ((Bool) -> Void)? { get set }
}
