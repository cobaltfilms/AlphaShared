import SwiftUI
import AlphaSubCore
import AlphaSubDCPRead

// MARK: - Where an encrypted export leaves its keys
//
// A key file beside the package travels WITH the package: onto the drive that
// goes to the lab, into the courier's hands, wherever the DCP goes. That is
// exactly right when you are handing over a package someone must be able to
// unlock, and exactly wrong when you are not. Houses differ, and the ones that
// keep keys in a vault folder were copying the file by hand after every export.
//
// Sticky in UserDefaults rather than stored per project: it describes how this
// workstation works, not what this delivery is.

@MainActor
public final class DCPKeyFileSettings: ObservableObject {

    public static let shared = DCPKeyFileSettings()

    private enum Key {
        static let beside = "alphadcp.keys.besidePackage"
        static let folderPath = "alphadcp.keys.folderPath"
        static let useFolder = "alphadcp.keys.useFolder"
        static let easyDCP = "alphadcp.keys.alsoEasyDCP"
    }

    private let defaults: UserDefaults

    /// Write `<package>.dcpdig` next to the package folder.
    @Published public var besidePackage: Bool {
        didSet { defaults.set(besidePackage, forKey: Key.beside) }
    }

    /// Also write it into `folderPath`.
    @Published public var usesFolder: Bool {
        didSet { defaults.set(usesFolder, forKey: Key.useFolder) }
    }

    /// The vault folder. Kept even while `usesFolder` is off, so turning the
    /// option back on does not ask for the folder again.
    @Published public var folderPath: String {
        didSet { defaults.set(folderPath, forKey: Key.folderPath) }
    }

    /// Write a second copy in Fraunhofer's namespace at the same time, so a
    /// package handed to an easyDCP house needs no conversion step.
    @Published public var alsoEasyDCPCompatible: Bool {
        didSet { defaults.set(alsoEasyDCPCompatible, forKey: Key.easyDCP) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        besidePackage = defaults.object(forKey: Key.beside) as? Bool ?? true
        usesFolder = defaults.bool(forKey: Key.useFolder)
        folderPath = defaults.string(forKey: Key.folderPath) ?? ""
        alsoEasyDCPCompatible = defaults.bool(forKey: Key.easyDCP)
    }

    /// What the writer takes.
    ///
    /// The keystore copy is not represented here: it is written unconditionally
    /// (see `DCPKeyBundle.write`), because an operator choosing where the
    /// delivery copy goes is not asking to be left with no copy at all.
    public var destinations: DCPKeyBundle.DigestDestinations {
        DCPKeyBundle.DigestDestinations(
            besidePackage: besidePackage,
            folder: (usesFolder && !folderPath.isEmpty)
                ? URL(fileURLWithPath: folderPath, isDirectory: true) : nil,
            alsoEasyDCPCompatible: alsoEasyDCPCompatible)
    }

    /// True when the operator has turned off every delivery destination. The
    /// keys still reach the keystore, but nothing travels with the package —
    /// worth saying out loud rather than leaving them to discover it.
    public var writesNoDeliveryCopy: Bool {
        !besidePackage && !(usesFolder && !folderPath.isEmpty)
    }
}

// MARK: - The control

/// Key-file destinations, shown where encryption is chosen.
public struct DCPKeyFileDestinationsView: View {
    @ObservedObject private var settings: DCPKeyFileSettings

    public init(settings: DCPKeyFileSettings = .shared) {
        self.settings = settings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $settings.besidePackage) {
                FieldLabel(String(localized: "Key file beside the package"),
                           help: String(localized: "Writes <package>.dcpdig next to the DCP folder — never inside it. This is the copy that travels with the package to whoever must unlock it."))
            }
            Toggle(isOn: $settings.usesFolder) {
                FieldLabel(String(localized: "Key file in a folder"),
                           help: String(localized: "Also writes the key file into a folder of your choosing — a vault that does not travel with the delivery drive."))
            }
            if settings.usesFolder {
                HStack(spacing: 6) {
                    Text(settings.folderPath.isEmpty
                         ? String(localized: "No folder chosen")
                         : (settings.folderPath as NSString).abbreviatingWithTildeInPath)
                        .font(.caption)
                        .foregroundStyle(settings.folderPath.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button(String(localized: "Choose…")) { chooseFolder() }
                        .controlSize(.small)
                }
                .padding(.leading, 20)
            }
            Toggle(isOn: $settings.alsoEasyDCPCompatible) {
                FieldLabel(String(localized: "Also write an easyDCP-compatible copy"),
                           help: String(localized: "Writes a second file in Fraunhofer's namespace as <package>-easyDCP.dcpdig, beside each copy above, so a house running easyDCP can load it directly. The name differs so the two can never be confused."))
            }
            if settings.writesNoDeliveryCopy {
                Label(String(localized: "No key file will travel with this package. The keys are still saved in this Mac's key store, so KDMs can be issued here — but nowhere else."),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose where key files are kept.")
        if panel.runModal() == .OK, let url = panel.url {
            settings.folderPath = url.path
        }
    }
}
