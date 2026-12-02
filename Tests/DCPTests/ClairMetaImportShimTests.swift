import XCTest
@testable import AlphaSubDCPRead

// MARK: - Importing ClairMeta from a path with no space in it
//
// ClairMeta checks the CPL and the PKL against the SMPTE schemas, and both of
// those schemas `<xs:import>` xmldsig-core-schema.xsd by http URL. Offline,
// that import resolves only through an XML catalog, which ClairMeta hands to
// libxml2 by setting `XML_CATALOG_FILES` to a path derived from its own
// location.
//
// `XML_CATALOG_FILES` is a SPACE-SEPARATED LIST. The app installs its managed
// environment under `~/Library/Application Support/…`, so libxml2 split that
// path in two, found neither half, loaded no catalog, and fell back to
// fetching the schema over the network — which is blocked. `ds:Signature` then
// resolved to nothing and the schema failed to compile, which ClairMeta
// reported as:
//
//   CPL XML syntax and structure check.
//   Schema validation error : … The QName value
//   '{http://www.w3.org/2000/09/xmldsig#}Signature' does not resolve to
//   a(n) element declaration.
//
// Every CPL and every PKL, on every Mac — that directory always has a space —
// and phrased as though the *package* were malformed. A real 2K SMPTE feature
// that failed this way validates cleanly the moment the import path has no
// space in it, with no other change.
//
// Setting `XML_CATALOG_FILES` ourselves does not fix it: ClairMeta overwrites
// the variable for the duration of the validation. What we control is the path
// it derives that value from, and `__file__` is the sys.path entry a module was
// found under rather than its realpath — so importing through a space-free
// symlink is enough.

final class ClairMetaImportShimTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        // A space in the scratch path on purpose: it is the whole subject.
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("Import Shim \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// A package already reachable without a space needs no shim, and must not
    /// get one — an unnecessary PYTHONPATH entry shadows site-packages for no
    /// reason.
    func testNoShimWhenPathIsAlreadySpaceFree() {
        XCTAssertNil(DCPValidator.spaceFreeImportShim(
            forPackageAt: "/usr/local/lib/python3.12/site-packages/clairmeta"))
    }

    /// The failing case: a space in the path earns a shim.
    func testShimIsProducedForAPathContainingASpace() throws {
        let packageDir = scratch.appendingPathComponent("clairmeta", isDirectory: true)
        try FileManager.default.createDirectory(at: packageDir, withIntermediateDirectories: true)

        let shim = try XCTUnwrap(DCPValidator.spaceFreeImportShim(forPackageAt: packageDir.path))

        // The one property the whole fix rests on.
        XCTAssertFalse(shim.contains(" "), "shim path must not contain a space: \(shim)")

        // Python imports by directory name, so the link has to carry it.
        let link = URL(fileURLWithPath: shim).appendingPathComponent("clairmeta")
        let destination = try FileManager.default.destinationOfSymbolicLink(atPath: link.path)
        XCTAssertEqual(destination, packageDir.path)
    }

    /// The link must survive a ClairMeta reinstall that moved the package —
    /// a stale link pointing at a deleted venv would break every QC run, and
    /// silently, since the import would just fall through to site-packages.
    func testShimIsRepointedRatherThanLeftStale() throws {
        let first = scratch.appendingPathComponent("one/clairmeta", isDirectory: true)
        let second = scratch.appendingPathComponent("two/clairmeta", isDirectory: true)
        for dir in [first, second] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        _ = try XCTUnwrap(DCPValidator.spaceFreeImportShim(forPackageAt: first.path))
        let shim = try XCTUnwrap(DCPValidator.spaceFreeImportShim(forPackageAt: second.path))

        let link = URL(fileURLWithPath: shim).appendingPathComponent("clairmeta")
        let destination = try FileManager.default.destinationOfSymbolicLink(atPath: link.path)
        XCTAssertEqual(destination, second.path, "shim still points at the previous install")
    }
}
