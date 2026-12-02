import XCTest
import AlphaSubCore
import AlphaSubDCPNaming
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

// MARK: - ST 429-7 MainMarkers
//
// Markers had a model, an editor and an RDD 52 §8.5 validator, and were never
// written to a package — the writer emitted MainPicture, MainSound and
// MainSubtitle only, and the reader did not look for them. So the whole
// feature was a local note-taking tool that looked like a delivery feature.
//
// The three things that are easy to get wrong and impossible to see by eye:
//
//   1. **Element order.** The ST 429-7 AssetList is an `xs:sequence`, so
//      MainMarkers must precede MainPicture. A reordered AssetList is rejected
//      by servers, and it looks perfectly fine in a diff.
//   2. **MainMarkers is not a track file.** `MarkerAssetType` extends
//      `GenericAssetType`, so it must carry no KeyId and no Hash, and must not
//      appear in the PKL or ASSETMAP. Emitting a Hash makes the CPL invalid.
//   3. **Offsets are reel-relative** and must survive a round-trip unchanged.

final class MainMarkersTests: XCTestCase {

    // MARK: Fixtures

    private func reel(duration: Int) -> DCPReel {
        let picture = DCPAssetRef(uuid: UUID(), kind: .picture,
                                  editRateNum: 24, intrinsicDuration: duration,
                                  duration: duration)
        return DCPReel(uuid: UUID(), picture: picture)
    }

    private func composition(reels: Int, duration: Int = 14400) -> DCPComposition {
        DCPComposition(uuid: UUID(), standard: .smpte, title: "T",
                       reels: (0..<reels).map { _ in reel(duration: duration) })
    }

    private func request(_ composition: DCPComposition,
                         standard: DCPStandard = .smpte,
                         markers: [Int: DCPMarkerSet]) -> DCPPackageWriter.Request {
        var r = DCPPackageWriter.Request(
            packageName: "P",
            standard: standard,
            sourceComposition: composition,
            versions: [DCPPackageWriter.SubtitleVersion(cplName: "C", reels: [])],
            frameRate: .fps24)
        r.markers = markers
        return r
    }

    private func set(_ compositionID: UUID, reel: Int,
                     _ markers: [(DCPMarkerLabel, Int)]) -> DCPMarkerSet {
        DCPMarkerSet(compositionID: compositionID, reelIndex: reel,
                     markers: markers.map { DCPMarker(label: $0.0, offsetEditUnits: $0.1) })
    }

    // MARK: It reaches the XML

    func testMarkersAreWritten() {
        let comp = composition(reels: 1)
        let xml = DCPPackageWriter.mainMarkersAsset(
            request: request(comp, markers: [0: set(comp.uuid, reel: 0,
                                                    [(.ffoc, 1), (.ffec, 14112)])]),
            reelIndex: 0)

        XCTAssertTrue(xml.contains("<MainMarkers>"))
        XCTAssertTrue(xml.contains("<Label>FFOC</Label>"))
        XCTAssertTrue(xml.contains("<Offset>1</Offset>"))
        XCTAssertTrue(xml.contains("<Label>FFEC</Label>"))
        XCTAssertTrue(xml.contains("<Offset>14112</Offset>"))
    }

    func testAReelWithNoMarkersGetsNoAsset() {
        let comp = composition(reels: 2)
        let r = request(comp, markers: [0: set(comp.uuid, reel: 0, [(.ffoc, 1)])])
        XCTAssertFalse(DCPPackageWriter.mainMarkersAsset(request: r, reelIndex: 0).isEmpty)
        XCTAssertTrue(DCPPackageWriter.mainMarkersAsset(request: r, reelIndex: 1).isEmpty,
                      "MainMarkers is minOccurs=0 — an empty element is not the same as absent")
    }

    func testAnEmptySetProducesNoAsset() {
        let comp = composition(reels: 1)
        let r = request(comp, markers: [0: set(comp.uuid, reel: 0, [])])
        XCTAssertTrue(DCPPackageWriter.mainMarkersAsset(request: r, reelIndex: 0).isEmpty)
    }

    // MARK: The structural rules

    /// `MarkerAssetType` extends `GenericAssetType`, not `TrackFileAssetType`.
    /// A Hash or KeyId here makes the CPL schema-invalid.
    func testTheAssetCarriesNoHashAndNoKeyId() {
        let comp = composition(reels: 1)
        let xml = DCPPackageWriter.mainMarkersAsset(
            request: request(comp, markers: [0: set(comp.uuid, reel: 0, [(.ffoc, 1)])]),
            reelIndex: 0)
        XCTAssertFalse(xml.contains("<Hash>"))
        XCTAssertFalse(xml.contains("<KeyId>"))
    }

