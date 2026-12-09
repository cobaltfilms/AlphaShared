import XCTest
import CryptoKit
import AlphaSubCore
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// A copy-mode export of a track file placed from the Bin: the ref carries no
/// hash, and the PKL beside the MXF does. Reading a 60 GB picture over a share
/// just to learn that hash made an export sit for minutes at 0 % with nothing
/// written — so the sibling PKL is believed when it matches, and only then.
final class SiblingPackingListHashTests: XCTestCase {
    private var dir: URL!
    private let assetID = UUID()
    private let payload = Data((0..<4096).map { UInt8($0 % 251) })
    private let claimed = "Q0xBSU1FRC1CWS1USEUtUEtMLWZha2U="

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sibling-pkl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    /// Writes the track file, then a PKL listing it (so the PKL is the newer).
    @discardableResult
    private func makeSource(size: Int? = nil, id: UUID? = nil) throws -> URL {
        let src = dir.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        let mxf = src.appendingPathComponent("AUDIO_test.mxf")
        try payload.write(to: mxf)
        let pkl = """
            <?xml version="1.0" encoding="UTF-8"?>
            <PackingList xmlns="http://www.smpte-ra.org/schemas/429-8/2007/PKL">
              <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id>
              <AssetList>
                <Asset>
                  <Id>urn:uuid:\((id ?? assetID).uuidString.lowercased())</Id>
                  <Hash>\(claimed)</Hash>
                  <Size>\(size ?? payload.count)</Size>
                  <Type>application/mxf</Type>
                </Asset>
              </AssetList>
            </PackingList>
            """
        try Data(pkl.utf8).write(to: src.appendingPathComponent("PKL_test.xml"))
        return mxf
    }

    private func backdate(_ url: URL, by seconds: TimeInterval) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-seconds)], ofItemAtPath: url.path)
    }

    func testMatchingPKLGivesItsHash() throws {
        let mxf = try makeSource()
        XCTAssertEqual(DCPPackageReader.siblingPackingListHash(forAsset: assetID, file: mxf), claimed)
    }

    func testDifferentSizeIsNotBelieved() throws {
        let mxf = try makeSource(size: 4095)
        XCTAssertNil(DCPPackageReader.siblingPackingListHash(forAsset: assetID, file: mxf))
    }

    func testOtherAssetIsNotBelieved() throws {
        let mxf = try makeSource(id: UUID())
        XCTAssertNil(DCPPackageReader.siblingPackingListHash(forAsset: assetID, file: mxf))
    }

    func testFileWrittenAfterThePKLIsNotBelieved() throws {
        let mxf = try makeSource()
        try backdate(mxf.deletingLastPathComponent().appendingPathComponent("PKL_test.xml"), by: 60)
        XCTAssertNil(DCPPackageReader.siblingPackingListHash(forAsset: assetID, file: mxf))
    }

    // MARK: Through the writer

    private func copyRequest(sound mxf: URL) -> DCPPackageWriter.Request {
        var snd = DCPAssetRef(uuid: assetID, kind: .sound, editRateNum: 24,
                              intrinsicDuration: 24, duration: 24)
        snd.filePath = mxf.path
        XCTAssertNil(snd.hashB64, "a Bin asset has no hash")
        var ov = DCPComposition(standard: .smpte, title: "SiblingHash",
                                editRateNum: 24, editRateDen: 1)
        ov.reels = [DCPReel(sound: snd)]
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [Subtitle(startTime: Timecode.fromSeconds(0.2, frameRate: .fps24),
                                    endTime: Timecode.fromSeconds(0.8, frameRate: .fps24),
                                    textBlocks: [TextBlock(plainText: "x")])]
        return DCPPackageWriter.Request(
            packageName: "SiblingHash_TST_SMPTE_OV",
            contentKind: "test", standard: .smpte,
            sourceComposition: ov,
            mediaMode: .copy,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "SiblingHash_TST_SMPTE_OV", reels: [DCPPackageWriter.ReelSubtitles(track: track)])],
            frameRate: .fps24)
    }

    private func writtenPKL(_ request: DCPPackageWriter.Request) throws -> String {
        let out = dir.appendingPathComponent("out-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let result = try DCPPackageWriter.write(request, into: out)
        let names = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let pkl = try XCTUnwrap(names.first { $0.hasSuffix("_PKL.xml") })
        return try String(contentsOf: result.packageURL.appendingPathComponent(pkl), encoding: .utf8)
    }

    func testCopyReusesTheSiblingHash() throws {
        let mxf = try makeSource()
        XCTAssertTrue(try writtenPKL(copyRequest(sound: mxf)).contains("<Hash>\(claimed)</Hash>"))
    }

    func testCopyHashesWhenThePKLIsStale() throws {
        let mxf = try makeSource()
        try backdate(mxf.deletingLastPathComponent().appendingPathComponent("PKL_test.xml"), by: 60)
        let real = Data(Insecure.SHA1.hash(data: payload)).base64EncodedString()
        let pkl = try writtenPKL(copyRequest(sound: mxf))
        XCTAssertTrue(pkl.contains("<Hash>\(real)</Hash>"), "a stale PKL must not be believed")
        XCTAssertFalse(pkl.contains(claimed))
    }
}
