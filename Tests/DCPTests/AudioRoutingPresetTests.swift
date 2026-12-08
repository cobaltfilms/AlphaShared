import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead

final class AudioRoutingPresetTests: XCTestCase {

    private func mix(_ m: AudioRoutingMatrix, _ frame: [Float]) -> [Float] {
        var out = [Float](repeating: .nan, count: m.outputs)
        frame.withUnsafeBufferPointer { s in out.withUnsafeMutableBufferPointer { d in
            m.apply(source: s.baseAddress!, sourceChannels: frame.count, frameCount: 1, into: d.baseAddress!)
        } }
        return out
    }

    func testStereoDownmixFoldsTheBedAndLeavesLFEAndHIOut() {
        let m = AudioRoutingPreset.BuiltIn.stereoDownmix.matrix(input: .fiveOneAccessibility, outputs: 2)
        // L R C LFE Ls Rs HI VI-N, each alone.
        let lOnly = mix(m, [1, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(lOnly, [1, 0])
        let c = mix(m, [0, 0, 1, 0, 0, 0, 0, 0])
        XCTAssertEqual(c[0], 0.708, accuracy: 0.001)
        XCTAssertEqual(c[1], 0.708, accuracy: 0.001)
        XCTAssertEqual(mix(m, [0, 0, 0, 1, 0, 0, 0, 0]), [0, 0], "LFE is not folded in")
        XCTAssertEqual(mix(m, [0, 0, 0, 0, 0, 0, 1, 1]), [0, 0], "accessibility never reaches a speaker")
        XCTAssertEqual(m.requiredSourceChannels, 6)
    }

    func testStereoDownmixOnAWideInterfaceUsesOnlyOneAndTwo() {
        let m = AudioRoutingPreset.BuiltIn.stereoDownmix.matrix(input: .fiveOne, outputs: 16)
        XCTAssertEqual(m.activeOutputs, [0, 1])
    }

    func testDiscreteHDMIPutsLFEOnThreeAndCentreOnFour() {
        let m = AudioRoutingPreset.BuiltIn.discreteHDMI.matrix(input: .fiveOne, outputs: 8)
        XCTAssertEqual(mix(m, [1, 2, 3, 4, 5, 6]), [1, 2, 4, 3, 5, 6, 0, 0])
    }

    /// A 7.1 SDDS package on a 7.1 DS room: the front pair is not a rear pair.
    func testDiscreteMatchesRolesNotNumbers() {
        let m = AudioRoutingPreset.BuiltIn.discrete.matrix(input: .sevenOneSDDSBed, outputs: 8)
        XCTAssertEqual(mix(m, [1, 2, 3, 4, 5, 6, 7, 8]), [1, 2, 3, 4, 5, 6, 0, 0])
    }

    func testDirectIsStraightThrough() {
        let m = AudioRoutingPreset.BuiltIn.direct.matrix(input: .isdcfSixteen, outputs: 16)
        XCTAssertEqual(mix(m, (1...16).map(Float.init)), (1...16).map(Float.init))
    }

    func testMonoIsStillHeard() {
        let mono = DCPChannelLayout.likely(channelCount: 1)
        let m = AudioRoutingPreset.BuiltIn.dialogue.matrix(input: mono, outputs: 2)
        XCTAssertEqual(mix(m, [0.5]), [0.5, 0.5])
    }

    func testASavedPresetIsFittedNotInvented() {
        var matrix = AudioRoutingMatrix.direct(outputs: 8, sources: 8)
        matrix.swapOutputs(2, 3)
        let preset = AudioRoutingPreset(name: "Room B", matrix: matrix)
        XCTAssertEqual(preset.droppedOutputs(onDestinationWith: 6), [6, 7])
        let fitted = preset.matrix(input: .fiveOne, outputs: 6)
        XCTAssertEqual(mix(fitted, [1, 2, 3, 4, 5, 6, 7, 8]), [1, 2, 4, 3, 5, 6])
    }

    func testPresetFileCarriesOnlySavedPresetsAndFreshIDs() throws {
        let saved = AudioRoutingPreset(name: "Room B", matrix: .direct(outputs: 6, sources: 6))
        let data = try AudioRoutingPresetFile(presets: AudioRoutingPreset.builtIns + [saved]).encoded()
        let read = try AudioRoutingPresetFile.decode(data)
        XCTAssertEqual(read.map(\.name), ["Room B"])
        XCTAssertNotEqual(read[0].id, saved.id)
        XCTAssertEqual(read[0].matrix, saved.matrix)
    }

    func testBuiltInIDsAreStable() {
        XCTAssertEqual(AudioRoutingPreset(builtIn: .discreteHDMI).id, AudioRoutingPreset(builtIn: .discreteHDMI).id)
        XCTAssertEqual(Set(AudioRoutingPreset.builtIns.map(\.id)).count, AudioRoutingPreset.BuiltIn.allCases.count)
    }
}
