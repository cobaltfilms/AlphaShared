import XCTest
@testable import AlphaSubDCPRead

/// Layouts are what let an operator say "this package is 7.1 SDDS, my room is
/// 5.1" instead of typing a table of numbers. The patch then falls out of
/// matching roles — and the failures worth catching are the silent ones: an
/// output fed the wrong channel, or an accessibility track reaching a speaker.
final class DCPChannelLayoutTests: XCTestCase {

    // MARK: Where the accessibility pair lives

    /// ST 429-2's rule, and the reason there is no "HI is channel 7" constant
    /// anywhere: the bed occupies 1..n and HI/VI-N sit immediately after it.
    /// A 5.1 bed puts them in 7/8; an eight-channel bed pushes them to 9/10.
    func testAccessibilityFollowsTheBedWidth() {
        XCTAssertEqual(DCPChannelLayout.fiveOneAccessibility.channel(for: .hearingImpaired), 7)
        XCTAssertEqual(DCPChannelLayout.fiveOneAccessibility.channel(for: .visuallyImpairedNarrative), 8)

        XCTAssertEqual(DCPChannelLayout.sevenOneDS.channel(for: .hearingImpaired), 9)
        XCTAssertEqual(DCPChannelLayout.sevenOneDS.channel(for: .visuallyImpairedNarrative), 10)

        XCTAssertEqual(DCPChannelLayout.sevenOneSDDS.channel(for: .hearingImpaired), 9)
        XCTAssertEqual(DCPChannelLayout.sixOne.channel(for: .hearingImpaired), 9)
    }

    /// The two 7.1s differ in WHERE the extra pair is: SDDS adds a front pair
    /// between L/C and C/R, Dolby Surround adds a rear pair behind the sides.
    /// Both occupy channels 7 and 8, which is exactly why confusing them is
    /// easy and hearing it is not.
    func testTheTwoSevenOnesDifferInTheirExtraPair() {
        XCTAssertEqual(DCPChannelLayout.sevenOneDS.role(ofChannel: 7), .leftRearSurround)
        XCTAssertEqual(DCPChannelLayout.sevenOneDS.role(ofChannel: 8), .rightRearSurround)
        XCTAssertEqual(DCPChannelLayout.sevenOneSDDS.role(ofChannel: 7), .leftCentre)
        XCTAssertEqual(DCPChannelLayout.sevenOneSDDS.role(ofChannel: 8), .rightCentre)
        // The 5.1 bed underneath them is identical, which is the trap.
        for channel in 1...6 {
            XCTAssertEqual(DCPChannelLayout.sevenOneDS.role(ofChannel: channel),
                           DCPChannelLayout.sevenOneSDDS.role(ofChannel: channel))
        }
    }

    /// Pinned against the ASC StEM2 SMPTE package, whose CPL states
    ///
    ///     71/L,R,C,LFE,Lss,Rss,-,-,-,-,Lrs,Rrs,-,FSKSync,-,-
    ///
    /// with MCAChannelID 11 for chLrs, 12 for chRrs and 14 for chFSKSync.
    /// The rears are at 11/12 and NOT at 9/10, which is where this table had
    /// them until the reference package said otherwise: 9 and 10 are the SDDS
    /// front pair, so a 7.1 DS mix and a 7.1 SDDS mix share the container
    /// without colliding.
    func testTheSixteenSlotContainerMatchesTheReferencePackage() {
        let layout = DCPChannelLayout.isdcfSixteen
        XCTAssertEqual(layout.channelCount, 16)
        XCTAssertEqual(layout.channel(for: .leftRearSurround), 11)
        XCTAssertEqual(layout.channel(for: .rightRearSurround), 12)
        XCTAssertEqual(layout.channel(for: .syncSignal), 14)
        XCTAssertEqual(layout.role(ofChannel: 9), .leftCentre)
        XCTAssertEqual(layout.role(ofChannel: 10), .rightCentre)
        XCTAssertEqual(layout.role(ofChannel: 16), .unused)

        // And the consequence: a 7.1 DS room pulls its rears from 11 and 12.
        let map = DCPOutputChannelMap.matchingRoles(from: .isdcfSixteen, to: .sevenOneDSBed)
        XCTAssertEqual(map.assignments, [1, 2, 3, 4, 5, 6, 11, 12])
    }

    func testAnUnusedSlotIsNeverFoundByRole() {
        XCTAssertNil(DCPChannelLayout.isdcfSixteen.channel(for: .unused))
        XCTAssertNil(DCPChannelLayout.stereo.channel(for: .lfe))
    }

