import XCTest
@testable import AlphaSubCore

final class AudioRoutingMatrixTests: XCTestCase {

    private func mix(_ matrix: AudioRoutingMatrix, _ frame: [Float], master: Float = 1) -> [Float] {
        var out = [Float](repeating: .nan, count: matrix.outputs)
        frame.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { d in
                matrix.apply(source: s.baseAddress!, sourceChannels: frame.count, frameCount: 1,
                             into: d.baseAddress!, masterGain: master)
            }
        }
        return out
    }

    func testDirectCarriesEachSourceToItsOutput() {
        let m = AudioRoutingMatrix.direct(outputs: 6, sources: 6)
        XCTAssertEqual(mix(m, [1, 2, 3, 4, 5, 6]), [1, 2, 3, 4, 5, 6])
    }

    /// The case that started this: a chain that wants LFE on 3 and centre on 4.
    func testSwappingTwoOutputs() {
        var m = AudioRoutingMatrix.direct(outputs: 6, sources: 6)
        m.swapOutputs(2, 3)
        XCTAssertEqual(mix(m, [1, 2, 3, 4, 5, 6]), [1, 2, 4, 3, 5, 6])
    }

    func testAnOutputSumsItsSourcesAtTheirGains() {
        var m = AudioRoutingMatrix(outputs: 2, sources: 6)
        m.setGain(1, output: 0, source: 0)
        m.setGainDB(-6, output: 0, source: 2)
        let out = mix(m, [0.5, 0, 0.5, 0, 0, 0])
        XCTAssertEqual(out[0], 0.5 + 0.5 * 0.501, accuracy: 0.001)
        XCTAssertEqual(out[1], 0, "unrouted outputs are written as silence, never left as they were")
    }

    func testMutingKeepsTheRouting() {
        var m = AudioRoutingMatrix.direct(outputs: 2, sources: 2)
        m.mutedOutputs = [1]
        XCTAssertEqual(mix(m, [1, 1]), [1, 0])
        m.mutedOutputs = []
        XCTAssertEqual(mix(m, [1, 1]), [1, 1])
    }

    func testASourceTheStreamHasNotGotIsSilence() {
        let m = AudioRoutingMatrix.direct(outputs: 8, sources: 8)
        XCTAssertEqual(mix(m, [1, 1]), [1, 1, 0, 0, 0, 0, 0, 0])
    }

    func testRequiredSourceChannelsIsTheHighestHeard() {
        var m = AudioRoutingMatrix(outputs: 2, sources: 16)
        XCTAssertEqual(m.requiredSourceChannels, 0)
        m.setGain(1, output: 0, source: 6)
        XCTAssertEqual(m.requiredSourceChannels, 7)
        m.mutedOutputs = [0]
        XCTAssertEqual(m.requiredSourceChannels, 0, "a muted output is not heard")
    }

    func testResizeKeepsWhatFits() {
        var m = AudioRoutingMatrix.direct(outputs: 6, sources: 6)
        m.resize(outputs: 16, sources: 8)
        XCTAssertEqual(m.gain(output: 5, source: 5), 1)
        XCTAssertEqual(m.gain(output: 6, source: 6), 0, "new crosspoints are never invented")
        m.resize(outputs: 2, sources: 8)
        XCTAssertEqual(mix(m, [1, 2, 3, 4, 5, 6, 7, 8]), [1, 2])
    }

    func testMasterGainScalesEverything() {
        let m = AudioRoutingMatrix.direct(outputs: 2, sources: 2)
        XCTAssertEqual(mix(m, [1, 0.5], master: 0.5), [0.5, 0.25])
    }

    func testRoundTripsAndRefusesAMalformedFile() throws {
        var m = AudioRoutingMatrix.direct(outputs: 6, sources: 6)
        m.swapOutputs(2, 3)
        m.mutedOutputs = [5]
        let data = try JSONEncoder().encode(m)
        XCTAssertEqual(try JSONDecoder().decode(AudioRoutingMatrix.self, from: data), m)
        let bad = Data(#"{"outputs":4,"sources":4,"gains":[1,0,0]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(AudioRoutingMatrix.self, from: bad))
    }
}

/// Solo is a monitoring transform of the routing: what is handed to an output
/// while listening, never what a destination keeps.
final class AudioRoutingMatrixSoloTests: XCTestCase {

