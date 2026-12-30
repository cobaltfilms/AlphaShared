// swift-tools-version: 5.10
import PackageDescription

// Everything both apps are built on: the data model, the format handlers, the
// DCP reader and writer, playback, rendering, colour, and the shared UI.
//
// Split out of the root package so AlphaSUB and AlphaDCP can eventually ship
// from separate repositories. The line is deliberate: this package knows
// nothing about either app, and nothing here may import AlphaSubApp,
// AlphaDCPApp, or any AlphaSUB-only module (AI, Transcription, Spelling,
// Collab). That direction is what makes the extraction possible at all.
//
// It also has NO external package dependencies, which is the payoff: building
// the DCP half needs neither the apps' dependencies nor the Swift 6.1 toolchain
// that mlx-swift-lm forces on them.

let package = Package(
    name: "AlphaShared",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ASDCPBridge", targets: ["ASDCPBridge"]),
        .library(name: "AlphaSubAudio", targets: ["AlphaSubAudio"]),
        .library(name: "AlphaSubColor", targets: ["AlphaSubColor"]),
        .library(name: "AlphaSubCore", targets: ["AlphaSubCore"]),
        .library(name: "AlphaSubDCPExport", targets: ["AlphaSubDCPExport"]),
        .library(name: "AlphaSubDCPNaming", targets: ["AlphaSubDCPNaming"]),
        .library(name: "AlphaSubDCPPlayback", targets: ["AlphaSubDCPPlayback"]),
        .library(name: "AlphaSubDCPRead", targets: ["AlphaSubDCPRead"]),
        .library(name: "AlphaSubDCPWrite", targets: ["AlphaSubDCPWrite"]),
        .library(name: "AlphaSubFormats", targets: ["AlphaSubFormats"]),
        .library(name: "AlphaSubJ2K", targets: ["AlphaSubJ2K"]),
        .library(name: "AlphaSubLanguage", targets: ["AlphaSubLanguage"]),
        .library(name: "AlphaSubProjectIO", targets: ["AlphaSubProjectIO"]),
        .library(name: "AlphaSubRender", targets: ["AlphaSubRender"]),
        .library(name: "AlphaSubScopes", targets: ["AlphaSubScopes"]),
        .library(name: "AlphaSubToolBinaries", targets: ["AlphaSubToolBinaries"]),
        .library(name: "AlphaSubUI", targets: ["AlphaSubUI"]),
        .library(name: "AlphaSubVideo", targets: ["AlphaSubVideo"]),
        .library(name: "AlphaSubVideoExport", targets: ["AlphaSubVideoExport"]),
        .library(name: "AlphaSubWaveform", targets: ["AlphaSubWaveform"]),
        .library(name: "DeckLinkBridge", targets: ["DeckLinkBridge"]),
        .library(name: "ObjCExceptionCatcher", targets: ["ObjCExceptionCatcher"]),
    ],

    // None. See the note above.
    dependencies: [],

    targets: [
        .target(
            name: "ObjCExceptionCatcher",
            path: "Sources/ObjCExceptionCatcher",
            publicHeadersPath: "include"
        ),
        .target(
            name: "AlphaSubCore",
            path: "Sources/AlphaSub/Core",
            resources: []
        ),
        .testTarget(
            name: "AlphaSubCoreTests",
            dependencies: ["AlphaSubCore"],
            path: "Tests/CoreTests"
        ),
        .target(
            name: "AlphaSubFormats",
            // ObjCExceptionCatcher: the Annotation Edit importer decodes an
            // NSKeyedArchiver file, which can raise on a malformed one.
            dependencies: ["AlphaSubCore", "AlphaSubLanguage", "ObjCExceptionCatcher"],
            path: "Sources/AlphaSub/Formats"
        ),
        .testTarget(
            name: "AlphaSubFormatsTests",
            dependencies: ["AlphaSubFormats", "AlphaSubLanguage"],
            path: "Tests/FormatTests",
            // Real-world subtitle samples are not distributed; the tests that
            // use them read ALPHASHARED_PRIVATE_SAMPLES and skip without it.
            exclude: ["Fixtures"]
        ),
        .target(
            name: "AlphaSubProjectIO",
            dependencies: ["AlphaSubCore"],
            path: "Sources/AlphaSub/ProjectIO",
            // See the note on AlphaSubColor. Clean today; the flag keeps it so.
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .target(
            name: "AlphaSubDCPNaming",
            dependencies: ["AlphaSubCore"],
            path: "Sources/AlphaSub/DCPNaming",
            resources: [
                .process("Resources")
            ]
        ),
        .target(
            name: "AlphaSubLanguage",
            dependencies: ["AlphaSubCore", "AlphaSubDCPNaming"],
            path: "Sources/AlphaSub/Language"
        ),
        .testTarget(
            name: "AlphaSubLanguageTests",
            dependencies: ["AlphaSubLanguage"],
            path: "Tests/LanguageTests"
        ),
        .target(
            name: "AlphaSubUI",
            dependencies: ["AlphaSubCore", "AlphaSubFormats", "AlphaSubLanguage",
                           "AlphaSubWaveform", "ObjCExceptionCatcher",
                           // The settings store persists a ColorRange, so the
                           // video-range preference is the same type the
                           // converters take rather than a Bool that has to be
                           // translated at every call site.
                           "AlphaSubColor",
                           // The viewer guides draw RP 218 action/title safe,
                           // and the scope panel is a viewer control too.
                           "AlphaSubScopes",
                           // DCPPictureHostView lives here so both apps show a
                           // DCP the same way. It existed as a byte-identical
                           // copy in each app target until it moved; the two
                           // neighbouring forks (TitlebarBadge, NewProjectSheet)
                           // show what happens when a copy is left to drift.
                           // No consumer pays for these: every target that
                           // links AlphaSubUI already links both.
                           "AlphaSubVideo", "AlphaSubDCPPlayback",
                           // The content-key store sheet and the key-file
                           // destination control both read DCPKeyBundle.
                           //
                           // Undeclared until now: the module happened to be
                           // built first, so the import resolved and nobody
                           // noticed. It is a race, not a rule — SwiftPM only
                           // orders what a target declares — and it finally
                           // lost, failing the RELEASE build alone with "no
                           // such module" in a file that had not been touched
                           // in weeks, while debug kept working.
                           "AlphaSubDCPRead"],
            path: "Sources/AlphaSub/UI"
        ),
        .target(
            name: "DeckLinkBridge",
            path: "Sources/DeckLinkBridge",
            publicHeadersPath: "include",
            cxxSettings: [
                // Blackmagic's SDK headers are NOT distributed with this package
                // (Vendor/DeckLinkSDK/README.md): this folder is empty in git.
                // `DeckLinkBridge.mm` guards the real implementation with
                // `#if __has_include(<DeckLinkAPI.h>)` and silently compiles a
                // no-op stub without it, so a missing header costs no build
                // error — it costs SDI output, in a shipped app. That happened
                // once already: every build for six days reported "no Blackmagic
                // Desktop Video" on a Mac that had it. A build that must have SDI
                // output copies the SDK here or passes `-Xcc -I<sdk>/Mac/include`
                // (an app's own `swift build` flag reaches this target too).
                .headerSearchPath("../../Vendor/DeckLinkSDK/include"),
            ],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedFramework("Foundation"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("Accelerate"),
            ]
        ),
        .target(
            name: "AlphaSubVideo",
            dependencies: ["AlphaSubCore", "DeckLinkBridge"],
            path: "Sources/AlphaSub/Video",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                // On-device OCR for on-screen text (forced-narrative) detection.
                .linkedFramework("Vision"),
            ]
        ),
        .target(
            name: "AlphaSubRender",
            dependencies: ["AlphaSubCore", "AlphaSubFormats", "AlphaSubUI", "AlphaSubVideo", "AlphaSubColor", "ObjCExceptionCatcher"],
            path: "Sources/AlphaSub/Render",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreImage"),
                .linkedFramework("VideoToolbox"),
            ]
        ),
        .target(
            name: "AlphaSubVideoExport",
            dependencies: ["AlphaSubCore", "AlphaSubUI", "AlphaSubRender",
                           "AlphaSubDCPExport", "AlphaSubDCPRead", "AlphaSubColor",
                           "AlphaSubDCPWrite", "AlphaSubDCPPlayback"],
            path: "Sources/AlphaSub/VideoExport"
        ),
        .target(
            name: "AlphaSubDCPExport",
            dependencies: ["AlphaSubCore", "AlphaSubRender", "AlphaSubColor",
                           "AlphaSubDCPRead", "AlphaSubDCPPlayback"],
            path: "Sources/AlphaSub/DCPExport"
        ),
        .testTarget(
            name: "AlphaSubRenderTests",
            dependencies: ["AlphaSubRender", "AlphaSubCore", "AlphaSubUI",
                           "AlphaSubColor", "AlphaSubVideoExport"],
            path: "Tests/RenderTests"
        ),
        .binaryTarget(
            name: "ASDCPLib",
            url: "https://github.com/cobaltfilms/AlphaSub/releases/download/vendor-asdcplib-20260906/ASDCPLib.xcframework.zip",
            checksum: "712f576e4f164f3aa89f196d85676a3b8b3860dae473bc53671125f0a92e7ef0"
        ),
        .target(
            name: "ASDCPBridge",
            dependencies: ["ASDCPLib"],
            path: "Sources/ASDCPBridge",
            publicHeadersPath: "include",
            // No header search paths: ASDCPLib carries both the asdcplib and
            // the OpenSSL headers, and these pointed into Vendor/, which a
            // package cannot reference once it lives in its own directory.

            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("xml2"),
            ]
        ),
        .target(
            name: "AlphaSubDCPRead",
            // ASDCPBridge for the immersive-audio probes: identifying an
            // Atmos or IAB track is READING, and the container is the only
            // thing that can answer authoritatively.
            dependencies: ["AlphaSubCore", "AlphaSubFormats", "AlphaSubLanguage", "AlphaSubDCPNaming", "AlphaSubDCPPlayback", "ASDCPBridge"],
            path: "Sources/AlphaSub/DCPRead",
            linkerSettings: [
                .linkedFramework("CryptoKit"),
            ]
        ),
        .target(
            name: "AlphaSubScopes",
            dependencies: [],
            path: "Sources/AlphaSub/Scopes",
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")],
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreVideo"),
            ]
        ),
        .testTarget(
            name: "AlphaSubScopesTests",
            dependencies: ["AlphaSubScopes"],
            path: "Tests/ScopeTests"
        ),
        .target(
            name: "AlphaSubJ2K",
            dependencies: ["AlphaSubCore", "AlphaSubColor"],
            path: "Sources/AlphaSub/J2K",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("VideoToolbox"),
            ]
        ),
        .testTarget(
            name: "AlphaSubJ2KTests",
            dependencies: ["AlphaSubJ2K", "AlphaSubColor", "AlphaSubCore", "AlphaSubDCPPlayback"],
            path: "Tests/J2KTests"
        ),
        .target(
            name: "AlphaSubDCPWrite",
            dependencies: ["AlphaSubDCPRead", "AlphaSubCore", "AlphaSubFormats", "AlphaSubLanguage", "AlphaSubDCPNaming", "AlphaSubJ2K", "AlphaSubColor", "ASDCPBridge"],
            path: "Sources/AlphaSub/DCPWrite",
            linkerSettings: [
                .linkedFramework("CryptoKit"),
            ]
        ),
        .testTarget(
            name: "AlphaSubDCPTests",
            // AlphaDCPValidation used to be here, so a written package could be
            // run through the app's own conformance engine. That test
            // (RoutedAudioPackageTests) now lives in AlphaDCPValidationTests on
            // the app side: this package cannot depend on an AlphaDCP module
            // without creating the cycle the split exists to prevent.
            dependencies: ["AlphaSubDCPRead", "AlphaSubDCPWrite", "AlphaSubCore", "AlphaSubFormats", "AlphaSubDCPPlayback", "AlphaSubJ2K", "ASDCPBridge"],
            path: "Tests/DCPTests"
        ),
        .target(
            name: "AlphaSubColor",
            dependencies: [],
            path: "Sources/AlphaSub/Color",
            // Strict concurrency, leaf-first. The package builds in Swift 5
            // mode with 39 `@unchecked Sendable` types, so turning this on
            // everywhere at once would be an unbounded change; the leaves are
            // dependency-free value code and cost nothing to make clean, and
            // each one that flips shrinks the eventual Swift 6 migration.
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")],
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreVideo"),
            ]
        ),
        .testTarget(
            name: "AlphaSubColorTests",
            dependencies: ["AlphaSubColor"],
            path: "Tests/ColorTests"
        ),
        .target(
            name: "AlphaSubDCPPlayback",
            dependencies: ["AlphaSubCore", "AlphaSubColor"],
            path: "Sources/AlphaSub/DCPPlayback",
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ImageIO"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Metal"),
            ]
        ),
        .testTarget(
            name: "AlphaSubDCPPlaybackTests",
            dependencies: ["AlphaSubDCPPlayback", "AlphaSubCore", "AlphaSubColor"],
            path: "Tests/DCPPlaybackTests"
        ),
        .target(
            name: "AlphaSubAudio",
            path: "Sources/AlphaSub/Audio",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("Accelerate"),
            ]
        ),
        .testTarget(
            name: "AlphaSubAudioTests",
            dependencies: ["AlphaSubAudio"],
            path: "Tests/AudioTests"
        ),
        .target(
            name: "AlphaSubWaveform",
            dependencies: ["AlphaSubCore", "AlphaSubAudio"],
            path: "Sources/AlphaSub/Waveform",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
            ]
        ),
        .testTarget(
            name: "AlphaSubWaveformTests",
            // ProjectIO: the spectrogram a project archive carries is what
            // the image code draws, so its crafted-archive tests live here.
            dependencies: ["AlphaSubWaveform", "AlphaSubProjectIO"],
            path: "Tests/WaveformTests"
        ),
        .testTarget(
            name: "AlphaSubUITests",
            dependencies: ["AlphaSubUI", "AlphaSubCore", "AlphaSubLanguage",
                           // DCPPictureHostView is tested with players made
                           // from a provider, with no file and no decoder.
                           "AlphaSubDCPPlayback"],
            path: "Tests/UITests"
        ),
        .testTarget(
            name: "AlphaSubVideoTests",
            dependencies: ["AlphaSubVideo", "AlphaSubCore"],
            path: "Tests/VideoTests"
        ),
        .target(
            name: "AlphaSubToolBinaries",
            dependencies: [],
            path: "Sources/AlphaSubToolBinaries",
            resources: [
                // Bundled ffmpeg/ffprobe: an LGPL build (--disable-gpl
                // --disable-nonfree), committed, made by
                // scripts/build-ffmpeg-lgpl.sh — see Resources/ffmpeg/README.md.
                // FFTool resolves the bundled copy first, then falls back to PATH.
                .copy("Resources/ffmpeg"),
                // Bundled asdcp-unwrap + asdcp-info (asdcplib CLI tools) so
                // ClairMeta can do DEEP subtitle-content inspection during DCP
                // QC. Self-contained (libcrypto embedded via @loader_path).
                // DCPValidator prepends this dir to the ClairMeta subprocess PATH.
                .copy("Resources/asdcp"),
                // Bundled grk_decompress (Grok JPEG2000, AGPL-3.0) + its dylib
                // closure (@loader_path), for real-time DCP playback without a
                // Homebrew install. Regenerate with scripts/build-grok.sh. Grok
                // is a SEPARATE subprocess binary — never linked into the app —
                // so the AGPL stays contained; its source offer ships in
                // Resources/grok/LICENSE-grok.txt. arm64 for now (Apple Silicon);
                // Intel falls back to the ffmpeg proxy.
                .copy("Resources/grok"),
            ]
        ),
    ],
    cxxLanguageStandard: .cxx14
)
