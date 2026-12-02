/// Resources-only target: ships the bundled command-line tool directories
/// (asdcp, grok, ffmpeg) in the `AlphaSub_AlphaSubToolBinaries` resource
/// bundle, so multiple app targets can depend on the same declaration
/// instead of duplicating it. SwiftPM requires at least one source file.
public enum ToolBinaries {}
