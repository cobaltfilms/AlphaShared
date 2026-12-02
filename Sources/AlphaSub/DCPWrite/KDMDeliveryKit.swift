import Foundation

// MARK: - Turning a batch of KDMs into deliveries
//
// A KDM run produces files; a delivery is what a person sends to a cinema. The
// two are not the same shape. A CERTS folder arrives with one directory per
// screen, so the run writes one output directory per screen — and each of
// those directories is one email, to one booth, with that booth's keys and
// nothing else. Emailing every screen of every cinema in one message is how a
// projectionist ends up deleting the wrong attachment.
//
// This groups the run's output the way it will be sent. A KDM needs nothing
// alongside it — it carries its own signer chain, and a conformant media block
// anchors no trust to it (ISDCF Doc 5 Annex A, rule 19: N/A for the signing
// chain) — so a group is exactly its keys, and half of this industry still
// delivers that folder on a USB stick.

public enum KDMDeliveryKit {

    /// One cinema's worth of output: the folder it was written to, the KDMs in
    /// it, and the screens they were issued for.
    public struct Group: Sendable, Equatable {
        public let folder: URL
        public let kdms: [URL]
        /// The screens in this group, as the cinema named their certificates.
        public let screens: [String]

        public init(folder: URL, kdms: [URL], screens: [String]) {
            self.folder = folder
            self.kdms = kdms
            self.screens = screens
        }

        /// What to put on the email's subject line. The folder name is the
        /// cinema's own word for this screen and is what the recipient will
        /// recognise; a bare certificate filename is not.
        public var label: String {
            if screens.count == 1 { return screens[0] }
            return folder.lastPathComponent
        }
    }

    /// Groups a batch by the directory its KDMs landed in — which is the
    /// directory structure the cinema itself sent, mirrored.
    ///
    /// Failed recipients contribute nothing: there is no KDM to deliver, and a
    /// group that silently promised one would be worse than its absence.
    public static func groups(from outcomes: [DCPKDMGenerator.BatchOutcome]) -> [Group] {
        var order: [URL] = []
        var kdmsByFolder: [URL: [URL]] = [:]
        var screensByFolder: [URL: [String]] = [:]

        for outcome in outcomes where outcome.failure == nil {
            for url in outcome.written {
                let folder = url.deletingLastPathComponent()
                if kdmsByFolder[folder] == nil { order.append(folder) }
                kdmsByFolder[folder, default: []].append(url)
                let screen = screenName(for: outcome.target)
                if !(screensByFolder[folder] ?? []).contains(screen) {
                    screensByFolder[folder, default: []].append(screen)
                }
            }
        }
        return order.map {
            Group(folder: $0,
                  kdms: kdmsByFolder[$0] ?? [],
                  screens: screensByFolder[$0] ?? [])
        }
    }

    /// The screen, as the cinema named it: the certificate's own folder when
    /// there was one, otherwise the certificate file with its extension
    /// dropped. Never the normalised temporary copy — that is a UUID.
    static func screenName(for target: DCPKDMTargets.Target) -> String {
        if let folder = target.sourceFolder { return folder.lastPathComponent }
        return target.sourceFile.deletingPathExtension().lastPathComponent
    }
}
