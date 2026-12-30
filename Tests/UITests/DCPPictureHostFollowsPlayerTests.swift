import XCTest
import AppKit
import AVFoundation
import AlphaSubDCPPlayback
@testable import AlphaSubUI

/// The picture host shows one layer of the player it was given. SwiftUI keeps
/// the view when only that player changes — a reel deleted, another CPL,
/// another project — and a host that went on showing the layer it was made
/// with showed a player nothing drives any more: the cut on screen stayed the
/// one before the edit. AlphaDCP worked around it with `.id(…)` on the view;
/// the host follows its player itself.
@MainActor
final class DCPPictureHostFollowsPlayerTests: XCTestCase {

    /// A decoder's stand-in: black frames, no file.
    private struct BlackProvider: DCPPlanarPictureProvider {
        let frameCount: Int
        func planarFrame(at index: Int) async throws -> DCPPlanarFrame {
            let samples = [UInt16](repeating: 0, count: 64 * 32 * 3)
            return DCPPlanarFrame(width: 64, height: 32, precision: 12,
                                  planarData: samples.withUnsafeBytes { Data($0) })
        }
    }

    private func player(frames: Int) throws -> DCPPlayer {
        let source = try DCPFrameSource(segments: [.init(provider: BlackProvider(frameCount: frames))])
        return DCPPlayer(source: source, fps: 24)
    }

    func testTheViewTakesALayerOfTheNewPlayer() throws {
        let first = try player(frames: 48)
        let second = try player(frames: 24)
        let view = DCPPictureNSView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        let coordinator = DCPPictureHostView.Coordinator()

        coordinator.show(first, in: view, background: .black)
        let firstLayer = try XCTUnwrap(view.hostedLayerForTesting)
        XCTAssertTrue(coordinator.player === first)
        XCTAssertTrue(firstLayer.superlayer === view.layer)
        XCTAssertNotNil(view.onBackingSizeChange)

        // The same player again — every SwiftUI update — changes nothing.
        coordinator.show(first, in: view, background: .black)
        XCTAssertTrue(view.hostedLayerForTesting === firstLayer)
        XCTAssertEqual(view.layer?.sublayers?.count, 1)

        // Another player: its layer takes the place of the old one.
        coordinator.show(second, in: view, background: .black)
        let secondLayer = try XCTUnwrap(view.hostedLayerForTesting)
        XCTAssertFalse(secondLayer === firstLayer)
        XCTAssertTrue(coordinator.player === second)
        XCTAssertNil(firstLayer.superlayer, "the old player's layer is off the screen")
        XCTAssertTrue(secondLayer.superlayer === view.layer)
        XCTAssertEqual(view.layer?.sublayers?.count, 1, "one layer, never two stacked")
        XCTAssertEqual(secondLayer.frame, view.bounds)
    }

    func testDetachingLeavesNothingBehind() throws {
        let shown = try player(frames: 24)
        let view = DCPPictureNSView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        let coordinator = DCPPictureHostView.Coordinator()
        coordinator.show(shown, in: view, background: .black)
        let layer = try XCTUnwrap(view.hostedLayerForTesting)

        coordinator.detach(from: view)
        XCTAssertNil(view.hostedLayerForTesting)
        XCTAssertNil(layer.superlayer)
        XCTAssertNil(coordinator.player)
        XCTAssertNil(view.onBackingSizeChange)

        // And it can be shown again afterwards.
        coordinator.show(shown, in: view, background: .black)
        XCTAssertNotNil(view.hostedLayerForTesting)
        coordinator.detach(from: view)
    }

    /// A layer that has just been hosted has been told nothing about the
    /// viewer, so a view already on a screen says its size again — even when
    /// the size is the one it told the layer before.
    func testAViewInAWindowReportsItsSizeEachTimeItTakesALayer() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        let view = DCPPictureNSView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        window.contentView = view
        var reported: [CGSize] = []
        view.onBackingSizeChange = { reported.append($0) }

        let first = AVSampleBufferDisplayLayer()
        view.host(layer: first)
        XCTAssertEqual(reported, [view.convertToBacking(view.bounds).size])

        view.unhost(first)
        XCTAssertNil(view.onBackingSizeChange, "the old layer's callback goes with it")
        view.onBackingSizeChange = { reported.append($0) }
        view.host(layer: AVSampleBufferDisplayLayer())
        XCTAssertEqual(reported.count, 2)
    }
}
