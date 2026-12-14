import SwiftUI

struct PianoPlaylistPanel: View {
    @Environment(\.locale) private var locale
    let entries: [PianoPlaylist.Entry]
    let selectedID: PianoPlaylist.Entry.ID?
    @Binding var repeatMode: PianoPlaylist.RepeatMode
    @Binding var shuffle: Bool
    let onSelect: (PianoPlaylist.Entry) -> Void
    let onPlay: (PianoPlaylist.Entry) -> Void
    let onMove: (PianoPlaylist.Entry, Int) -> Void
    let onRemove: (PianoPlaylist.Entry) -> Void
    let onImport: () -> Void
    let onAddDemo: (PianoDemo) -> Void
    let closeSymbol: String
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Label("Playlist", systemImage: "music.note.list")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("playlist.heading")
                Spacer(minLength: 0)
                Menu {
                    Button("Import MIDI", systemImage: "folder", action: onImport)
                        .help(Text("Import MIDI"))
                    Menu("Demo pieces", systemImage: "music.note.list") {
                        ForEach(PianoDemo.repertoire) { demo in
                            let title = demo.displayTitle(in: locale)
                            Button(title) { onAddDemo(demo) }
                                .disabled(entries.contains { $0.id == demo.id })
                                .help(Text("Add \(title) to the playlist"))
                        }
                    }
                    .help(Text("Demo pieces"))
                } label: {
                    Image(systemName: "plus").frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(Text("Add to playlist"))
                .accessibilityIdentifier("playlist.add")
                .help(Text("Add to playlist"))

                Button(action: onClose) {
                    Image(systemName: closeSymbol).frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close playlist"))
                .accessibilityIdentifier("playlist.close")
                .help(Text("Close playlist"))
            }
            .padding(.leading, 16)
            HStack(spacing: 4) {
                modeButton("repeat", label: "Repeat all", active: repeatMode == .all, id: "repeat-all") {
                    repeatMode = repeatMode == .all ? .off : .all
                }
                modeButton("repeat.1", label: "Repeat one", active: repeatMode == .one, id: "repeat-one") {
                    repeatMode = repeatMode == .one ? .off : .one
                }
                modeButton("shuffle", label: "Shuffle", active: shuffle, id: "shuffle") {
                    shuffle.toggle()
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            Divider().overlay(.white.opacity(0.08))

            if entries.isEmpty {
                ContentUnavailableView("Playlist is empty", systemImage: "music.note.list")
                    .padding(.horizontal, 16)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            row(entry, index: index)
                        }
                    }
                    .padding(8)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.16)).allowsHitTesting(false) }
    }

    private func modeButton(_ symbol: String, label: LocalizedStringKey, active: Bool, id: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 36, height: 32)
                .background(.white.opacity(active ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 7))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("playlist." + id)
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(Text(label))
    }

    private func row(_ entry: PianoPlaylist.Entry, index: Int) -> some View {
        let isSelected = selectedID == entry.id
        return HStack(spacing: 0) {
            HStack(spacing: 8) {
                Group {
                    if isSelected {
                        Image(systemName: "play.fill").foregroundStyle(.tint)
                    } else {
                        Text((index + 1).formatted()).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .frame(width: 22)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: entry.title(in: locale))
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .lineLimit(2)
                    if let demo = entry.demo {
                        Text(verbatim: demo.displayComposer(in: locale))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { tap in
                switch tap {
                case .first: onPlay(entry)
                case .second: onSelect(entry)
                }
            })
            .focusable()
            .onKeyPress(.return) {
                onPlay(entry)
                return .handled
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("playlist.track." + entry.id)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction { onSelect(entry) }
            .accessibilityAction(named: Text("Play MIDI file")) { onPlay(entry) }
            #if os(macOS)
            .help(Text("Select this piece. Double-click to play it."))
            #else
            .help(Text("Select this piece."))
            #endif

            Menu {
                Button("Move up", systemImage: "arrow.up") { onMove(entry, -1) }
                    .disabled(index == 0)
                    .help(Text("Move up"))
                Button("Move down", systemImage: "arrow.down") { onMove(entry, 1) }
                    .disabled(index == entries.count - 1)
                    .help(Text("Move down"))
                Button("Remove from playlist", systemImage: "trash", role: .destructive) { onRemove(entry) }
                    .help(Text("Remove from playlist"))
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(Text("Edit playlist entry"))
            .accessibilityIdentifier("playlist.edit." + entry.id)
            .help(Text("Edit playlist entry"))
        }
        .background(.white.opacity(isSelected ? 0.095 : 0), in: RoundedRectangle(cornerRadius: 8))
    }
}
