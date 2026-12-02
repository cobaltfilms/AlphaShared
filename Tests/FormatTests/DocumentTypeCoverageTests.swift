import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// Guards the coupling between the file extensions declared in the app bundle's
/// `Info.plist` (CFBundleDocumentTypes / UTImportedTypeDeclarations, which make
/// AlphaSub appear in Finder's "Open With" menu) and the formats the app can
/// actually import. If an extension is advertised to Launch Services but no
/// importer claims it, the user would pick AlphaSub and get "Unsupported file".
final class DocumentTypeCoverageTests: XCTestCase {

    /// Every non-`xml` filename extension declared in the Info.plist subtitle
    /// document types. `.xml` is handled separately: it is shared by several
    /// importers (TTML / DCP / Premiere) and resolved by content sniffing, not
    /// by a single extension owner.
    private let declaredSubtitleExtensions = [
        "srt", "vtt", "ass", "ssa", "scc", "stl", "ttml", "dfxp", "itt", "fcpxml", "mvtt",
    ]

    func testDeclaredExtensionsAreImportable() {
        registerAllFormats()
        let registry = FormatRegistry.shared
        for ext in declaredSubtitleExtensions {
            XCTAssertNotNil(
                registry.importer(forFileExtension: ext),
                "Info.plist advertises .\(ext) in \"Open With\" but no importer claims it — opening such a file would fail with \"Unsupported file\"."
            )
        }
    }

    /// The bare `.xml` case (DCP SMPTE / InterOp, Premiere xmeml, TTML) must be
    /// claimed by at least one importer so the router classifies it as a
    /// subtitle rather than falling through to \"unknown\".
    func testXMLIsImportable() {
        registerAllFormats()
        XCTAssertNotNil(
            FormatRegistry.shared.importer(forFileExtension: "xml"),
            "No importer claims .xml — DCP/Premiere/TTML XML files declared in Info.plist would not open."
        )
    }
}