    private func mix(_ matrix: AudioRoutingMatrix, _ frame: [Float]) -> [Float] {
        var out = [Float](repeating: .nan, count: matrix.outputs)
        frame.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { d in
                matrix.apply(source: s.baseAddress!, sourceChannels: frame.count, frameCount: 1,
                             into: d.baseAddress!)
            }
        }
        return out
    }

    /// The ITU fold of a 5.1 bed: L, R at unity, C and the surrounds at −3 dB.
    private func downmix() -> AudioRoutingMatrix {
        var m = AudioRoutingMatrix(outputs: 2, sources: 6)
        m.setGain(1, output: 0, source: 0)
        m.setGain(1, output: 1, source: 1)
        m.setGainDB(-3, output: 0, source: 2)
        m.setGainDB(-3, output: 1, source: 2)
        m.setGainDB(-3, output: 0, source: 4)
        m.setGainDB(-3, output: 1, source: 5)
        return m
    }

    // MARK: Audition of a solo the routing sends nowhere

    func testAPlainSoloOfAnUnroutedSourceStaysSilent() {
        // LFE (source 3) is not in the fold.
        XCTAssertEqual(mix(downmix().soloing([3]), [0, 0, 0, 0.5, 0, 0]), [0, 0],
                       "the default is unchanged: a routing that leaves for SDI is not bent")
        XCTAssertEqual(downmix().auditionedSources(soloing: [3]), [3])
        XCTAssertEqual(downmix().auditionedSources(soloing: [2, 3]), [3], "the centre is routed")
        XCTAssertEqual(downmix().auditionedSources(soloing: [9]), [], "outside the matrix")
    }

    func testAnAuditionedSoloIsHeardEquallyOnOutputsOneAndTwoAtMinusThree() {
        let auditioned = downmix().soloing([3], auditioningUnrouted: true)
        let c = Float(pow(10, -3.0 / 20))
        let out = mix(auditioned, [0.1, 0.2, 0.3, 0.5, 0.6, 0.7])
        XCTAssertEqual(out[0], 0.5 * c, accuracy: 0.0001, "the fold's law for a centre: never louder")
        XCTAssertEqual(out[1], 0.5 * c, accuracy: 0.0001)
        XCTAssertEqual(auditioned.heardSources, [3])
    }

    func testAnAuditionedSoloIsNoLouderThanTheRoutedCentre() {
        let centre = mix(downmix().soloing([2]), [0, 0, 1, 0, 0, 0])
        let lfe = mix(downmix().soloing([3], auditioningUnrouted: true), [0, 0, 0, 1, 0, 0])
        XCTAssertEqual(lfe, centre)
    }

    func testAuditionLeavesARoutedSoloAsItIs() {
        let plain = downmix().soloing([2])
        XCTAssertEqual(downmix().soloing([2], auditioningUnrouted: true), plain,
                       "a routed solo is solo in place, with or without audition")
        XCTAssertEqual(downmix().soloing([], auditioningUnrouted: true), downmix())
    }

    func testAuditionOfARoutedAndAnUnroutedSoloTogether() {
        let both = downmix().soloing([2, 3], auditioningUnrouted: true)
        let c = Float(pow(10, -3.0 / 20))
        let out = mix(both, [0, 0, 1, 0.5, 0, 0])
        XCTAssertEqual(out[0], c + 0.5 * c, accuracy: 0.0001)
        XCTAssertEqual(out[1], c + 0.5 * c, accuracy: 0.0001)
    }

    func testAuditionNeverUnmutes() {
        var m = AudioRoutingMatrix.direct(outputs: 4, sources: 8)
        m.mutedOutputs = [0]
        XCTAssertEqual(m.auditionOutputs, [1])
        let c = Float(pow(10, -3.0 / 20))
        let out = mix(m.soloing([6], auditioningUnrouted: true), [0, 0, 0, 0, 0, 0, 0.25, 0])
        XCTAssertEqual(out[0], 0, "output 1 stays muted")
        XCTAssertEqual(out[1], 0.25 * c, accuracy: 0.0001)
        XCTAssertEqual(Array(out[2...]), [0, 0])

        // Source 0 is routed only to the muted output: soloing it puts
        // nothing back on output 1.
        let s0 = mix(m.soloing([0], auditioningUnrouted: true), [1, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(s0[0], 0)

        m.mutedOutputs = [0, 1]
        XCTAssertEqual(m.auditionOutputs, [], "outputs 1–2 muted: an audition is silent")
        XCTAssertEqual(mix(m.soloing([6], auditioningUnrouted: true), [0, 0, 0, 0, 0, 0, 0.25, 0]),
                       [0, 0, 0, 0])
    }

    func testAuditionOnAOneOutputMatrixUsesThatOutput() {
        let m = AudioRoutingMatrix.direct(outputs: 1, sources: 2)
        XCTAssertEqual(mix(m.soloing([1], auditioningUnrouted: true), [0.3, 0.4]), [0.4])
    }

    func testSoloedSourcesPassAndTheOthersAreSilent() {
        let m = AudioRoutingMatrix.direct(outputs: 6, sources: 6)
        XCTAssertEqual(mix(m.soloing([2]), [1, 1, 1, 1, 1, 1]), [0, 0, 1, 0, 0, 0])
        XCTAssertEqual(mix(m.soloing([0, 5]), [1, 2, 3, 4, 5, 6]), [1, 0, 0, 0, 0, 6],
                       "several solos are heard together")
    }

    func testSoloIsInPlaceAndKeepsTheGains() {
        let out = mix(downmix().soloing([2]), [1, 1, 1, 1, 1, 1])
        XCTAssertEqual(out[0], 0.708, accuracy: 0.001, "the centre of a downmix stays at −3 dB on both sides")
        XCTAssertEqual(out[1], 0.708, accuracy: 0.001)
    }

    func testNoSoloIsTheRoutingUnchanged() {
        let m = downmix()
        XCTAssertEqual(m.soloing([]), m)
    }

    func testSoloingNeverChangesTheMatrixItWasMadeFrom() throws {
        let m = downmix()
        let copy = m
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let stored = try encoder.encode(m)
        _ = m.soloing([3])
        XCTAssertEqual(m, copy, "the kept routing is a value, untouched")
        XCTAssertEqual(try encoder.encode(m), stored)
        XCTAssertEqual(m.requiredSourceChannels, 6)
    }

    func testASoloedSourceThatReachesNoOutputIsSilenceNotANewConnection() {
        let m = downmix()
        XCTAssertFalse(m.heardSources.contains(3), "the fold drops LFE")
        let soloed = m.soloing([3])
        XCTAssertEqual(mix(soloed, [1, 1, 1, 1, 1, 1]), [0, 0])
        XCTAssertTrue(soloed.heardSources.isEmpty)
    }

    func testMutedOutputsStayMutedUnderSolo() {
        var m = AudioRoutingMatrix.direct(outputs: 2, sources: 2)
        m.mutedOutputs = [0]
        XCTAssertEqual(mix(m.soloing([0, 1]), [1, 1]), [0, 1])
        XCTAssertEqual(m.heardSources, [1])
    }
}