    /// The GenericAssetType sequence: Id, EditRate, IntrinsicDuration,
    /// EntryPoint, Duration, MarkerList — in that order.
    func testElementOrderInsideTheAssetIsTheSchemaSequence() {
        let comp = composition(reels: 1)
        let xml = DCPPackageWriter.mainMarkersAsset(
            request: request(comp, markers: [0: set(comp.uuid, reel: 0, [(.ffoc, 1)])]),
            reelIndex: 0)
        let order = ["<Id>", "<EditRate>", "<IntrinsicDuration>",
                     "<EntryPoint>", "<Duration>", "<MarkerList>"]
        var cursor = xml.startIndex
        for element in order {
            guard let found = xml.range(of: element, range: cursor..<xml.endIndex) else {
                return XCTFail("\(element) missing or out of order")
            }
            cursor = found.upperBound
        }
    }

    /// RDD 52 §8.2: all Durations within a reel must be equal, so the marker
    /// asset takes the reel's duration — not one derived from the markers.
    func testDurationIsTheReelDurationNotTheMarkerSpan() {
        let comp = composition(reels: 1, duration: 14400)
        let xml = DCPPackageWriter.mainMarkersAsset(
            request: request(comp, markers: [0: set(comp.uuid, reel: 0, [(.ffoc, 1)])]),
            reelIndex: 0)
        XCTAssertTrue(xml.contains("<IntrinsicDuration>14400</IntrinsicDuration>"))
        XCTAssertTrue(xml.contains("<Duration>14400</Duration>"))
    }

    func testOffsetsAreSortedForReadability() {
        let comp = composition(reels: 1)
        let xml = DCPPackageWriter.mainMarkersAsset(
            request: request(comp, markers: [0: set(comp.uuid, reel: 0,
                                                    [(.ffec, 14112), (.ffoc, 1), (.ffmc, 192)])]),
            reelIndex: 0)
        let offsets = xml.components(separatedBy: "<Offset>")
            .dropFirst()
            .compactMap { Int($0.prefix(while: { $0.isNumber })) }
        XCTAssertEqual(offsets, offsets.sorted())
    }

    /// `Offset` is `xs:long` with `minInclusive 0`. A negative value would make
    /// the whole CPL invalid, so it is clamped rather than emitted.
    func testANegativeOffsetIsClampedRatherThanEmitted() {
        let comp = composition(reels: 1)
        var s = set(comp.uuid, reel: 0, [])
        s.markers = [DCPMarker(label: .ffoc, offsetEditUnits: -5)]
        let xml = DCPPackageWriter.mainMarkersAsset(request: request(comp, markers: [0: s]),
                                                    reelIndex: 0)
        // Assert on the Offset element, not on the whole document. A bare
        // `contains("-5")` also matches the random UUID in <Id>, which made
        // this test pass or fail depending on the draw — and an intermittent
        // test is worse than none, because it teaches you to re-run instead
        // of to look.
        XCTAssertTrue(xml.contains("<Offset>0</Offset>"))
        XCTAssertFalse(xml.contains("<Offset>-"),
                       "Offset is xs:long minInclusive 0 — a negative value invalidates the CPL")
    }

    func testAnnotationIsWrittenOnlyWhenPresent() {
        let comp = composition(reels: 1)
        var withNote = set(comp.uuid, reel: 0, [])
        withNote.markers = [DCPMarker(label: .ffoc, offsetEditUnits: 1, annotation: "head")]
        XCTAssertTrue(DCPPackageWriter.mainMarkersAsset(
            request: request(comp, markers: [0: withNote]), reelIndex: 0)
            .contains("<AnnotationText>head</AnnotationText>"))

        let plain = set(comp.uuid, reel: 0, [(.ffoc, 1)])
        XCTAssertFalse(DCPPackageWriter.mainMarkersAsset(
            request: request(comp, markers: [0: plain]), reelIndex: 0)
            .contains("<AnnotationText>"))
    }

    // MARK: InterOp

    /// InterOp's CPL declares a different marker scope URI and we have never
    /// shipped one carrying markers. Writing them would be inventing a
    /// delivery rather than reproducing one.
    func testInterOpGetsNoMarkers() {
        let comp = composition(reels: 1)
        let xml = DCPPackageWriter.mainMarkersAsset(
            request: request(comp, standard: .interop,
                             markers: [0: set(comp.uuid, reel: 0, [(.ffoc, 1)])]),
            reelIndex: 0)
        XCTAssertTrue(xml.isEmpty)
    }

    // MARK: Reading it back

