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
// Now every value at hand is tested against the package itself whenever the
// package can answer: AS-DCP encrypts a known check value ahead of every
// frame, and only the right key decrypts it. That holds for a lone value too —
// a foreign key left after the genuine file was deleted is not used if it
// does not open the package. When the essence cannot answer (track file
// missing, unreadable, or no encrypted triplet within its first
// `DCPEssenceDecryptor.defaultScanLimit` KLV items), one value is used as
// before and several are reported as a conflict — never picked by order.
//
// What the essence can and cannot say (review of M-1, round 2): a package is
// not authenticated, so "this value does not open this package" is a fact
// about that package only. A crafted package reusing a title's public KeyId
// with essence under another key makes the genuine value fail; so does one
// flipped bit in a track file. Nothing here therefore calls a key file wrong
// in general or advises deleting it, and nothing is remembered across reads:
// a file is named as not opening a package only when ANOTHER value opened the
// same track file, and only in that read's result, beside the package it is
// about.

public enum DCPContentKeyResolver {

    /// One KeyId and one value for it.
    public struct Candidate: Sendable, Hashable {
        public let keyID: UUID
        public let value: Data
        public init(keyID: UUID, value: Data) {
            self.keyID = keyID
            self.value = value
        }
    }

    /// Where candidate keys come from.
    public struct Source: Sendable {
        public var candidates: [Candidate]
        /// The key file, when there is one — named back to the caller when
        /// its value does not open a package another value opens, or when it
        /// takes part in a conflict — in that read's result only.
        public var url: URL?
        /// False for keys salvaged from a file the reader refuses (one
        /// poisoned before the fix): they are used only where the essence
        /// confirms them, never untested.
        public var trusted: Bool

        public init(bundle: DCPKeyBundle, url: URL? = nil) {
            self.candidates = DCPContentKeyResolver.candidates(in: bundle)
            self.url = url
            self.trusted = true
        }

        public init(salvaged candidates: [Candidate], from url: URL) {
            self.candidates = candidates
            self.url = url
            self.trusted = false
        }
    }

    /// Which key files' values opened a package's track file for one KeyId,
    /// and which did not — while the other did. Says nothing about the files
    /// for any other package.
    public struct Disagreement: Sendable, Equatable {
        public var opening: Set<URL> = []
        public var notOpening: Set<URL> = []
        public init() {}
    }

    public struct Resolution: Sendable, Equatable {
        /// One AES key per KeyId that could be settled.
        public var keys: [UUID: Data] = [:]
        /// KeyIds the key files disagree about that the essence could not
        /// settle. They have no entry in `keys`.
        public var conflicts: Set<UUID> = []
        /// KeyIds whose every value at hand was tested against the essence
        /// and none opened it: the package or its keys do not match. No file
        /// is blamed. They have no entry in `keys`.
        public var noValueOpens: Set<UUID> = []
        /// KeyIds the key files disagreed about that the essence settled.
        public var settledByEssence: Set<UUID> = []
        /// KeyIds no key file holds.
        public var missing: Set<UUID> = []
        /// KeyIds whose essence could not answer — no track file, unreadable,
        /// or no encrypted triplet within the scan limit.
        public var essenceUnavailable: Set<UUID> = []
        /// For KeyIds the key files disagreed about where one value opened the
        /// package's track file: the files holding that value and the files
        /// holding a value that did not. About this package only.
        public var disagreements: [UUID: Disagreement] = [:]
        /// Key files taking part in a conflict left unsettled.
        public var filesInConflict: Set<URL> = []

        public init() {}
    }

    /// Resolves `needed` KeyIds against `bundles` (no file names known).
    public static func resolve(needed: Set<UUID>, bundles: [DCPKeyBundle],
                               essence: [UUID: [URL]] = [:]) -> Resolution {
        resolve(needed: needed, sources: bundles.map { Source(bundle: $0) }, essence: essence)
    }

