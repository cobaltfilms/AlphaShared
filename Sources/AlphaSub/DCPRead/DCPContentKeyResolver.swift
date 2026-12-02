import Foundation
import AlphaSubDCPPlayback

// MARK: - Which content key a package actually uses
//
// Key files come from several places — the caller's chosen file, the files
// beside a package, every file in this Mac's keystore — and they can
// disagree: a KeyId is public (it is in the CPL), so anyone can hand an
// operator a key file naming it with another value. The lookup used to take
// the first bundle that answered, in directory order, so a foreign file that
// sorted first made a master undecryptable on that Mac and every KDM issued
// from the store carry a wrong key, silently (security review 2026-12-02,
// M-1).
//
// Now a KeyId with one value across every bundle resolves to it, as before.
// A KeyId with several values is settled by the package itself: AS-DCP
// encrypts a known check value ahead of every frame, and only the right key
// decrypts it. When no essence is at hand, or none of the values opens it,
// the KeyId is reported as a conflict and gets no key at all — the caller
// says so instead of guessing.

public enum DCPContentKeyResolver {

    public struct Resolution: Sendable, Equatable {
        /// One AES key per KeyId that could be settled.
        public var keys: [UUID: Data] = [:]
        /// KeyIds the bundles disagree about and the essence could not
        /// settle (none at hand, unreadable, or no candidate opened it).
        /// They have no entry in `keys`.
        public var conflicts: Set<UUID> = []
        /// KeyIds the bundles disagreed about that the essence settled.
        public var settledByEssence: Set<UUID> = []
        /// KeyIds no bundle holds.
        public var missing: Set<UUID> = []

        public init() {}
    }

    /// Resolves `needed` KeyIds against `bundles`. `essence` gives, per
    /// KeyId, the encrypted track files that use it — the only evidence that
    /// can tell a right key from a wrong one.
    public static func resolve(needed: Set<UUID>, bundles: [DCPKeyBundle],
                               essence: [UUID: [URL]] = [:]) -> Resolution {
        let candidates = candidateKeys(in: bundles)
        var result = Resolution()
        var heads: [URL: Data?] = [:]
        func head(_ url: URL) -> Data? {
            if let cached = heads[url] { return cached }
            let read = DCPEssenceDecryptor.firstEncryptedTripletHead(in: url)
            heads[url] = read
            return read
        }

        for kid in needed {
            let values = candidates[kid] ?? []
            switch values.count {
            case 0:
                result.missing.insert(kid)
            case 1:
                result.keys[kid] = values[0]
            default:
                let opening = values.filter { value in
                    for url in essence[kid] ?? [] {
                        guard let h = head(url),
                              let answer = DCPEssenceDecryptor.checkValueMatches(tripletHead: h, key: value)
                        else { continue }
                        return answer
                    }
                    return false
                }
                if opening.count == 1 {
                    result.keys[kid] = opening[0]
                    result.settledByEssence.insert(kid)
                } else {
                    result.conflicts.insert(kid)
                }
            }
        }
        return result
    }

    /// Resolves every KeyId the compositions reference, testing conflicting
    /// values against the assets' own files (`filePath`, as the package
    /// reader fills it).
    public static func resolve(for compositions: [DCPComposition],
                               bundles: [DCPKeyBundle]) -> Resolution {
        var needed: Set<UUID> = []
        var essence: [UUID: [URL]] = [:]
        for reel in compositions.flatMap(\.reels) {
            for asset in [reel.picture, reel.sound, reel.subtitle].compactMap({ $0 }) {
                guard let kid = asset.keyID else { continue }
                needed.insert(kid)
                if let path = asset.filePath {
                    let url = URL(fileURLWithPath: path)
                    if !(essence[kid] ?? []).contains(url) { essence[kid, default: []].append(url) }
                }
            }
        }
        return resolve(needed: needed, bundles: bundles, essence: essence)
    }

    /// The KeyIds `bundles` give more than one value.
    public static func conflictingKeyIDs(in bundles: [DCPKeyBundle]) -> Set<UUID> {
        Set(candidateKeys(in: bundles).filter { $0.value.count > 1 }.keys)
    }

    /// Every distinct key value per canonical KeyId, in first-seen order.
    /// Entries whose id or key is malformed are left out: a bundle built in
    /// code has not been through `validated()`.
    static func candidateKeys(in bundles: [DCPKeyBundle]) -> [UUID: [Data]] {
        var out: [UUID: [Data]] = [:]
        for bundle in bundles {
            for key in bundle.keys {
                guard let kid = DCPKeyBundle.canonicalUUID(key.keyID),
                      let value = DCPKeyBundle.hexToData(
                        key.keyHex.trimmingCharacters(in: .whitespacesAndNewlines)),
                      value.count == 16 else { continue }
                if !(out[kid] ?? []).contains(value) { out[kid, default: []].append(value) }
            }
        }
        return out
    }
}
