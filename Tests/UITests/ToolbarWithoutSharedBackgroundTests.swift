import XCTest
import SwiftUI
import AppKit
@testable import AlphaSubUI

/// The modifier only declares a toolbar; the glass capsule itself is drawn by
/// the window system, which a test cannot see. What a test can hold is that the
/// modifier compiles against this SDK, accepts the toolbar shapes the apps
/// write (single items, groups, several of each), and leaves the view it is
/// applied to exactly as it was — on a system without the API (macOS 14, 15)
/// that is all it does.
@MainActor
final class ToolbarWithoutSharedBackgroundTests: XCTestCase {

    private func size(of content: some View) -> CGSize {
        let host = NSHostingView(rootView: content)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    func testTheViewItIsAppliedToKeepsItsSize() {
        let plain = size(of: Color.clear.frame(width: 120, height: 48))
        let wrapped = size(of: Color.clear.frame(width: 120, height: 48)
            .modifier(ToolbarWithoutSharedBackground {
                ToolbarItem(placement: .primaryAction) { Text("Export") }
            }))
        XCTAssertEqual(plain, CGSize(width: 120, height: 48))
        XCTAssertEqual(wrapped, plain, "declaring the toolbar must not change the content")
    }

    func testItAcceptsItemsGroupsAndSeveralOfEach() {
        // The shapes the apps' main windows declare. A compile-time check as
        // much as a run-time one: the builder must take them without the
        // caller wrapping anything.
        let content = Color.clear.frame(width: 80, height: 30)
            .modifier(ToolbarWithoutSharedBackground {
                ToolbarItem(placement: .status) { Text("Status") }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Load") {}
                    Button("Import") {}
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Export") {}
                }
            })
        XCTAssertEqual(size(of: content), CGSize(width: 80, height: 30))
    }

    func testTheToolbarItemsAreAskedForWhenTheViewIsLaidOut() {
        // The modifier keeps the closure rather than the built items, so the
        // toolbar is declared from the state of the moment.
        var builds = 0
        let content = Color.clear.frame(width: 10, height: 10)
            .modifier(ToolbarWithoutSharedBackground { () -> ToolbarItem<Void, Text> in
                builds += 1
                return ToolbarItem(placement: .primaryAction) { Text("x") }
            })
        _ = size(of: content)
        XCTAssertGreaterThan(builds, 0, "the closure is called, not dropped")
    }
}
