import SwiftUI

// MARK: - A field name that explains itself on hover
//
// Both apps ask for values whose names are the industry's, not the operator's:
// FTR, F-185, INT, 51, MainPictureActiveArea. The name alone is only enough for
// someone who already knows the answer.
//
// The tooltip belongs to the NAME, not to the whole row. A `.help` on a
// `LabeledContent` fires wherever the pointer rests — over the value, over a
// checkbox, over empty space — which turns a form into a field of popups and
// makes the explanation feel like an accident. Hovering a label is a deliberate
// act: the reader is asking what this field is.

/// A form field's name, with an explanation shown on hover.
///
/// Pair it with `LabeledContent`'s explicit-label form:
/// ```swift
/// LabeledContent {
///     TextField("", text: $value).labelsHidden()
/// } label: {
///     FieldLabel("Territory", help: "The ISDCF territory this release is for…")
/// }
/// ```
public struct FieldLabel: View {
    private let title: String
    private let help: String?

    public init(_ title: String, help: String? = nil) {
        self.title = title
        self.help = help
    }

    public var body: some View {
        if let help {
            Text(title).help(help)
        } else {
            Text(title)
        }
    }
}

/// A labelled text field whose NAME carries the explanation.
///
/// The plain `TextField("Title", text:)` a Form draws has no label view of its
/// own to hang a tooltip on — `.help` on the field covers the whole row. This
/// keeps the same appearance and puts the explanation where it belongs.
public struct HelpTextField: View {
    private let title: String
    private let help: String?
    private let prompt: String?
    @Binding private var text: String

    public init(_ title: String, text: Binding<String>,
                prompt: String? = nil, help: String? = nil) {
        self.title = title
        self._text = text
        self.prompt = prompt
        self.help = help
    }

    public var body: some View {
        LabeledContent {
            TextField(title, text: $text, prompt: prompt.map { Text($0) })
                .labelsHidden()
                .multilineTextAlignment(.trailing)
        } label: {
            FieldLabel(title, help: help)
        }
    }
}
