import XCTest
@testable import AlphaSubDCPRead

/// The patch that decides which speaker each channel comes out of. Everything
/// here is arithmetic, and getting it wrong is not subtle in a cinema — it is
/// dialogue in the subwoofer — so it is pinned rather than eyeballed.
final class DCPOutputChannelMapTests: XCTestCase {

    // The preset tests moved to DCPChannelLayoutTests when presets became
    // layouts. What is left here is the patch itself: shape, and applying it.

    // MARK: Shape

    /// Only the channels an output actually carries need extracting from the
    /// package — the difference between six and sixteen on a Bv2.1 sound file.
    func testRequiredSourceChannelsIsTheHighestOneUsed() {
        XCTAssertEqual(DCPOutputChannelMap(assignments: [1, 2, 4, 3, 5, 6]).requiredSourceChannels, 6)
        XCTAssertEqual(DCPOutputChannelMap(assignments: [1, 2]).requiredSourceChannels, 2)
        XCTAssertEqual(DCPOutputChannelMap(assignments: [1, 2, nil, nil, 7, 8]).requiredSourceChannels, 8)
        XCTAssertEqual(DCPOutputChannelMap(assignments: [nil, nil]).requiredSourceChannels, 0)
    }

    /// Growing must not invent assignments. A silent new slot is honest; a
    /// guessed one is found out in a cinema.
    func testResizeKeepsWhatIsPatchedAndSilencesWhatIsNew() {
        var map = DCPOutputChannelMap(assignments: [1, 2, 4, 3])
        map.resize(toOutputs: 6)
        XCTAssertEqual(map.assignments, [1, 2, 4, 3, nil, nil])
        map.resize(toOutputs: 2)
        XCTAssertEqual(map.assignments, [1, 2])
    }

    func testMissingAndUnroutedChannelsAreReported() {
        let map = DCPOutputChannelMap(assignments: [1, 2, 9, nil, 5, 6])
        XCTAssertEqual(map.slotsReferencingMissingChannels(sourceChannels: 6), [2])
        XCTAssertEqual(map.unroutedSourceChannels(sourceChannels: 6), [3, 4])
        XCTAssertTrue(DCPOutputChannelMap(identity: 6)
            .unroutedSourceChannels(sourceChannels: 6).isEmpty)
    }

    /// Blackmagic takes 2, 8 or 16 and nothing else. Asking for six does not
    /// error — it fails to enable audio at all, which gets blamed on the cable.
    func testDeckLinkChannelCountRoundsToWhatTheCardAccepts() {
        XCTAssertEqual(DCPOutputChannelMap.deckLinkChannelCount(forOutputs: 1), 2)
        XCTAssertEqual(DCPOutputChannelMap.deckLinkChannelCount(forOutputs: 2), 2)
        XCTAssertEqual(DCPOutputChannelMap.deckLinkChannelCount(forOutputs: 6), 8)
        XCTAssertEqual(DCPOutputChannelMap.deckLinkChannelCount(forOutputs: 8), 8)
        XCTAssertEqual(DCPOutputChannelMap.deckLinkChannelCount(forOutputs: 12), 16)
    }

    /// Outputs are numbered, deliberately. Calling output 3 "C" is true of the
    /// direct map and false of the one people open this screen to set.
    func testOutputsAreNumberedAndSourcesAreNamed() {
        XCTAssertEqual(DCPOutputChannelMap.outputLabel(2), "Out 3")
        let map = DCPOutputChannelMap(assignments: [1, 2, 4, 3, 5, 6])
        XCTAssertEqual(map.sourceLabel(forOutput: 2), "LFE")
        XCTAssertNil(DCPOutputChannelMap(assignments: [1, nil]).sourceLabel(forOutput: 1))
    }

    // MARK: Applying it

    private func interleaved(channels: Int, frames: Int) -> [Float] {
        // Channel n carries the constant n, so a misrouted output names itself.
        var samples = [Float](repeating: 0, count: channels * frames)
        for frame in 0..<frames {
            for channel in 0..<channels {
                samples[frame * channels + channel] = Float(channel + 1)
            }
        }
        return samples
    }

    func testApplyMovesTheRightChannels() {
        let map = DCPOutputChannelMap(assignments: [1, 2, 4, 3, 5, 6])
        let source = interleaved(channels: 6, frames: 4)
        var destination = [Float](repeating: -1, count: 6 * 4)
        source.withUnsafeBufferPointer { src in
            destination.withUnsafeMutableBufferPointer { dst in
                map.apply(source: src.baseAddress!, sourceChannels: 6,
                          frameCount: 4, into: dst.baseAddress!)
            }
        }
        for frame in 0..<4 {
            XCTAssertEqual(destination[frame * 6 + 0], 1, "L")
            XCTAssertEqual(destination[frame * 6 + 1], 2, "R")
            XCTAssertEqual(destination[frame * 6 + 2], 4, "output 3 gets LFE")
            XCTAssertEqual(destination[frame * 6 + 3], 3, "output 4 gets C")
            XCTAssertEqual(destination[frame * 6 + 4], 5, "Ls")
            XCTAssertEqual(destination[frame * 6 + 5], 6, "Rs")
        }
    }

