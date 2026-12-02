//
//  ContentKeyStoreSheet.swift
//
//  What is in this Mac's content-key store, and how to get rid of it.
//
//  In AlphaSubUI because the store is a property of the MACHINE, not of
//  either app: both write to it and both read from it, and a window that
//  lists it belongs wherever both can reach.
//
//  The store existed from the beginning and had no UI at all. That is a poor
//  arrangement for a folder of plaintext AES keys: the only way to learn it was
//  there was to move a key file away from a package, find that the package
//  still opened, and go looking. Anything holding keys should be able to say so.
//
//  Deliberately not called a "manager". It lists, it reveals, it removes — and
//  removing is the one genuinely dangerous action in the app, because a content
//  key that exists nowhere else makes its DCP unopenable by anyone, forever. No
//  KDM can be issued without it and no amount of access to the package can
//  recover it. So removal asks first, and says exactly that.
//

import SwiftUI
import AppKit
import AlphaSubDCPRead

public struct ContentKeyStoreSheet: View {

    public init() {}

    @Environment(\.dismiss) private var dismiss

    /// One stored file. Held as a snapshot rather than re-read per redraw: the
    /// list is small, and re-parsing every digest on every SwiftUI update would
    /// be reading AES keys off disk dozens of times a second.
    struct Entry: Identifiable {
        let id = UUID()
        let url: URL
        let packageName: String
        let contentTitle: String
        let keyCount: Int
        let modified: Date?
        /// Why the file was refused. A refused file is still listed, so it
        /// can be seen and deleted; keys salvaged from it are used only where
        /// a package's essence confirms them.
        let refusal: String?
        let salvagedKeys: Int
        /// How many of its keys another stored file contradicts. Stated, not
        /// judged: which value opens a package is that package's business,
        /// and a package is no authority on a key file (review of M-1).
        let conflicts: Int
    }

    @State private var entries: [Entry] = []
    @State private var pendingRemoval: Entry?

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if entries.isEmpty {
                empty
            } else {
                list
            }
            Divider()
            footer
        }
        .frame(minWidth: 620, minHeight: 380)
        .onAppear(perform: reload)
        .alert("Delete these content keys?", isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { entry in
            Button("Delete", role: .destructive) { remove(entry) }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: { entry in
            // The only irreversible action in the app, stated as such. If the
            // copy beside the package is also gone, this is the last one.
            Text("\(entry.packageName)\n\nIf no other copy of these keys exists, the DCP they belong to can never be unlocked again — no KDM can be issued for it, by anyone. Check that the .dcpdig beside the package is still there first.")
        }
    }

    // MARK: Pieces

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Content Key Store").font(.title3.weight(.semibold))
            Text("AlphaDCP keeps a copy of the content keys of every DCP it has encrypted or unlocked on this Mac, so a lost key file never makes a package unopenable. It is why a package still opens here after its .dcpdig has been moved away — on any other machine it would not.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "key.slash")
                .font(.largeTitle)
                .foregroundStyle(.tertiary)
            Text("No content keys are stored on this Mac.")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        List(entries) { entry in
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: entry.refusal == nil ? "key.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(entry.refusal == nil ? .orange : .red)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.packageName)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(detail(entry))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let refusal = entry.refusal {
                        Group {
                            Text(refusal)
                            if entry.salvagedKeys > 0 {
                                Text("Its keys are used only where a package's own essence confirms them.")
                            } else {
                                Text("None of its keys is used.")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    if entry.conflicts > 0 {
                        Text("Another stored key file gives \(String(entry.conflicts)) of these keys a different value. When a package uses them, only the value that opens its track files is used.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
                    .buttonStyle(.borderless)
                Button(role: .destructive) { pendingRemoval = entry } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete these keys from this Mac")
            }
            .padding(.vertical, 4)
        }
        .listStyle(.inset)
    }

    private var footer: some View {
        HStack {
            Button("Reveal Store in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([DCPKeyBundle.keystoreDirectory])
            }
            Spacer()
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(16)
    }

    private func detail(_ entry: Entry) -> String {
        var parts: [String] = entry.refusal == nil ? ["\(entry.keyCount) key(s)"] : []
        if !entry.contentTitle.isEmpty, entry.contentTitle != entry.packageName {
            parts.append(entry.contentTitle)
        }
        if let date = entry.modified {
            parts.append(DateFormatter.localizedString(from: date,
                                                       dateStyle: .medium, timeStyle: .short))
        }
        parts.append(entry.url.lastPathComponent)
        return parts.joined(separator: " · ")
    }

    // MARK: Contents

    /// Every key file in the store, refused ones included — see
    /// `DCPKeyBundle.keystoreContents()`.
    private func reload() {
        entries = DCPKeyBundle.keystoreContents().map { file in
            Entry(url: file.url,
                  packageName: file.packageName,
                  contentTitle: file.bundle?.contentTitle ?? "",
                  keyCount: file.bundle?.keys.count ?? 0,
                  modified: file.modified,
                  refusal: file.refusal,
                  salvagedKeys: file.salvagedKeyCount,
                  conflicts: file.conflictingKeyIDs.count)
        }
    }

    private func remove(_ entry: Entry) {
        try? DCPKeyBundle.removeStoredFile(at: entry.url)
        pendingRemoval = nil
        reload()
    }
}
