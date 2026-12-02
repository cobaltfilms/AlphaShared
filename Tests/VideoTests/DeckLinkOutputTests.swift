import XCTest
import CoreMedia
@testable import AlphaSubVideo

/// Verifies the no-hardware/no-SDK fallback: on a machine without Desktop Video
/// (and in the stub build), enumeration is empty and output ops fail safely
/// rather than crashing.
final class DeckLinkOutputTests: XCTestCase {

    func testEnumerationDoesNotCrash() {
        // Either real (with devices) or stub (empty) — must not throw/crash.
        _ = DeckLinkOutput.isRuntimeAvailable
        _ = DeckLinkOutput.availableDevices()
    }

    func testEnableOutputWithoutOpenDeviceFails() {
        let out = DeckLinkOutput()
        if case .success = out.enableOutput(modeID: 0, pixelFormat: .yuv8,
                                            colorSpace: .rec709BT1886, audioChannels: 2) {
            XCTFail("enableOutput must fail when no device is open")
        }
    }

    func testAvailableModesForUnknownDeviceIsEmpty() {
        let out = DeckLinkOutput()
        XCTAssertTrue(out.availableModes(deviceID: "does-not-exist").isEmpty)
    }

    func testOpenUnknownDeviceFails() {
        let out = DeckLinkOutput()
        XCTAssertFalse(out.open(deviceID: "does-not-exist"))
    }

    func testFrameAndAudioOpsAreSafeNoOpsWhenClosed() {
        let out = DeckLinkOutput()
        out.stopScheduledPlayback()
        XCTAssertEqual(out.bufferedVideoFrameCount, 0)
        XCTAssertEqual(out.bufferedAudioFrameCount, 0)
        var sample: Float = 0
        out.scheduleAudio(&sample, frameCount: 0, at: .zero)
        out.close()
    }

    func testColorSpaceRawValuesMatchBridge() {
        // Raw values must stay 1:1 with the ObjC ASDeckLinkColorSpace enum
        // (rec709BT1886 = 0, p3d65 = 1) — enableOutput maps by rawValue.
        XCTAssertEqual(DeckLinkColorSpace.rec709BT1886.rawValue, 0)
        XCTAssertEqual(DeckLinkColorSpace.p3d65.rawValue, 1)
        XCTAssertEqual(DeckLinkColorSpace.allCases.count, 2)
    }
}
