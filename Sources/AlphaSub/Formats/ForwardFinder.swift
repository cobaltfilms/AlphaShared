import Foundation

/// The next `target` at or after a position, for a scan that only moves
/// forward through `text`.
///
/// Searching `text[i...]` afresh at every opener made a line of unclosed
/// openers quadratic: 80 000 `{` without a `}` took a minute in the ASS
/// importer, and `<` without `>` did the same in SRT and WebVTT (security
/// review 2026-12-02, L-1). This remembers its last answer — a closer found
/// at `c` is still the next one from any position up to `c`, and none found
/// from `f` means none from anywhere after — so each character is searched
/// once in all.
struct ForwardFinder {
    let text: String
    let target: Character
    private var searchedFrom: String.Index?
    private var found: String.Index?

    init(_ text: String, _ target: Character) {
        self.text = text
        self.target = target
    }

    mutating func next(from i: String.Index) -> String.Index? {
        if let from = searchedFrom, from <= i {
            guard let found else { return nil }
            if found >= i { return found }
        }
        searchedFrom = i
        found = text[i...].firstIndex(of: target)
        return found
    }
}