    /// Resolves `needed` KeyIds against `sources`. `essence` gives, per KeyId,
    /// the encrypted track files that use it — the only evidence that can
    /// tell a right key from a wrong one.
    public static func resolve(needed: Set<UUID>, sources: [Source],
                               essence: [UUID: [URL]] = [:]) -> Resolution {
        struct Value { var data: Data; var files: Set<URL> = []; var trusted = false }
        var byKeyID: [UUID: [Value]] = [:]
        for source in sources {
            for candidate in source.candidates where needed.contains(candidate.keyID) {
                var values = byKeyID[candidate.keyID] ?? []
                let index = values.firstIndex { $0.data == candidate.value } ?? {
                    values.append(Value(data: candidate.value))
                    return values.count - 1
                }()
                if let url = source.url { values[index].files.insert(url) }
                values[index].trusted = values[index].trusted || source.trusted
                byKeyID[candidate.keyID] = values
            }
        }

        var heads: [URL: Data?] = [:]
        func head(_ url: URL) -> Data? {
            if let cached = heads[url] { return cached }
            let read = DCPEssenceDecryptor.firstEncryptedTripletHead(in: url)
            heads[url] = read
            return read
        }
        func test(_ kid: UUID, _ value: Data) -> Bool? {
            for url in essence[kid] ?? [] {
                guard let h = head(url),
                      let answer = DCPEssenceDecryptor.checkValueMatches(tripletHead: h, key: value)
                else { continue }
                return answer
            }
            return nil
        }

        var result = Resolution()
        for kid in needed {
            let values = byKeyID[kid] ?? []
            guard !values.isEmpty else {
                result.missing.insert(kid)
                continue
            }
            let verdicts = values.map { test(kid, $0.data) }
            let opening = values.indices.filter { verdicts[$0] == true }
            if opening.count == 1 {
                result.keys[kid] = values[opening[0]].data
                if values.count > 1 {
                    result.settledByEssence.insert(kid)
                    var disagreement = Disagreement()
                    disagreement.opening = values[opening[0]].files
                    for i in values.indices where verdicts[i] == false {
                        disagreement.notOpening.formUnion(values[i].files)
                    }
                    result.disagreements[kid] = disagreement
                }
                continue
            }
            if opening.count > 1 {
                result.conflicts.insert(kid)
                values.forEach { result.filesInConflict.formUnion($0.files) }
                continue
            }
            let untested = values.indices.filter { verdicts[$0] == nil }
            if untested.isEmpty {
                result.noValueOpens.insert(kid)
                continue
            }
            // The essence could not answer: one trusted value is used as it
            // always was; a salvaged value never is (alone, it is as good as
            // missing); several values are a conflict.
            result.essenceUnavailable.insert(kid)
            let trusted = untested.filter { values[$0].trusted }
            if trusted.count == 1 {
                result.keys[kid] = values[trusted[0]].data
            } else if trusted.isEmpty && untested.count == 1 {
                result.missing.insert(kid)
            } else {
                result.conflicts.insert(kid)
                untested.forEach { result.filesInConflict.formUnion(values[$0].files) }
            }
        }
        return result
    }

    /// Resolves every KeyId the compositions reference, testing values against
    /// the assets' own files (`filePath`, as the package reader fills it).
    public static func resolve(for compositions: [DCPComposition], sources: [Source]) -> Resolution {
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
        return resolve(needed: needed, sources: sources, essence: essence)
    }

    public static func resolve(for compositions: [DCPComposition],
                               bundles: [DCPKeyBundle]) -> Resolution {
        resolve(for: compositions, sources: bundles.map { Source(bundle: $0) })
    }

    /// Every keystore file as a source: readable files with their keys,
    /// refused ones with the keys that can be salvaged from them (untrusted).
    public static func keystoreSources() -> [Source] {
        DCPKeyBundle.keystoreContents().compactMap { file in
            if let bundle = file.bundle { return Source(bundle: bundle, url: file.url) }
            let salvaged = DCPKeyBundle.salvagedKeys(from: file.url)
            return salvaged.isEmpty ? nil : Source(salvaged: salvaged, from: file.url)
        }
    }

    /// The KeyIds `bundles` give more than one value.
    public static func conflictingKeyIDs(in bundles: [DCPKeyBundle]) -> Set<UUID> {
        Set(candidateKeys(in: bundles).filter { $0.value.count > 1 }.keys)
    }

    /// Every distinct key value per canonical KeyId, in first-seen order.
    static func candidateKeys(in bundles: [DCPKeyBundle]) -> [UUID: [Data]] {
        var out: [UUID: [Data]] = [:]
        for candidate in bundles.flatMap(candidates(in:)) where
            !(out[candidate.keyID] ?? []).contains(candidate.value) {
            out[candidate.keyID, default: []].append(candidate.value)
        }
        return out
    }

    /// A bundle's keys as candidates. Entries whose id or key is malformed
    /// are left out: a bundle built in code has not been through
    /// `validated()`.
    static func candidates(in bundle: DCPKeyBundle) -> [Candidate] {
        bundle.keys.compactMap { key in
            guard let kid = DCPKeyBundle.canonicalUUID(key.keyID),
                  let value = DCPKeyBundle.hexToData(key.keyHex.trimmingCharacters(in: .whitespacesAndNewlines)),
                  value.count == 16 else { return nil }
            return Candidate(keyID: kid, value: value)
        }
    }
}