    // MARK: Matching roles

    func testAFiveOneRoomTakesTheFiveOneBedOutOfASixteenChannelPackage() {
        let map = DCPOutputChannelMap.matchingRoles(from: .isdcfSixteen, to: .fiveOne)
        XCTAssertEqual(map.assignments, [1, 2, 3, 4, 5, 6])
    }

    /// The one a table of numbers gets wrong: an SDDS package into a 7.1 DS
    /// room has no rear surrounds to give, so those outputs must be SILENT
    /// rather than fed the front pair that happens to sit in the same slots.
    func testAnSDDSPackageIntoADolbyRoomLeavesTheRearsSilent() {
        let map = DCPOutputChannelMap.matchingRoles(from: .sevenOneSDDS, to: .sevenOneDS)
        XCTAssertEqual(map.assignments, [1, 2, 3, 4, 5, 6, nil, nil, 9, 10])

        let missing = DCPOutputChannelMap.unmatchedRoles(from: .sevenOneSDDS, to: .sevenOneDS)
        XCTAssertEqual(missing, [.leftRearSurround, .rightRearSurround])

        let dropped = DCPOutputChannelMap.droppedProgramme(from: .sevenOneSDDS, to: .sevenOneDS)
        XCTAssertEqual(dropped, [.leftCentre, .rightCentre])
    }

    /// A 5.1 package into a 7.1 room: the bed lands, the rears stay quiet, and
    /// nothing invents a surround channel that was never mixed.
    func testANarrowPackageIntoAWideRoomInventsNothing() {
        let map = DCPOutputChannelMap.matchingRoles(from: .fiveOneAccessibility, to: .sevenOneDS)
        XCTAssertEqual(map.assignments, [1, 2, 3, 4, 5, 6, nil, nil, 7, 8])
        XCTAssertEqual(map.sourceChannel(forOutput: 8), 7, "HI moves from 7 to 9 with the room")
    }

    /// Accessibility must never reach a speaker by accident. A 5.1 room asks
    /// for no HI, so nothing carries it.
    func testAccessibilityDoesNotLeakIntoAProgrammeOutput() {
        let map = DCPOutputChannelMap.matchingRoles(from: .isdcfSixteen, to: .fiveOne)
        let carried = Set(map.assignments.compactMap { $0 })
        XCTAssertFalse(carried.contains(7), "HI must not be routed to a 5.1 room")
        XCTAssertFalse(carried.contains(8), "VI-N must not be routed to a 5.1 room")
        XCTAssertFalse(carried.contains(13), "motion data is not sound")
    }

    func testEveryProgrammeChannelSurvivesAMatchingPair() {
        for layout in DCPChannelLayout.inputPresets {
            let map = DCPOutputChannelMap.matchingRoles(from: layout, to: layout)
            XCTAssertEqual(map.assignments,
                           layout.channels.enumerated().map { index, role in
                               role == .unused ? nil : index + 1
                           },
                           "\(layout.name) into itself must be identity")
            XCTAssertTrue(DCPOutputChannelMap.unmatchedRoles(from: layout, to: layout).isEmpty)
        }
    }

    /// A real 7.1 package off a DaVinci Resolve master is EIGHT channels: the
    /// bed and no accessibility pair. Reading it as the ten-channel layout
    /// would look for rear surrounds in 9 and 10 and find nothing.
    ///
    /// Measured on one: a feature's …_71_2K_…_SMPTE_OV, written by Resolve
    /// Studio 20.3.2, ChannelCount 8.
    func testAnEightChannelSevenOneHasNoAccessibilityPair() {
        XCTAssertEqual(DCPChannelLayout.sevenOneDSBed.channelCount, 8)
        XCTAssertNil(DCPChannelLayout.sevenOneDSBed.channel(for: .hearingImpaired))
        XCTAssertEqual(DCPChannelLayout.sevenOneDSBed.channel(for: .leftRearSurround), 7)
        XCTAssertEqual(DCPChannelLayout.sevenOneSDDSBed.channel(for: .leftCentre), 7)

        // The ten-channel layouts keep the same bed, so the two forms of a
        // 7.1 package differ ONLY in what follows it.
        for channel in 1...8 {
            XCTAssertEqual(DCPChannelLayout.sevenOneDSBed.role(ofChannel: channel),
                           DCPChannelLayout.sevenOneDS.role(ofChannel: channel))
        }
    }