    /// A silent slot, and a slot naming a channel the source has not got, must
    /// both be WRITTEN as zero. Leaving them is what puts the previous chunk of
    /// somebody else's audio on an output.
    func testSilentAndImpossibleSlotsAreZeroed() {
        let map = DCPOutputChannelMap(assignments: [1, nil, 99, 2])
        let source = interleaved(channels: 2, frames: 3)
        var destination = [Float](repeating: -99, count: 4 * 3)
        source.withUnsafeBufferPointer { src in
            destination.withUnsafeMutableBufferPointer { dst in
                map.apply(source: src.baseAddress!, sourceChannels: 2,
                          frameCount: 3, into: dst.baseAddress!)
            }
        }
        for frame in 0..<3 {
            XCTAssertEqual(destination[frame * 4 + 0], 1)
            XCTAssertEqual(destination[frame * 4 + 1], 0, "silence, not stale audio")
            XCTAssertEqual(destination[frame * 4 + 2], 0, "no such source channel")
            XCTAssertEqual(destination[frame * 4 + 3], 2)
        }
    }

    /// A six-channel patch into an eight-channel card: the last two outputs
    /// have to come back silent, not repeat the first two.
    func testWideningToTheCardLeavesTheSpareOutputsSilent() {
        var map = DCPOutputChannelMap(assignments: [1, 2, 4, 3, 5, 6])
        map.resize(toOutputs: map.deckLinkChannelCount)
        XCTAssertEqual(map.outputChannelCount, 8)

        let source = interleaved(channels: 6, frames: 2)
        var destination = [Float](repeating: -1, count: 8 * 2)
        source.withUnsafeBufferPointer { src in
            destination.withUnsafeMutableBufferPointer { dst in
                map.apply(source: src.baseAddress!, sourceChannels: 6,
                          frameCount: 2, into: dst.baseAddress!)
            }
        }
        for frame in 0..<2 {
            XCTAssertEqual(destination[frame * 8 + 6], 0)
            XCTAssertEqual(destination[frame * 8 + 7], 0)
        }
    }

    func testItSurvivesARoundTripThroughJSON() throws {
        let map = DCPOutputChannelMap(assignments: [1, 2, 4, 3, nil, 6])
        let data = try JSONEncoder().encode(map)
        XCTAssertEqual(try JSONDecoder().decode(DCPOutputChannelMap.self, from: data), map)
    }
}

/// The extraction side of output mapping: a Bv2.1 package is sixteen channels
/// wide, a 5.1 room needs six, and the difference between those two is eleven
/// gigabytes of cache on a feature.
final class DiscreteChannelLimitTests: XCTestCase {

    func testTheWidthIsPartOfTheCacheName() {
        // Not a real composition — the digest is the same for all three, so
        // what is being tested is that the NAMES differ.
        let six = DCPMediaExtractor.channelSelectFilter(count: 6)
        let eight = DCPMediaExtractor.channelSelectFilter(count: 8)
        XCTAssertNotEqual(six, eight)
    }

    /// Named layouts where one exists. An unknown layout is what breaks a
    /// 16-channel Bv2.1 file downstream, so a six-channel selection must come
    /// out labelled 5.1 and not "6c".
    func testSelectionUsesNamedLayouts() {
        XCTAssertEqual(DCPMediaExtractor.channelSelectFilter(count: 1),
                       "pan=mono|c0=c0")
        XCTAssertEqual(DCPMediaExtractor.channelSelectFilter(count: 2),
                       "pan=stereo|c0=c0|c1=c1")
        XCTAssertEqual(DCPMediaExtractor.channelSelectFilter(count: 6),
                       "pan=5.1|c0=c0|c1=c1|c2=c2|c3=c3|c4=c4|c5=c5")
        XCTAssertEqual(DCPMediaExtractor.channelSelectFilter(count: 8),
                       "pan=7.1|c0=c0|c1=c1|c2=c2|c3=c3|c4=c4|c5=c5|c6=c6|c7=c7")
        XCTAssertEqual(DCPMediaExtractor.channelSelectFilter(count: 4),
                       "pan=4c|c0=c0|c1=c1|c2=c2|c3=c3")
    }

    /// Identity, not a re-order: the selection keeps package order, which is
    /// the whole reason the OUTPUT map is a separate thing.
    func testSelectionNeverReordersAnything() {
        for count in [1, 2, 4, 6, 8, 16] {
            let spec = DCPMediaExtractor.channelSelectFilter(count: count)
            for channel in 0..<count {
                XCTAssertTrue(spec.contains("c\(channel)=c\(channel)"),
                              "channel \(channel) of \(count) must map to itself")
            }
        }
    }
}