    private func parse(_ xml: String) -> [DCPMarker]? {
        let doc = try! XMLDocument(xmlString: xml, options: [])
        return DCPPackageReader.parseMarkers(doc.rootElement()!)
    }

    func testRoundTripPreservesLabelsAndOffsets() {
        let comp = composition(reels: 1)
        let xml = DCPPackageWriter.mainMarkersAsset(
            request: request(comp, markers: [0: set(comp.uuid, reel: 0,
                                                    [(.ffoc, 1), (.ffmc, 192),
                                                     (.ffec, 14112), (.lfoc, 14399)])]),
            reelIndex: 0)
        guard let back = parse(xml) else { return XCTFail("nothing parsed back") }

        XCTAssertEqual(back.map(\.label), [.ffoc, .ffmc, .ffec, .lfoc])
        XCTAssertEqual(back.map(\.offsetEditUnits), [1, 192, 14112, 14399])
    }

    func testRoundTripPreservesAnnotations() {
        let comp = composition(reels: 1)
        var s = set(comp.uuid, reel: 0, [])
        s.markers = [DCPMarker(label: .ffec, offsetEditUnits: 100, annotation: "end credits")]
        let xml = DCPPackageWriter.mainMarkersAsset(request: request(comp, markers: [0: s]),
                                                    reelIndex: 0)
        XCTAssertEqual(parse(xml)?.first?.annotation, "end credits")
    }

    /// `Label` is `xs:string` with an open `scope`, so a third-party package
    /// may legally carry a private marker. Skipping it is right; refusing to
    /// open the DCP is not.
    func testAnUnknownLabelIsSkippedNotFatal() {
        let xml = """
        <MainMarkers>
          <Id>urn:uuid:00000000-0000-0000-0000-000000000001</Id>
          <EditRate>24 1</EditRate>
          <IntrinsicDuration>100</IntrinsicDuration>
          <MarkerList>
            <Marker><Label scope="http://example.com/private">WEIRD</Label><Offset>5</Offset></Marker>
            <Marker><Label>FFOC</Label><Offset>1</Offset></Marker>
          </MarkerList>
        </MainMarkers>
        """
        let back = parse(xml)
        XCTAssertEqual(back?.map(\.label), [.ffoc])
    }

    func testAnEmptyMarkerListReadsAsNoMarkers() {
        let xml = """
        <MainMarkers>
          <Id>urn:uuid:00000000-0000-0000-0000-000000000001</Id>
          <EditRate>24 1</EditRate>
          <IntrinsicDuration>100</IntrinsicDuration>
          <MarkerList/>
        </MainMarkers>
        """
        XCTAssertNil(parse(xml),
                     "an empty list must not present as a marker track with no markers")
    }

    func testALabelIsMatchedCaseInsensitively() {
        let xml = """
        <MainMarkers>
          <Id>urn:uuid:00000000-0000-0000-0000-000000000001</Id>
          <EditRate>24 1</EditRate>
          <IntrinsicDuration>100</IntrinsicDuration>
          <MarkerList>
            <Marker><Label>ffoc</Label><Offset>1</Offset></Marker>
          </MarkerList>
        </MainMarkers>
        """
        XCTAssertEqual(parse(xml)?.first?.label, .ffoc)
    }

    func testAMarkerWithNoOffsetIsSkipped() {
        let xml = """
        <MainMarkers>
          <Id>urn:uuid:00000000-0000-0000-0000-000000000001</Id>
          <EditRate>24 1</EditRate>
          <IntrinsicDuration>100</IntrinsicDuration>
          <MarkerList>
            <Marker><Label>FFOC</Label></Marker>
          </MarkerList>
        </MainMarkers>
        """
        XCTAssertNil(parse(xml), "Offset is required; a marker without one has no position")
    }

    // MARK: Where it lands in the reel

    /// The order that servers reject when it is wrong.
    func testMainMarkersPrecedesMainPictureInTheAssetList() throws {
        let comp = composition(reels: 1)
        var r = request(comp, markers: [0: set(comp.uuid, reel: 0, [(.ffoc, 1)])])
        r.mediaMode = .reference

        let cpl = DCPPackageWriter.buildCPL(request: r, cplName: "C",
                                            cplUUID: UUID(), subtitleRefs: [nil])
        guard let markers = cpl.range(of: "<MainMarkers>"),
              let picture = cpl.range(of: "<MainPicture>")
        else { return XCTFail("expected both assets in the reel") }
        XCTAssertLessThan(markers.lowerBound, picture.lowerBound,
                          "the ST 429-7 AssetList is an xs:sequence — MainMarkers comes first")
    }
}
