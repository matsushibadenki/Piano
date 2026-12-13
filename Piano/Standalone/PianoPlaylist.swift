import Foundation

struct PianoPlaylist: Codable, Sendable {
    enum RepeatMode: String, Sendable {
        case off, all, one
    }

    struct PlaybackOrder {
        private var played: Set<Entry.ID> = []

        mutating func next(in playlist: PianoPlaylist, after id: Entry.ID,
                           repeatMode: RepeatMode, shuffle: Bool) -> Entry? {
            let entries = playlist.entries
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
            if repeatMode == .one { return entries[index] }
            if !shuffle {
                let next = entries.index(after: index)
                if next < entries.endIndex { return entries[next] }
                return repeatMode == .all ? entries.first : nil
            }

            played.insert(id)
            let remaining = entries.filter { !played.contains($0.id) }
            if let next = remaining.randomElement() { return next }
            guard repeatMode == .all else { return nil }
            played.removeAll()
            return entries.filter { $0.id != id }.randomElement() ?? entries.first
        }
    }

    struct Entry: Codable, Identifiable, Sendable {
        let id: String
        let fileName: String?

        init(demo: PianoDemo) {
            id = demo.id
            fileName = nil
        }

        init(file: MIDIFile) {
            id = UUID().uuidString
            fileName = file.name
        }

        var demo: PianoDemo? {
            guard fileName == nil else { return nil }
            return PianoDemo.repertoire.first { $0.id == id }
        }

        var importedURL: URL? {
            guard fileName != nil, let uuid = UUID(uuidString: id) else { return nil }
            return URL.applicationSupportDirectory.appending(path: "Ongaku-Piano/Playlist", directoryHint: .isDirectory)
                .appending(path: uuid.uuidString + ".mid", directoryHint: .notDirectory)
        }

        var url: URL? { demo?.url ?? importedURL }

        func title(in locale: Locale) -> String {
            demo?.displayTitle(in: locale) ?? fileName ?? id
        }

        func store(_ data: Data) throws {
            guard let importedURL else { return }
            try FileManager.default.createDirectory(at: importedURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: importedURL, options: .atomic)
        }

        func discardCopy() {
            if let importedURL { try? FileManager.default.removeItem(at: importedURL) }
        }
    }

    static let storageKey = "pianoPlaylist"
    private(set) var entries: [Entry] = []

    init(defaults: UserDefaults) {
        if let data = defaults.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode(Self.self, from: data) {
            entries = saved.entries.filter { $0.demo != nil || $0.importedURL != nil }
        }
    }

    func contains(_ id: Entry.ID) -> Bool {
        entries.contains { $0.id == id }
    }

    mutating func add(_ entry: Entry) {
        if !contains(entry.id) { entries.append(entry) }
    }

    mutating func remove(_ entry: Entry) {
        entries.removeAll { $0.id == entry.id }
    }

    mutating func move(_ entry: Entry, by offset: Int) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }),
              entries.indices.contains(index + offset) else { return }
        entries.swapAt(index, index + offset)
    }
}
