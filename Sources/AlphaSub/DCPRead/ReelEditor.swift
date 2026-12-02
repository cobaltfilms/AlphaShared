import Foundation

// MARK: - Pure reel/asset mutations
//
// The logic that mutates a DCPComposition's reel list (split, merge, move,
// remove, add, assign) is pure and lives here so it's unit-testable without
// pulling in SwiftUI/AppKit. The DCPAuthoringPanel's ReelEditorModel wraps
// these with @MainActor observable state and the probe plumbing.

public enum ReelEditor {

    /// Appends an empty reel.
    public static func addEmptyReel(_ composition: inout DCPComposition) {
        composition.reels.append(DCPReel(uuid: UUID()))
    }

    /// Appends a reel built from a probed MXF. The asset lands in its kind
    /// slot. Returns the new reel's index.
    @discardableResult
    public static func addReel(_ composition: inout DCPComposition,
                               from probe: MXFProbe.Result,
                               filePath: String) -> Int {
        var reel = DCPReel(uuid: probe.assetUUID ?? UUID())
        setAsset(&reel, kind: probe.kind,
                 asset: probe.assetRef(filePath: filePath))
        composition.reels.append(reel)
        // The first probed asset seeds the composition's edit rate when the
        // caller hasn't set one (a composition assembled from scratch).
        if composition.reels.count == 1, probe.editRateDen > 0 {
            composition.editRateNum = probe.editRateNum
            composition.editRateDen = probe.editRateDen
        }
        return composition.reels.count - 1
    }

    public static func removeReel(_ composition: inout DCPComposition, at index: Int) {
        guard composition.reels.indices.contains(index) else { return }
        composition.reels.remove(at: index)
    }

    /// Moves a reel by a signed delta (clamped; no-op out of bounds).
    public static func moveReel(_ composition: inout DCPComposition,
                                at index: Int, by delta: Int) {
        let target = index + delta
        guard composition.reels.indices.contains(index),
              composition.reels.indices.contains(target) else { return }
        composition.reels.swapAt(index, target)
    }

    /// Splits a reel into two at its midpoint. Each asset's `duration` is
    /// halved; the second reel gets the same asset UUIDs with an entryPoint
    /// shifted by the first half, so the writer emits two CPL reels covering
    /// consecutive frame ranges of the same physical MXFs.
    public static func splitReel(_ composition: inout DCPComposition, at index: Int) {
        guard composition.reels.indices.contains(index) else { return }
        let reel = composition.reels[index]
        let total = reel.durationEditUnits
        guard total >= 2 else { return }
        let firstHalf = total / 2
        let secondHalf = total - firstHalf
        var r1 = reel
        var r2 = DCPReel(uuid: UUID())
        for kind in [DCPAssetKind.picture, .sound, .subtitle] {
            guard var a = asset(reel, kind: kind) else { continue }
            a.duration = firstHalf
            setAsset(&r1, kind: kind, asset: a)
            a.entryPoint = a.entryPoint + firstHalf
            a.duration = secondHalf
            setAsset(&r2, kind: kind, asset: a)
        }
        composition.reels[index] = r1
        composition.reels.insert(r2, at: index + 1)
    }

    /// Merges reel `index` with the next reel. Empty slots in the first reel
    /// are filled from the next; assets with the same UUID across both reels
    /// have their durations summed. The next reel is removed.
    public static func mergeReel(_ composition: inout DCPComposition, at index: Int) {
        let next = index + 1
        guard composition.reels.indices.contains(next) else { return }
        var merged = composition.reels[index]
        let nextReel = composition.reels[next]
        for kind in [DCPAssetKind.picture, .sound, .subtitle] {
            let a = asset(merged, kind: kind)
            let b = asset(nextReel, kind: kind)
            if a == nil, let b {
                setAsset(&merged, kind: kind, asset: b)
            } else if var a, let b, a.uuid == b.uuid {
                a.duration += b.duration
                setAsset(&merged, kind: kind, asset: a)
            }
        }
        composition.reels[index] = merged
        composition.reels.remove(at: next)
    }

    /// Assigns (or replaces) an asset in a reel slot.
    public static func assignAsset(_ composition: inout DCPComposition,
                                   reelIndex: Int, kind: DCPAssetKind,
                                   asset: DCPAssetRef?) {
        guard composition.reels.indices.contains(reelIndex) else { return }
        setAsset(&composition.reels[reelIndex], kind: kind, asset: asset)
    }

    /// Clears an asset slot.
    public static func clearAsset(_ composition: inout DCPComposition,
                                  reelIndex: Int, kind: DCPAssetKind) {
        assignAsset(&composition, reelIndex: reelIndex, kind: kind, asset: nil)
    }

    // MARK: Slot helpers (shared with the sheet model)

    static func asset(_ reel: DCPReel, kind: DCPAssetKind) -> DCPAssetRef? {
        switch kind {
        case .picture: return reel.picture
        case .sound: return reel.sound
        case .subtitle: return reel.subtitle
        }
    }

    static func setAsset(_ reel: inout DCPReel, kind: DCPAssetKind, asset: DCPAssetRef?) {
        switch kind {
        case .picture: reel.picture = asset
        case .sound: reel.sound = asset
        case .subtitle: reel.subtitle = asset
        }
    }
}