    /// An eight-channel file is genuinely ambiguous — 5.1 with HI/VI-N, or 7.1
    /// with neither — and the guess is deliberately the SAFE one rather than
    /// the common one. Mistaking accessibility for surrounds sends a
    /// description track to a speaker; mistaking surrounds for accessibility
    /// only leaves two outputs silent.
    func testEightChannelsGuessesTheSaferOfTwoRealAnswers() {
        let guess = DCPChannelLayout.likely(channelCount: 8)
        XCTAssertEqual(guess.role(ofChannel: 7), .hearingImpaired)
        XCTAssertEqual(guess.channels, DCPChannelLayout.fiveOneAccessibility.channels)

        // And the consequence, spelled out: nothing routes HI to a speaker.
        let map = DCPOutputChannelMap.matchingRoles(from: guess, to: .sevenOneDSBed)
        XCTAssertEqual(map.assignments, [1, 2, 3, 4, 5, 6, nil, nil])
    }

    // MARK: The swap

    /// The chain, not the layout. Both ends are labelled correctly and the
    /// wiring between them is not, so the swap sits on top of a correct patch
    /// rather than pretending there is an "HDMI 5.1" whose channel 3 is LFE.
    func testTheSwapExchangesTheOutputsCarryingCentreAndLFE() {
        let direct = DCPOutputChannelMap.matchingRoles(from: .fiveOneAccessibility, to: .fiveOne)
        XCTAssertEqual(direct.assignments, [1, 2, 3, 4, 5, 6])

        let swapped = direct.swappingCentreAndLFE(in: .fiveOne)
        XCTAssertEqual(swapped.assignments, [1, 2, 4, 3, 5, 6])
        XCTAssertEqual(swapped.swappingCentreAndLFE(in: .fiveOne).assignments, direct.assignments,
                       "swapping twice is the identity")
    }

    /// It follows the ROLES, so on a layout where centre and LFE are not in
    /// slots 3 and 4 it still exchanges the right two outputs.
    func testTheSwapFollowsRolesNotSlotNumbers() {
        let odd = DCPChannelLayout(name: "odd",
                                   channels: [.centre, .lfe, .left, .right])
        let map = DCPOutputChannelMap.matchingRoles(from: .fiveOne, to: odd)
        XCTAssertEqual(map.assignments, [3, 4, 1, 2])
        XCTAssertEqual(map.swappingCentreAndLFE(in: odd).assignments, [4, 3, 1, 2])
    }

    /// A stereo room has no LFE, so there is nothing to exchange and the patch
    /// must come back untouched rather than half-applied.
    func testTheSwapIsANoOpWhereThereIsNoLFE() {
        let map = DCPOutputChannelMap.matchingRoles(from: .fiveOne, to: .stereo)
        XCTAssertEqual(map.swappingCentreAndLFE(in: .stereo).assignments, map.assignments)
    }

    // MARK: Guessing

    func testTheLikelyLayoutNamesOnlyWhatItKnows() {
        XCTAssertEqual(DCPChannelLayout.likely(channelCount: 2), .stereo)
        XCTAssertEqual(DCPChannelLayout.likely(channelCount: 6).channels,
                       DCPChannelLayout.fiveOne.channels)
        XCTAssertEqual(DCPChannelLayout.likely(channelCount: 8).channels,
                       DCPChannelLayout.fiveOneAccessibility.channels)
        XCTAssertEqual(DCPChannelLayout.likely(channelCount: 16).channels,
                       DCPChannelLayout.isdcfSixteen.channels)
        // Beyond the container it pads with nothing rather than repeating.
        XCTAssertEqual(DCPChannelLayout.likely(channelCount: 18).channels.count, 18)
        XCTAssertEqual(DCPChannelLayout.likely(channelCount: 18).channels.last, .unused)
    }

    /// Ten channels could be either 7.1, and guessing between them would put
    /// the front pair in the rears half the time. It picks Dolby Surround —
    /// which is the common one — and the operator can say otherwise; the test
    /// exists so that choice is deliberate rather than incidental.
    func testTenChannelsGuessesDolbySurroundAndSaysSoByName() {
        let guess = DCPChannelLayout.likely(channelCount: 10)
        XCTAssertEqual(guess.role(ofChannel: 7), .leftRearSurround)
        XCTAssertEqual(guess.name, DCPChannelLayout.sevenOneDS.name)
    }
}
