// Re-export the DCP naming target so existing `import AlphaSubLanguage` call
// sites keep seeing ISDCFLanguageTable / DCPSchemaVersion unchanged after the
// move to AlphaSubDCPNaming.
@_exported import AlphaSubDCPNaming
