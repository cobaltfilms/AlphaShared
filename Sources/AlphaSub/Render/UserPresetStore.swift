import Foundation
import AlphaSubCore

// MARK: - User presets
//
// Custom presets are duplicated from builtins, live under the `.custom`
// platform group, and persist as JSON in Application Support. Builtins are
// immutable; only user presets can be renamed/edited/deleted.

public final class UserPresetStore: ObservableObject {
    public static let shared = UserPresetStore()

    @Published public private(set) var presets: [ExportPreset]

    private let fileURL: URL

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? AppPaths.applicationSupportDirectory
            .appendingPathComponent("presets", isDirectory: true)
            .appendingPathComponent("video-presets.json")
        if let data = try? Data(contentsOf: self.fileURL),
           let decoded = try? JSONDecoder().decode([ExportPreset].self, from: data) {
            presets = decoded
        } else {
            presets = []
        }
    }

    /// Duplicates any preset into an editable user copy.
    @discardableResult
    public func duplicate(_ preset: ExportPreset) -> ExportPreset {
        var copy = preset
        copy.id = UUID().uuidString
        copy.name = String(localized: "\(preset.name) Copy")
        copy.platform = .custom
        copy.isBuiltIn = false
        presets.append(copy)
        save()
        return copy
    }

    public func update(_ preset: ExportPreset) {
        guard let idx = presets.firstIndex(where: { $0.id == preset.id }) else { return }
        presets[idx] = preset
        save()
    }

    public func delete(id: String) {
        presets.removeAll { $0.id == id }
        save()
    }

    public func preset(id: String) -> ExportPreset? {
        presets.first { $0.id == id }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(presets).write(to: fileURL)
        } catch {
            // Non-fatal: presets stay in memory for the session.
        }
    }
}
