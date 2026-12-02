import XCTest
@testable import AlphaSubDCPRead

/// ASSETMAP paths stay inside the package (security review 2026-12-01, L5).
final class AssetMapContainmentTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("assetmap-paths-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    func testPathsThatLeaveThePackageAreDropped() throws {
        let root = dir.appendingPathComponent("PKG")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let ids = (0..<7).map { _ in UUID() }
        let paths = ["CPL_ok.xml", "sub/picture.mxf", "./sound.mxf",
                     "../outside.xml", "/etc/hosts", "sub/../../outside.xml", "file:///etc/hosts"]
        let assets = zip(ids, paths).map { id, path in
            "<Asset><Id>urn:uuid:\(id.uuidString.lowercased())</Id>"
                + "<ChunkList><Chunk><Path>\(path)</Path></Chunk></ChunkList></Asset>"
        }.joined()
        let map = """
        <?xml version="1.0" encoding="UTF-8"?>
        <AssetMap xmlns="http://www.smpte-ra.org/schemas/429-9/2007/AM"><AssetList>\(assets)</AssetList></AssetMap>
        """
        try Data(map.utf8).write(to: root.appendingPathComponent("ASSETMAP.xml"))

        let parsed = try DCPPackageReader.parseAssetMap(root: root)
        XCTAssertEqual(parsed[ids[0]], "CPL_ok.xml")
        XCTAssertEqual(parsed[ids[1]], "sub/picture.mxf")
        XCTAssertEqual(parsed[ids[2]], "./sound.mxf")
        for i in 3..<7 { XCTAssertNil(parsed[ids[i]], paths[i]) }
    }

    func testACPLOutsideThePackageIsNotRead() throws {
        let root = dir.appendingPathComponent("PKG")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cplID = UUID()
        try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <CompositionPlaylist xmlns="http://www.smpte-ra.org/schemas/429-7/2006/CPL">
          <Id>urn:uuid:\(cplID.uuidString.lowercased())</Id><ContentTitleText>Outside</ContentTitleText>
          <ReelList><Reel><Id>urn:uuid:\(UUID().uuidString.lowercased())</Id></Reel></ReelList>
        </CompositionPlaylist>
        """.utf8).write(to: dir.appendingPathComponent("outside.xml"))
        try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <AssetMap xmlns="http://www.smpte-ra.org/schemas/429-9/2007/AM"><AssetList>
        <Asset><Id>urn:uuid:\(cplID.uuidString.lowercased())</Id>
        <ChunkList><Chunk><Path>../outside.xml</Path></Chunk></ChunkList></Asset></AssetList></AssetMap>
        """.utf8).write(to: root.appendingPathComponent("ASSETMAP.xml"))

        XCTAssertThrowsError(try DCPPackageReader.read(packageURL: root)) {
            guard case DCPPackageReader.ReadError.noCPL = $0 else { return XCTFail("\($0)") }
        }
    }
}
