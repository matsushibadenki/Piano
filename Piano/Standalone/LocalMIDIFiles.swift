#if os(iOS)
import SwiftUI

struct LocalMIDIFiles: View {
    let onSelect: (URL) -> Void
    let onBrowse: () -> Void
    let onClose: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var files: [URL] = []
    @State private var loaded = false

    private nonisolated static let directory = URL.documentsDirectory.appending(path: "MIDI", directoryHint: .isDirectory)

    nonisolated static func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    var body: some View {
        NavigationStack {
            List {
                Button(action: onBrowse) {
                    Label("Browse Files", systemImage: "folder")
                }
                .accessibilityIdentifier("midi.browse")
                .help(Text("Browse Files"))

                ForEach(files, id: \.self) { url in
                    Button {
                        onSelect(url)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: url.deletingPathExtension().lastPathComponent)
                                .lineLimit(2)
                            let folder = url.deletingLastPathComponent().path(percentEncoded: false)
                            let root = Self.directory.path(percentEncoded: false)
                            if folder.hasPrefix(root + "/") {
                                Text(verbatim: String(folder.dropFirst(root.count + 1)))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(minHeight: 44)
                    }
                    .help(Text("Open \(url.lastPathComponent)"))
                }

                if loaded && files.isEmpty {
                    ContentUnavailableView("No local MIDI files", systemImage: "music.note",
                                           description: Text("In Files, copy MIDI files to Ongaku-Piano → MIDI."))
                }
            }
            .navigationTitle("Local MIDI files")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onClose)
                        .help(Text("Close local MIDI files"))
                }
            }
            .task(id: scenePhase) {
                if scenePhase == .active { await reload() }
            }
            .refreshable { await reload() }
        }
    }

    private func reload() async {
        let worker = Task.detached(priority: .userInitiated) { try Self.midiFiles() }
        let result = await withTaskCancellationHandler {
            try? await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled else { return }
        files = result ?? []
        loaded = true
    }

    private nonisolated static func midiFiles() throws -> [URL] {
        try prepareDirectory()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let entries = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var files: [URL] = []
        for case let url as URL in entries {
            try Task.checkCancellation()
            let values = try? url.resourceValues(forKeys: keys)
            if values?.isSymbolicLink == true {
                entries.skipDescendants()
                continue
            }
            guard values?.isRegularFile == true, ["mid", "midi"].contains(url.pathExtension.lowercased())
            else { continue }
            files.append(url)
        }
        return files.sorted {
            let order = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
            return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
        }
    }
}
#endif
