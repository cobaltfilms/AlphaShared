import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead

/// Pure mutation tests for ReelEditor (no UI, no AppKit). These cover the
/// tricky split/merge/move/remove/assign logic that the reel editor sheet
/// drives. The probe-to-assetRef path is covered by MXFProbeTests.
final class ReelEditorTests: XCTestCase {

    private func sampleComposition(reelCount: Int = 2,
                                   durationPerReel: Int = 100) -> DCPComposition {
        var composition = DCPComposition(
            standard: .smpte, title: "Test", contentKind: "feature",
            editRateNum: 24, editRateDen: 1)
        for i in 0..<reelCount {
            var reel = DCPReel(uuid: UUID(uuidString: "00000000-0000-0000-0000-\(String(format: "%012d", i))")!)
            // Each reel has a picture + sound; subtitles only on odd reels.
            reel.picture = DCPAssetRef(
                uuid: UUID(), kind: .picture,
                editRateNum: 24, editRateDen: 1,
                intrinsicDuration: durationPerReel, entryPoint: 0,
                duration: durationPerReel)
            reel.sound = DCPAssetRef(
                uuid: UUID(), kind: .sound,
                editRateNum: 24, editRateDen: 1,
                intrinsicDuration: durationPerReel, entryPoint: 0,
                duration: durationPerReel)
            if i % 2 == 1 {
                reel.subtitle = DCPAssetRef(
                    uuid: UUID(), kind: .subtitle,
                    editRateNum: 24, editRateDen: 1,
                    intrinsicDuration: durationPerReel, entryPoint: 0,
                    duration: durationPerReel, language: "fr")
            }
            composition.reels.append(reel)
        }
        return composition
    }

    // MARK: Add

    func testAddEmptyReel() {
        var comp = sampleComposition(reelCount: 1)
        let before = comp.reels.count
        ReelEditor.addEmptyReel(&comp)
        XCTAssertEqual(comp.reels.count, before + 1)
        XCTAssertNil(comp.reels.last?.picture)
        XCTAssertNil(comp.reels.last?.sound)
        XCTAssertNil(comp.reels.last?.subtitle)
    }

    func testAddReelFromProbeSeedsCompositionEditRateWhenFirst() throws {
        var comp = DCPComposition(standard: .interop, title: "Scratch",
                                  editRateNum: 24, editRateDen: 1)
        // Force a non-default rate to confirm it gets seeded.
        comp.editRateNum = 1
        comp.editRateDen = 1
        let probe = MXFProbe.Result(
            kind: .picture, standard: .smpte,
            editRateNum: 24000, editRateDen: 1001,
            durationEditUnits: 172800,
            assetUUID: UUID(), isEncrypted: false, keyID: nil,
            language: nil, isStereoscopic: false,
            essenceTypeLabel: "JPEG 2000 pictures", rawOutput: "")
        let idx = ReelEditor.addReel(&comp, from: probe, filePath: "/pic.mxf")
        XCTAssertEqual(idx, 0)
        XCTAssertEqual(comp.reels.count, 1)
        XCTAssertEqual(comp.reels[0].picture?.duration, 172800)
        XCTAssertEqual(comp.reels[0].picture?.filePath, "/pic.mxf")
        // First reel seeds the composition edit rate.
        XCTAssertEqual(comp.editRateNum, 24000)
        XCTAssertEqual(comp.editRateDen, 1001)
    }

    func testAddReelFromProbeDoesNotOverrideExistingEditRate() {
        var comp = sampleComposition(reelCount: 1)
        let originalNum = comp.editRateNum
        let originalDen = comp.editRateDen
        let probe = MXFProbe.Result(
            kind: .sound, standard: .smpte,
            editRateNum: 25, editRateDen: 1,
            durationEditUnits: 100,
            assetUUID: UUID(), isEncrypted: false, keyID: nil,
            language: nil, isStereoscopic: false,
            essenceTypeLabel: "PCM audio", rawOutput: "")
        ReelEditor.addReel(&comp, from: probe, filePath: "/audio.mxf")
        // Composition already had reels — edit rate untouched.
        XCTAssertEqual(comp.editRateNum, originalNum)
        XCTAssertEqual(comp.editRateDen, originalDen)
    }

    // MARK: Remove

    func testRemoveReel() {
        var comp = sampleComposition(reelCount: 3)
        let firstUUID = comp.reels[0].uuid
        ReelEditor.removeReel(&comp, at: 0)
        XCTAssertEqual(comp.reels.count, 2)
        XCTAssertNotEqual(comp.reels[0].uuid, firstUUID)
    }

    func testRemoveReelOutOfBoundsIsNoOp() {
        var comp = sampleComposition(reelCount: 1)
        ReelEditor.removeReel(&comp, at: 5)
        XCTAssertEqual(comp.reels.count, 1)
    }

    // MARK: Move

    func testMoveReelUp() {
        var comp = sampleComposition(reelCount: 3)
        let uuids = comp.reels.map(\.uuid)
        ReelEditor.moveReel(&comp, at: 1, by: -1)
        XCTAssertEqual(comp.reels.map(\.uuid), [uuids[1], uuids[0], uuids[2]])
    }

    func testMoveReelDown() {
        var comp = sampleComposition(reelCount: 3)
        let uuids = comp.reels.map(\.uuid)
        ReelEditor.moveReel(&comp, at: 0, by: 1)
        XCTAssertEqual(comp.reels.map(\.uuid), [uuids[1], uuids[0], uuids[2]])
    }

    func testMoveReelAtBoundaryIsNoOp() {
        var comp = sampleComposition(reelCount: 2)
        let uuids = comp.reels.map(\.uuid)
        ReelEditor.moveReel(&comp, at: 0, by: -1)  // can't go above 0
        ReelEditor.moveReel(&comp, at: 1, by: 1)   // can't go past last
        XCTAssertEqual(comp.reels.map(\.uuid), uuids)
    }

