import Foundation
import AlphaSubCore

// FCPXML (Final Cut Pro X XML) importer and exporter are implemented in
// FCPXMLFormat.swift. They were previously stubbed here; the stubs returned a
// phantom empty track and empty Data, which lied to callers. See
// FCPXMLFormat.swift for the real implementation.

// MARK: - Auto-registration in FormatRegistry

/// Call this once at app launch to register all built-in format handlers.
public func registerAllFormats() {
    let registry = FormatRegistry.shared

    // Importers
    registry.registerImporter(SRTImporter.self)
    registry.registerImporter(EBUSTLImporter.self)
    // Before TXT, whose sniffer takes anything that decodes as Latin-1.
    registry.registerImporter(PACImporter.self)
    registry.registerImporter(SCCImporter.self)
    registry.registerImporter(MCCImporter.self)
    registry.registerImporter(WebVTTImporter.self)
    registry.registerImporter(TTMLImporter.self)
    registry.registerImporter(ASSImporter.self)
    registry.registerImporter(TXTImporter.self)
    registry.registerImporter(AVIDImporter.self)
    registry.registerImporter(XLSXImporter.self)
    registry.registerImporter(PremiereImporter.self)
    registry.registerImporter(FCPXMLImporter.self)
    registry.registerImporter(DCPSMPTEImporter.self)
    registry.registerImporter(DCPInterOpImporter.self)
    registry.registerImporter(AnnotationEditImporter.self)

    // Exporters
    registry.registerExporter(SRTExporter.self)
    registry.registerExporter(EBUSTLExporter.self)
    registry.registerExporter(PACExporter.self)
    registry.registerExporter(SCCExporter.self)
    registry.registerExporter(MCCExporter.self)
    registry.registerExporter(WebVTTExporter.self)
    registry.registerExporter(TTMLExporter.self)
    registry.registerExporter(NetflixTTMLExporter.self)
    registry.registerExporter(AmazonTTMLExporter.self)
    registry.registerExporter(ITunesTTMLExporter.self)
    registry.registerExporter(DaVinciTTMLExporter.self)
    registry.registerExporter(ASSExporter.self)
    registry.registerExporter(TXTExporter.self)
    registry.registerExporter(AVIDExporter.self)
    registry.registerExporter(XLSXExporter.self)
    registry.registerExporter(DOCXExporter.self)
    registry.registerExporter(PremiereExporter.self)
    registry.registerExporter(FCPXMLExporter.self)
    registry.registerExporter(DCPSMPTEExporter.self)
    registry.registerExporter(DCPInterOpExporter.self)
}