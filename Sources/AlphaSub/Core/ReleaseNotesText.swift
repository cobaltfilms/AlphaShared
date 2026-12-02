import Foundation

/// The inline text of release notes, as it may be shown.
///
/// Notes are feed data: an appcast's `notes`, the body of a GitHub release.
/// Whoever can edit either writes them, and the update window shows them
/// unasked. Markdown gives them emphasis, code spans and links — and a link is
/// the one part that does something: SwiftUI hands a clicked link to whatever
/// handles its scheme, under text that need not be the address.
/// "[What's new](smb://…)" mounts a share, "file:" opens what is at a path,
/// other schemes drive other applications.
///
/// Only an `https` link stays a link. Anything else keeps its text and does
/// nothing.
public enum ReleaseNotesText {

    /// May a link in release notes be followed? Only `https`, to a host, with
    /// no user or password in front of it.
    public static func allowsLink(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && !(url.host ?? "").isEmpty
            && url.user == nil && url.password == nil
    }

    /// One block of notes with its inline Markdown interpreted (emphasis,
    /// code spans, links), and every link `allowsLink` refuses made plain
    /// text. Text that is not valid Markdown is returned as it is.
    public static func inline(_ markdown: String) -> AttributedString {
        guard let text = try? AttributedString(
            markdown: markdown,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return AttributedString(markdown) }
        return text.transformingAttributes(\.link) { link in
            if let url = link.value, !allowsLink(url) { link.value = nil }
        }
    }
}