    // MARK: Split

    func testSplitReelHalvesDurationAndKeepsAssetUUIDs() {
        var comp = sampleComposition(reelCount: 1, durationPerReel: 100)
        let originalUUID = comp.reels[0].uuid
        let pictureUUID = comp.reels[0].picture?.uuid
        ReelEditor.splitReel(&comp, at: 0)
        XCTAssertEqual(comp.reels.count, 2)
        XCTAssertEqual(comp.reels[0].uuid, originalUUID)
        XCTAssertNotEqual(comp.reels[1].uuid, originalUUID)
        // First half: 50 eu, entryPoint 0.
        XCTAssertEqual(comp.reels[0].picture?.duration, 50)
        XCTAssertEqual(comp.reels[0].picture?.entryPoint, 0)
        XCTAssertEqual(comp.reels[0].sound?.duration, 50)
        // Second half: 50 eu, entryPoint 50.
        XCTAssertEqual(comp.reels[1].picture?.duration, 50)
        XCTAssertEqual(comp.reels[1].picture?.entryPoint, 50)
        // Same physical asset (UUID preserved).
        XCTAssertEqual(comp.reels[1].picture?.uuid, pictureUUID)
    }

    func testSplitReelOddDurationGivesFirstHalfSmaller() {
        var comp = sampleComposition(reelCount: 1, durationPerReel: 101)
        ReelEditor.splitReel(&comp, at: 0)
        // 101 / 2 = 50 (first), 51 (second).
        XCTAssertEqual(comp.reels[0].durationEditUnits, 50)
        XCTAssertEqual(comp.reels[1].durationEditUnits, 51)
        XCTAssertEqual(comp.reels[0].picture?.entryPoint, 0)
        XCTAssertEqual(comp.reels[1].picture?.entryPoint, 50)
    }

    func testSplitReelWithInsufficientDurationIsNoOp() {
        var comp = sampleComposition(reelCount: 1, durationPerReel: 1)
        ReelEditor.splitReel(&comp, at: 0)
        XCTAssertEqual(comp.reels.count, 1)
    }

    // MARK: Merge

    func testMergeReelSumsDurationForSameAsset() {
        var comp = sampleComposition(reelCount: 2, durationPerReel: 100)
        // Make the picture UUIDs match so they're treated as the same asset.
        let sharedPic = comp.reels[0].picture?.uuid ?? UUID()
        comp.reels[1].picture?.uuid = sharedPic
        let sharedSnd = comp.reels[0].sound?.uuid ?? UUID()
        comp.reels[1].sound?.uuid = sharedSnd
        ReelEditor.mergeReel(&comp, at: 0)
        XCTAssertEqual(comp.reels.count, 1)
        XCTAssertEqual(comp.reels[0].picture?.duration, 200)
        XCTAssertEqual(comp.reels[0].sound?.duration, 200)
        XCTAssertEqual(comp.reels[0].picture?.uuid, sharedPic)
    }

    func testMergeReelFillsEmptySlotFromNext() {
        var comp = sampleComposition(reelCount: 2, durationPerReel: 100)
        // Remove the subtitle from reel 0; reel 1 has one (odd index).
        comp.reels[0].subtitle = nil
        let nextSubtitleUUID = comp.reels[1].subtitle?.uuid
        ReelEditor.mergeReel(&comp, at: 0)
        XCTAssertEqual(comp.reels.count, 1)
        XCTAssertEqual(comp.reels[0].subtitle?.uuid, nextSubtitleUUID)
    }

    func testMergeReelAtLastIsNoOp() {
        var comp = sampleComposition(reelCount: 2)
        let uuids = comp.reels.map(\.uuid)
        ReelEditor.mergeReel(&comp, at: 1)  // no next reel
        XCTAssertEqual(comp.reels.map(\.uuid), uuids)
    }

    // MARK: Assign / clear

    func testAssignAssetReplacesSlot() {
        var comp = sampleComposition(reelCount: 1)
        let newAsset = DCPAssetRef(
            uuid: UUID(), kind: .picture,
            editRateNum: 24, editRateDen: 1,
            intrinsicDuration: 200, entryPoint: 0, duration: 200)
        ReelEditor.assignAsset(&comp, reelIndex: 0, kind: .picture, asset: newAsset)
        XCTAssertEqual(comp.reels[0].picture?.duration, 200)
    }

    func testAssignAssetNilClearsSlot() {
        var comp = sampleComposition(reelCount: 1)
        ReelEditor.assignAsset(&comp, reelIndex: 0, kind: .picture, asset: nil)
        XCTAssertNil(comp.reels[0].picture)
    }

    func testClearAsset() {
        var comp = sampleComposition(reelCount: 1)
        ReelEditor.clearAsset(&comp, reelIndex: 0, kind: .sound)
        XCTAssertNil(comp.reels[0].sound)
        XCTAssertNotNil(comp.reels[0].picture)
    }

    // MARK: Composition-level

    func testReelOffsetsUpdateAfterMutations() {
        var comp = sampleComposition(reelCount: 2, durationPerReel: 100)
        // Original offsets: [0, 100].
        XCTAssertEqual(comp.reelOffsets, [0, 100])
        // After splitting reel 0: three reels [50, 50, 100], offsets
        // [0, 50, 100] (the original reel 1 is now at index 2).
        ReelEditor.splitReel(&comp, at: 0)
        XCTAssertEqual(comp.reels.map(\.durationEditUnits), [50, 50, 100])
        XCTAssertEqual(comp.reelOffsets, [0, 50, 100])
    }
}