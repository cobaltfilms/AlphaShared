import SwiftUI

// MARK: - No glass capsule behind the window's toolbar items
//
// From macOS 26 the system draws one shared "glass" background behind
// toolbar items that sit together: a capsule around the buttons at the top
// right of a window. Both apps use their own flat button look, and the
// capsule boxes it in a second, lighter shape. `sharedBackgroundVisibility
// (.hidden)` is the system's switch for it.

/// Declares a window's toolbar without the shared glass capsule macOS 26 draws
/// behind items that sit together. On earlier systems it declares the toolbar
/// as it is: macOS 14 and 15 draw no such background.
///
/// ```swift
/// content.modifier(ToolbarWithoutSharedBackground {
///     ToolbarItemGroup(placement: .primaryAction) { exportButton }
/// })
/// ```
///
/// It takes the toolbar's items, as `.toolbar { … }` does, and applies
/// `sharedBackgroundVisibility(.hidden)` to all of them.
///
/// Two guards are needed, and neither replaces the other:
///
/// - `#if compiler(>=6.2)` is for the compiler. `sharedBackgroundVisibility`
///   exists only in the macOS 26 SDK (Swift 6.2). `#available` is a runtime
///   check and does not stop an older SDK from rejecting the unknown name, so
///   with an older toolchain the call is compiled out and the toolbar is
///   declared as it is.
/// - `#available(macOS 26.0, *)` is for the system. The SDK knows the API, but
///   the app still runs from macOS 14 where it does not exist.
///
/// It is a view modifier, not an `if #available` inside a toolbar builder: the
/// builder's limited-availability support starts at macOS 14.5 and its
/// fallback is documented to crash earlier, while a view builder has no such
/// limit. The package supports macOS 14.0.
public struct ToolbarWithoutSharedBackground<Items: ToolbarContent>: ViewModifier {
    private let items: () -> Items

    public init(@ToolbarContentBuilder _ items: @escaping () -> Items) {
        self.items = items
    }

    public func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.toolbar { items().sharedBackgroundVisibility(.hidden) }
        } else {
            content.toolbar { items() }
        }
        #else
        content.toolbar { items() }
        #endif
    }
}
