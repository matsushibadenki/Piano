import CoreMIDI
import SwiftUI
import UniformTypeIdentifiers

@main
struct PianoApp: App {
    var body: some Scene {
        #if os(macOS)
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Ongaku-Piano"
        Window(Text(verbatim: name), id: "instrument") {
            PianoView()
                .frame(minWidth: 640, minHeight: 420)
                .background(InstrumentWindow())
        }
        .defaultSize(width: 960, height: 720)
        .windowResizability(.contentSize)
        #else
        WindowGroup { PianoView() }
        #endif
    }
}

struct PianoView: View {
    @StateObject private var audio = PianoAudio()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @AppStorage("pianoLanguage") private var language = PianoLanguage.system
    @State private var midi = MIDIInput()
    @State private var performance = PianoPerformance()
    @State private var octave = 4
    @AppStorage(PianoToneComparison.storageKey) private var toneArchive = Data()
    @State private var tone = PianoToneComparison(defaults: .standard)
    @State private var parameterTab = ParameterTab.player
    @State private var filePlayer = MIDIFilePlayer()
    @State private var midiFile: MIDIFile?
    @State private var midiHands = MIDIFile.HandSelection()
    @State private var playbackSpeed = MIDIFile.Speed.normal
    @State private var editingMIDITracks = false
    @State private var showingTranscription = false
    @State private var selectedDemo: PianoDemo?
    @AppStorage(PianoPlaylist.storageKey) private var playlistArchive = Data()
    @State private var playlist = PianoPlaylist(defaults: .standard)
    @State private var selectedPlaylistID: PianoPlaylist.Entry.ID?
    @State private var playlistOrder = PianoPlaylist.PlaybackOrder()
    @AppStorage("pianoPlaylistRepeatMode") private var playlistRepeatMode = PianoPlaylist.RepeatMode.off
    @AppStorage("pianoPlaylistShuffle") private var playlistShuffle = false
    @AppStorage("pianoPlaylistExpanded") private var playlistExpanded = true
    @State private var showingCompactPlaylist = false
    @State private var scrubPosition: TimeInterval?
    @State private var importingFile = false
    @State private var importKind = FileKind.midi
    @State private var addingMIDIToPlaylist = false
    #if os(iOS)
    @State private var choosingLocalMIDI = false
    @State private var browseAfterLocalMIDI = false
    #endif
    @State private var midiImportFailed = false
    @State private var importTask: Task<Void, Never>?
    @State private var presetToSave: PianoTonePreset?
    @State private var presetFilename = ""
    @State private var savingPreset = false
    @State private var pendingPreset: PianoTonePreset?
    @State private var confirmingPreset = false
    @State private var confirmingToneReset = false
    @State private var presetError: PresetError?
    @State private var wavTask: Task<Void, Never>?
    @State private var temporaryWAV: URL?
    @State private var savingWAV = false
    @State private var wavExportFailed = false
    @State private var wavFailureMessage: LocalizedStringKey = "Check that enough storage is available and try again."
    @State private var info = false
    @State private var visibleNotes = 14
    var playsAudio = true

    private let brass = Color(red: 0.94, green: 0.75, blue: 0.47)

    private var instrumentLayout: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 32)
            let compact = proxy.size.height < 460
            let wide = width >= 540
            let gap: CGFloat = compact ? 4 : 8
            let fullHeight = max(54, min(154, proxy.size.height * 0.18, width * 0.18))
            #if os(iOS)
            let editHeight = max(78, min(212, proxy.size.height * 0.23))
            #else
            let editHeight = fullHeight
            #endif
            let transportRows: CGFloat = width >= 830 ? 0 : width >= 570 ? 1 : 2
            #if os(macOS)
            let extraTransportHeight: CGFloat = transportRows > 0 ? 32 + (transportRows - 1) * 46 : 0
            #else
            let extraTransportHeight = transportRows * 46
            #endif
            VStack(spacing: gap) {
                TabStrip(selection: $parameterTab, showsIcons: width >= 480, brass: brass) { tab in
                    if !performance.pressed.isEmpty { releaseKeys() }
                    audio.setMonitoring(tab == .monitor)
                }
                retryAudio
                // Keep the controls mounted and retain independent scroll positions.
                // Only the visible page may handle input or run its timers.
                ZStack {
                    playerPage(width: width)
                        .modifier(TabVisibility(selection: $parameterTab, tab: .player))

                    let available = proxy.size.height - editHeight - 144 - extraTransportHeight
                    editor(.piano, width: width, height: available)
                        .modifier(TabVisibility(selection: $parameterTab, tab: .piano))
                    editor(.effects, width: width, height: available)
                        .modifier(TabVisibility(selection: $parameterTab, tab: .effects))

                    SignalMonitorPanel(audio: audio, compact: compact)
                        .modifier(TabVisibility(selection: $parameterTab, tab: .monitor))
                }
                playerTransport(width: width)
                #if os(iOS)
                KeyboardDeck(selection: $parameterTab, fullHeight: fullHeight, editHeight: editHeight,
                             full: keyboard(layout: .full, showLabels: wide, miniature: true),
                             expanded: keyboard(layout: KeyboardLayout(octave: octave, whiteCount: wide ? 14 : 7),
                                                showLabels: true))
                #else
                keyboard(layout: .full, showLabels: true, miniature: true)
                    .frame(height: fullHeight)
                #endif
            }
            .padding(.horizontal, 16)
            .padding(.vertical, compact ? 4 : 8)
            .onChange(of: wide, initial: true) { _, newValue in
                releaseKeys()
                visibleNotes = newValue ? 14 : 7
                octave = min(octave, maximumOctave)
            }
        }
    }

    private var currentPieceTitle: String? {
        selectedDemo?.displayTitle(in: language.locale) ?? midiFile?.name
    }

    @ViewBuilder
    private func playerPage(width: CGFloat) -> some View {
        let wide = width >= 600
        let showSidebar = wide && playlistExpanded
        if !wide && showingCompactPlaylist {
            playlistPanel { showingCompactPlaylist = false }
        } else {
            HStack(spacing: 8) {
                ConcertStage(title: currentPieceTitle).modifier(PianoReveal())
                    .overlay(alignment: .topTrailing) {
                        if !showSidebar {
                            iconButton(wide ? "sidebar.right" : "music.note.list", label: "Open playlist") {
                                if wide { playlistExpanded = true }
                                else { showingCompactPlaylist = true }
                            }
                            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
                            .padding(8)
                            .accessibilityIdentifier("playlist.open")
                        }
                    }
                if showSidebar {
                    playlistPanel(closeSymbol: "sidebar.right") { playlistExpanded = false }
                        .frame(width: min(320, max(250, width * 0.33)))
                }
            }
        }
    }

    private func playlistPanel(closeSymbol: String = "xmark", onClose: @escaping () -> Void) -> some View {
        PianoPlaylistPanel(entries: playlist.entries, selectedID: selectedPlaylistID,
                           repeatMode: $playlistRepeatMode, shuffle: $playlistShuffle, onSelect: { entry in
            if selectedPlaylistID != entry.id { playlistOrder = .init() }
            selectPlaylistEntry(entry)
        }, onPlay: { entry in
            playlistOrder = .init()
            selectPlaylistEntry(entry, autoplay: true)
        }, onMove: { entry, offset in
            playlist.move(entry, by: offset)
            savePlaylist()
        }, onRemove: { entry in
            playlist.remove(entry)
            if selectedPlaylistID == entry.id { selectedPlaylistID = nil }
            savePlaylist()
            Task.detached(priority: .utility) { entry.discardCopy() }
        }, onImport: { showMIDIFilePicker(addToPlaylist: true) }, onAddDemo: { demo in
            playlist.add(PianoPlaylist.Entry(demo: demo))
            savePlaylist()
        }, closeSymbol: closeSymbol, onClose: onClose)
    }

    #if os(iOS)
    private struct KeyboardDeck: View {
        @Binding var selection: ParameterTab
        let fullHeight: CGFloat
        let editHeight: CGFloat
        let full: KeyboardView
        let expanded: KeyboardView

        var body: some View {
            let editing = selection == .piano || selection == .effects
            ZStack(alignment: .bottom) {
                full.frame(height: fullHeight)
                    .opacity(editing ? 0 : 1)
                    .allowsHitTesting(!editing)
                    .accessibilityHidden(editing)
                expanded.id(expanded.layout.white)
                    .frame(height: editHeight)
                    .opacity(editing ? 1 : 0)
                    .allowsHitTesting(editing)
                    .accessibilityHidden(!editing)
            }
            .frame(height: editing ? editHeight : fullHeight, alignment: .bottom)
        }
    }
    #endif

    private func editor(_ tab: ParameterTab, width: CGFloat, height: CGFloat) -> some View {
        ScrollView {
            VStack(spacing: Self.panelGap) {
                editorHeader(width: width)
                performanceStrip(width: width)
                toneControls(tab, width: width, height: height)
                if tab == .piano { keyLevelPanel }
            }
            .frame(width: width)
            .padding(.bottom, 4)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func editorHeader(width: CGFloat) -> some View {
        let stack = width < 550
        let layout = stack ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            concertSelector
            HStack(spacing: 4) {
                toneSelection
                Spacer(minLength: 0)
                iconButton("arrow.counterclockwise", label: "Reset parameters") { confirmingToneReset = true }
                languageMenu
                iconButton("info.circle", label: "Playing the piano") { info = true }
            }
        }
    }

    private func performanceStrip(width: CGFloat) -> some View {
        let layout = width < 760 ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 16))
        return layout {
            keyboardControls
            pedalControls
        }
    }

    @ViewBuilder
    private func playerTransport(width: CGFloat) -> some View {
        if width >= 830 {
            HStack(spacing: 8) {
                midiFileButton.frame(width: min(230, width * 0.24))
                transcriptionButton
                demoMenu
                playButton
                midiTransport(midiFile)
                midiHandControls(midiFile)
                speedMenu
            }
        } else {
            VStack(spacing: 2) {
                HStack(spacing: 8) {
                    midiFileButton
                    transcriptionButton
                    demoMenu
                    playButton
                    if width >= 570 { midiHandControls(midiFile) }
                    speedMenu
                }
                midiTransport(midiFile)
                if width < 570 { midiHandControls(midiFile) }
            }
        }
    }

    private var midiFileButton: some View {
        Button { showMIDIFilePicker() } label: {
            HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(brass)
                Group {
                    if let currentPieceTitle { Text(verbatim: currentPieceTitle) }
                    else { Text("Open MIDI file") }
                }
                .lineLimit(1)
                .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .font(.system(size: 14, weight: .medium, design: .rounded))
            .frame(height: 44)
            .padding(.horizontal, 10)
            .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
        }
        .buttonStyle(PianoButtonStyle())
        .accessibilityIdentifier("midi.open")
        .accessibilityLabel(Text("Open MIDI file"))
        .accessibilityValue(Text(verbatim: currentPieceTitle ?? ""))
        .help(Text("Open MIDI file"))
    }

    private var transcriptionButton: some View {
        iconButton("waveform", label: "Audio to MIDI") { showingTranscription = true }
            .accessibilityIdentifier("midi.transcription")
    }

    private var demoMenu: some View {
        Menu {
            ForEach(PianoDemo.repertoire) { demo in
                let title = demo.displayTitle(in: language.locale)
                Button {
                    selectDemo(demo)
                } label: {
                    Text(verbatim: title)
                }
                .accessibilityIdentifier("demo." + demo.id)
                .help(Text("Play \(title)"))
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "music.quarternote.3").font(.body.weight(.medium))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(brass)
        .accessibilityLabel(Text("Demo pieces"))
        .accessibilityIdentifier("midi.demos")
        .help(Text("Demo pieces"))
    }

    private func selectDemo(_ demo: PianoDemo) {
        guard let url = demo.url else {
            midiImportFailed = true
            return
        }
        importFile(url, kind: .midi, demo: demo, autoplay: true)
    }

    private func selectPlaylistEntry(_ entry: PianoPlaylist.Entry, autoplay: Bool = false) {
        if selectedPlaylistID == entry.id, let midiFile {
            if autoplay {
                importTask?.cancel()
                importTask = nil
                stopFilePlayback()
                play(midiFile)
            }
            return
        }
        guard let url = entry.url else {
            midiImportFailed = true
            return
        }
        importFile(url, kind: .midi, demo: entry.demo, entry: entry, autoplay: autoplay)
    }

    private func savePlaylist() {
        if let archive = try? JSONEncoder().encode(playlist) { playlistArchive = archive }
    }

    private var speedMenu: some View {
        Menu {
            Picker("Playback speed", selection: Binding(get: { playbackSpeed }, set: setPlaybackSpeed)) {
                ForEach(MIDIFile.Speed.allCases, id: \.self) { speed in
                    Text(speedTitle(speed)).tag(speed)
                        .help(Text("Playback speed: \(speedTitle(speed))"))
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text(speedTitle(playbackSpeed)).monospacedDigit()
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 12, weight: .semibold))
            .frame(minWidth: 48, minHeight: 30)
            .padding(.horizontal, 6)
            .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(brass)
        .accessibilityLabel(Text("Playback speed"))
        .accessibilityValue(Text(speedTitle(playbackSpeed)))
        .help(Text("Playback speed"))
    }

    private func speedTitle(_ speed: MIDIFile.Speed) -> String {
        speed.rawValue.formatted(.number.precision(.fractionLength(1)).locale(language.locale)) + "×"
    }

    private func setPlaybackSpeed(_ speed: MIDIFile.Speed) {
        guard speed != playbackSpeed else { return }
        let position = filePlayer.currentPosition
        playbackSpeed = speed
        if let midiFile, filePlayer.playing {
            seek(midiFile, to: position)
        }
    }

    private var playButton: some View {
        let playing = filePlayer.playing
        let label: LocalizedStringKey = playing ? "Stop MIDI playback" : "Play MIDI file"
        return Button {
            if playing {
                importTask?.cancel()
                importTask = nil
                stopFilePlayback()
            } else if let midiFile {
                playlistOrder = .init()
                play(midiFile)
            } else if let entry = playlistShuffle ? playlist.entries.randomElement() : playlist.entries.first {
                playlistOrder = .init()
                selectPlaylistEntry(entry, autoplay: true)
            }
        } label: {
            Image(systemName: playing ? "stop.fill" : "play.fill")
                .font(.system(size: 16, weight: .regular))
                .offset(x: playing ? 0 : 2)
        }
        .buttonStyle(PlaybackDialStyle(playing: playing, preparing: filePlayer.preparing, accent: brass))
        .disabled(!playing && (!audio.ready || (midiFile == nil && playlist.entries.isEmpty) || importTask != nil))
        .accessibilityLabel(Text(label))
        .help(Text(label))
    }

    private func play(_ file: MIDIFile) {
        filePlayer.play(file, selection: midiHands, speed: playbackSpeed, prepare: prepareFile,
                        receive: receiveFileEvent, finished: { finishPlayback(of: file) })
    }

    private func finishPlayback(of file: MIDIFile) {
        releaseFileInput()
        guard filePlayer.position >= file.duration, importTask == nil,
              let selectedPlaylistID,
              let next = playlistOrder.next(in: playlist, after: selectedPlaylistID,
                                            repeatMode: playlistRepeatMode, shuffle: playlistShuffle) else { return }
        selectPlaylistEntry(next, autoplay: true)
    }

    var body: some View {
        fileDialogs
            #if os(iOS)
            .sheet(isPresented: $choosingLocalMIDI, onDismiss: {
                if browseAfterLocalMIDI {
                    browseAfterLocalMIDI = false
                    chooseFile(.midi)
                }
            }) {
                LocalMIDIFiles { url in
                    choosingLocalMIDI = false
                    importFile(url, kind: .midi, addToPlaylist: addingMIDIToPlaylist)
                } onBrowse: {
                    browseAfterLocalMIDI = true
                    choosingLocalMIDI = false
                } onClose: {
                    choosingLocalMIDI = false
                }
            }
            #endif
            .sheet(isPresented: $showingTranscription) {
                AudioTranscriptionView { file in
                    importTask?.cancel()
                    importTask = nil
                    loadMIDI(file)
                    if audio.ready { play(file) }
                } onAdd: { result in
                    let entry = PianoPlaylist.Entry(file: result.file)
                    try await Task.detached(priority: .utility) { try entry.store(result.data) }.value
                    playlist.add(entry)
                    savePlaylist()
                }
            }
            .sheet(isPresented: $editingMIDITracks) {
                if let midiFile { midiTrackAssignments(midiFile) }
            }
            .alert("Playing the piano", isPresented: $info) {
                Button("OK", role: .cancel) {}
                    .help(Text("Close this message"))
            } message: {
            #if os(macOS)
                Text("Click or drag across any of the 88 keys. Drag a sound knob up or down to adjust it. Double-click it to reset. Use the damper slider and soft pedal to shape the sound.")
            #else
                Text("Touch several keys to play a chord. Use the arrows to change octaves and the slider to set hammer velocity. Use the damper slider to control how long released notes ring. Use the soft pedal for a gentler tone on the next notes. Drag the sound knobs vertically to adjust them.")
            #endif
            }
            .environment(\.locale, language.locale)
    }

    private var instrument: some View {
        instrumentLayout
            .background {
                LinearGradient(colors: [Color(white: 0.13), Color(white: 0.065)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .ignoresSafeArea()
            }
            .preferredColorScheme(.dark)
            .tint(brass)
            .task {
                #if os(iOS)
                try? LocalMIDIFiles.prepareDirectory()
                #endif
                guard playsAudio else { return }
                audio.applyTone(tone.current)
                if midiFile == nil, let firstEntry = playlist.entries.first {
                    selectPlaylistEntry(firstEntry)
                }
                midi.start(receive: receiveMIDI) { source in
                    performance.disconnect(source, send: audio.send)
                }
                if phase == .active { audio.start(damper: performance.damper) }
            }
            .onChange(of: toneArchive) { _, archive in
                guard let restored = try? JSONDecoder().decode(PianoToneComparison.self, from: archive),
                      restored != tone else { return }
                tone = restored
                audio.applyTone(tone.current)
            }
            .onChange(of: playlistShuffle) { playlistOrder = .init() }
            .onChange(of: performance.pedal) { _, _ in audio.send(.damper(performance.damper)) }
            .onChange(of: performance.livePedals, initial: true) { _, pedals in
                audio.setLivePedals(pedals)
            }
            .onDisappear {
                importTask?.cancel()
                importTask = nil
                wavTask?.cancel()
                if !savingWAV { discardTemporaryWAV() }
                stopFilePlayback()
                midi.stop()
                performance.resetInputs()
                audio.send(.allOff)
                audio.setMonitoring(false)
                audio.stop()
            }
            .onChange(of: phase) { _, value in
                if value == .active {
                    if playsAudio { audio.start(damper: performance.damper) }
                } else {
                    releaseKeys()
                #if os(iOS)
                    if value == .background {
                        stopFilePlayback()
                        performance.resetInputs()
                        audio.send(.allOff)
                        audio.stop()
                    }
                #endif
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange)
                .receive(on: RunLoop.main)) { _ in
                guard playsAudio else { return }
            #if os(iOS)
                guard phase == .active else { return }
            #endif
                if filePlayer.playing { stopFilePlayback() }
                performance.clearKeys()
                audio.send(.allOff)
                audio.send(.damper(performance.damper))
                audio.send(.sostenuto(performance.sostenuto, capture: false))
                audio.start(damper: performance.damper)
            }
    }

    private var fileDialogs: some View {
        presetDialogs
            .fileImporter(isPresented: $importingFile, allowedContentTypes: [importKind.contentType]) { result in
                switch result {
                case let .success(url):
                    importFile(url, kind: importKind, addToPlaylist: importKind == .midi && addingMIDIToPlaylist)
                case .failure: showImportError(importKind)
                }
            }
            .alert("Could not open MIDI file", isPresented: $midiImportFailed) {
                Button("OK", role: .cancel) {}
                    .help(Text("Close this message"))
            } message: {
                Text("Choose a standard MIDI file with playable piano notes.")
            }
            .fileMover(isPresented: $savingWAV, file: temporaryWAV) { result in
                discardTemporaryWAV()
                if case .failure = result { showWAVError() }
            } onCancellation: {
                discardTemporaryWAV()
            }
            .alert("Could not export WAV", isPresented: $wavExportFailed) {
                Button("OK", role: .cancel) {}
                    .help(Text("Close this message"))
            } message: {
                Text(wavFailureMessage)
            }
    }

    private var presetDialogs: some View {
        instrument
            .fileExporter(isPresented: $savingPreset, item: presetToSave, contentTypes: [.json],
                          defaultFilename: presetFilename) { result in
                presetToSave = nil
                if case .failure = result { presetError = .save }
            } onCancellation: {
                presetToSave = nil
            }
            .alert("Load tone preset", isPresented: $confirmingPreset, presenting: pendingPreset) { preset in
                Button("Load tone preset") {
                    tone.current = preset.tone
                    audio.applyTone(tone.current)
                    saveTone()
                    pendingPreset = nil
                }
                .help(Text("Load tone preset"))
                Button("Cancel", role: .cancel) { pendingPreset = nil }
                    .help(Text("Cancel"))
            } message: { _ in
                Text("Replace the tone settings in slot \(tone.active.rawValue)?")
            }
            .alert("Reset parameters", isPresented: $confirmingToneReset) {
                Button("Reset", role: .destructive) {
                    tone.resetCurrent()
                    audio.applyTone(tone.current)
                    saveTone()
                }
                .help(Text("Reset parameters"))
                Button("Cancel", role: .cancel) {}
                    .help(Text("Cancel"))
            } message: {
                Text("Restore factory settings and key levels in slot \(tone.active.rawValue)?")
            }
            .alert("Tone preset", isPresented: Binding(
                get: { presetError != nil },
                set: { if !$0 { presetError = nil } }
            ), presenting: presetError) { _ in
                Button("OK", role: .cancel) {}
                    .help(Text("Close this message"))
            } message: { error in
                Text(error.message)
            }
    }

    @ViewBuilder private var retryAudio: some View {
        if audio.unavailable {
            Button("Retry audio", systemImage: "speaker.slash") { audio.start(damper: performance.damper) }
                .font(.callout)
                .help(Text("Retry audio"))
        }
    }

    private func keyboard(layout: KeyboardLayout, showLabels: Bool, miniature: Bool = false) -> KeyboardView {
        KeyboardView(layout: layout,
                     pressed: performance.pressed, filePlayer: filePlayer,
                     showLabels: showLabels, miniature: miniature,
                     onTouches: { performance.updateTouches($0, send: audio.send) },
                     onAccessibilityPlay: playAccessibleNote)
    }

    private var toneSelection: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Picker("Compare tone settings", selection: Binding(
                get: { tone.active },
                set: selectTone
            )) {
                ForEach(PianoToneComparison.Slot.allCases, id: \.self) { slot in
                    Text(verbatim: slot.rawValue).tag(slot)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 92)
            .accessibilityLabel(Text("Compare tone settings"))
            .help(Text("Switch between two independently saved tones."))
            presetMenu
        }
    }

    private var presetMenu: some View {
        Menu {
            Button("Save tone preset", systemImage: "square.and.arrow.up") {
                presetToSave = PianoTonePreset(tone: tone.current)
                presetFilename = String(localized: "Piano Preset \(tone.active.rawValue)", locale: language.locale)
                savingPreset = true
            }
            .help(Text("Save tone preset"))
            Button("Open tone preset", systemImage: "folder") { chooseFile(.preset) }
                .help(Text("Open tone preset"))
        } label: {
            Image(systemName: "doc")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .foregroundStyle(brass)
        .accessibilityLabel(Text("Tone preset"))
        .help(Text("Tone preset"))
    }

    private func selectTone(_ slot: PianoToneComparison.Slot) {
        guard tone.active != slot else { return }
        tone.select(slot)
        audio.applyTone(tone.current)
        saveTone()
    }

    private func saveTone() {
        if let archive = try? JSONEncoder().encode(tone) { toneArchive = archive }
    }

    private func setToneParameter(_ parameter: PianoParameter, percent: Int) {
        let value = Int(parameter.boundedPercent(Float(percent)).rounded())
        guard tone.current[parameter] != value else { return }
        tone.current[parameter] = value
        audio.setParameter(parameter, percent: value)
        saveTone()
    }

    private var keyLevelPanel: some View {
        KeyLevelPanel(audio: audio, levels: PianoParameters.notes.map(tone.current.keyLevel)) { note, value in
            tone.current.setKeyLevel(note, db: value)
            audio.setKeyLevel(note, db: value)
            saveTone()
        }
    }

    private var concertSelector: some View {
        let parameter = PianoParameter.concertGrand
        let concertPercent = tone.current[parameter]
        let index = Int(parameter.displayed(parameter.boundedPercent(Float(concertPercent))).rounded())
        let selected = ConcertGrand(rawValue: index) ?? .f1
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("Concert voicing").foregroundStyle(brass)
                Text(verbatim: selected.name)
            }
            .font(SynthControlFinish.legend)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            Picker("Concert voicing", selection: Binding(
                get: { selected },
                set: { setToneParameter(parameter, percent: Int(parameter.normalized(Float($0.rawValue)).rounded())) }
            )) {
                ForEach(ConcertGrand.allCases, id: \.self) { grand in
                    Text(verbatim: grand.model).tag(grand)
                        .accessibilityLabel(Text(verbatim: grand.name))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help(Text("Choose a concert grand voicing"))
        }
        .frame(maxWidth: 360, alignment: .leading)
    }

    private enum ParameterTab: String, CaseIterable {
        case player, piano, effects, monitor

        var title: LocalizedStringKey {
            switch self {
            case .player: "Player"
            case .piano: "Piano"
            case .effects: "Effects"
            case .monitor: "Monitor"
            }
        }

        var help: LocalizedStringKey {
            switch self {
            case .player: "Show the player and playlist."
            case .piano: "Adjust the piano sound and key levels."
            case .effects: "Adjust EQ, reverb, and other effects."
            case .monitor: "Show the output spectrum and signal levels."
            }
        }

        var symbol: String {
            switch self {
            case .player: "play.circle"
            case .piano: "pianokeys"
            case .effects: "slider.horizontal.3"
            case .monitor: "waveform"
            }
        }
    }

    // Read the selection in the strip and visibility modifiers, not in
    // the editor builders. A change doesn't invalidate both sets of knobs.
    private struct TabVisibility: ViewModifier {
        @Binding var selection: ParameterTab
        let tab: ParameterTab

        func body(content: Content) -> some View {
            let active = selection == tab
            content.opacity(active ? 1 : 0)
                .disabled(!active)
                .allowsHitTesting(active)
                .accessibilityHidden(!active)
        }
    }

    private struct TabStrip: View {
        @Binding var selection: ParameterTab
        let showsIcons: Bool
        let brass: Color
        let onSelect: (ParameterTab) -> Void

        var body: some View {
            HStack(spacing: 2) {
                ForEach(ParameterTab.allCases, id: \.self) { tab in
                    let active = tab == selection
                    Button {
                        if selection != tab { selection = tab }
                    } label: {
                        HStack(spacing: 6) {
                            Group {
                                if showsIcons { Image(systemName: tab.symbol) }
                                Text(tab.title).lineLimit(1).minimumScaleFactor(0.72)
                            }
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(active ? brass : SynthControlFinish.muted)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.horizontal, 3)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 9)
                                    .fill(brass.opacity(0.12))
                                    .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(brass.opacity(0.35)) }
                                    .padding(.vertical, 3)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PianoButtonStyle())
                    .accessibilityLabel(Text(tab.title))
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("tab." + tab.rawValue)
                    .help(Text(tab.help))
                }
            }
            .padding(.horizontal, 3)
            .background(.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Parameter panel"))
            .onChange(of: selection, initial: true) { _, tab in onSelect(tab) }
        }
    }

    private struct TonePanel: Identifiable {
        let id: String
        let parameters: [PianoParameter]

        var slots: Int { parameters.reduce(0) { $0 + Self.span($1) } }

        static func span(_ parameter: PianoParameter) -> Int {
            switch parameter {
            case .temperament: 3
            case .roomProfile: 4
            default: 1
            }
        }
    }

    private static let panelGap: CGFloat = 6
    private static let pianoPanels: [TonePanel] = [
        TonePanel(id: "Output", parameters: [.volume, .quietCompensation]),
        TonePanel(id: "Tuning", parameters: [.referencePitch, .stretchTuning, .temperament]),
        TonePanel(id: "Voicing", parameters: [.hammer, .brightness, .attackGrain, .strikePoint]),
        TonePanel(id: "Strings", parameters: [.unison, .stringDetune, .inharmonicity]),
        TonePanel(id: "Action & pedals", parameters: [.actionNoise, .releaseNoise, .halfPedalResponse, .softPedalDepth, .pedalNoise]),
        TonePanel(id: "Soundboard & resonance", parameters: [.warmth, .decay, .resonance, .body, .duplexResonance]),
        TonePanel(id: "Touch & travel", parameters: [.touchCurve, .minimumVelocity, .maximumVelocity, .pedalStart, .pedalFull]),
        TonePanel(id: "Cabinet", parameters: [.cabinetResonance, .cabinetBass, .cabinetMid, .cabinetTreble]),
        TonePanel(id: "Lid", parameters: [.lidOpening, .lidReflection]),
    ]

    private static let effectsPanels: [TonePanel] = [
        TonePanel(id: "Low EQ", parameters: [.eqBassFrequency, .eqBass, .eqBassQ]),
        TonePanel(id: "Mid EQ", parameters: [.eqMidFrequency, .eqMid, .eqMidQ]),
        TonePanel(id: "High EQ", parameters: [.eqHighFrequency, .eqHigh, .eqHighQ]),
        TonePanel(id: "Filter", parameters: [.filterCutoff, .filterSlope]),
        TonePanel(id: "Room", parameters: [.reverb, .roomDecay]),
        TonePanel(id: "Reverb space", parameters: [.roomProfile]),
        TonePanel(id: "Listening position", parameters: [.audience, .stereoWidth]),
    ]

    private func toneControls(_ tab: ParameterTab, width: CGFloat, height: CGFloat) -> some View {
        let tall = width >= 600 && height > 730
        let tallUnit = min(112, width / (tab == .effects ? 9.8 : 10.6))
        let unit: CGFloat = tall ? tallUnit : tab == .effects && width >= 645 ? 65 : 55
        let rows = tonePanelRows(tab, width: width, unit: unit)
        let sizeLimit: CGFloat = tall ? 82 : tab == .effects ? 64 : 54
        return VStack(spacing: Self.panelGap) {
            if tab == .effects && width >= 540 {
                let heightBudget = height - CGFloat(rows.count) * (sizeLimit + 66) - (width < 760 ? 217 : 166)
                EQResponseView(tone: tone.current, sampleRate: audio.sampleRate)
                    .equatable()
                    .frame(height: min(450, max(96, heightBudget)))
            }
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                let insets = CGFloat(row.count) * 16 + CGFloat(row.count - 1) * Self.panelGap
                let slot = (width - insets) / CGFloat(row.reduce(0) { $0 + $1.slots })
                HStack(spacing: Self.panelGap) {
                    ForEach(row) { panel in
                        tonePanel(panel, slot: slot, sizeLimit: sizeLimit)
                    }
                }
            }
        }
    }

    // Keep each group intact. Balance adjacent rows so a short last row
    // doesn't leave one group stretched across the entire instrument.
    private func tonePanelRows(_ tab: ParameterTab, width: CGFloat, unit: CGFloat) -> [[TonePanel]] {
        var panels = tab == .piano ? Self.pianoPanels : Self.effectsPanels
        if width < 450 && tab == .piano {
            // Pair the two shortest groups on phones.
            if let lid = panels.firstIndex(where: { $0.id == "Lid" }) {
                panels.insert(panels.remove(at: lid), at: 1)
            }
        }
        var costs = Array(repeating: CGFloat.infinity, count: panels.count + 1)
        var breaks = Array(repeating: 0, count: panels.count)
        costs[panels.count] = 0
        for start in panels.indices.reversed() {
            var used: CGFloat = 0
            for end in start..<panels.count {
                // Keep low, middle and high EQ side by side whenever they fit.
                if tab == .effects && start < 3 && end >= 3 { break }
                used += (start == end ? 16 : 16 + Self.panelGap) + CGFloat(panels[end].slots) * unit
                if used > width && end != start { break }
                let slack = max(0, width - used)
                let cost = slack * slack + costs[end + 1]
                if cost < costs[start] {
                    costs[start] = cost
                    breaks[start] = end + 1
                }
            }
        }
        var result: [[TonePanel]] = []
        var start = 0
        while start < panels.count {
            result.append(Array(panels[start..<breaks[start]]))
            start = breaks[start]
        }
        return result
    }

    private func tonePanel(_ panel: TonePanel, slot: CGFloat, sizeLimit: CGFloat) -> some View {
        let edge = RoundedRectangle(cornerRadius: 10)
        let diameter = min(sizeLimit, max(44, slot * 0.80))
        return VStack(alignment: .leading, spacing: 5) {
            Text(LocalizedStringKey(panel.id))
                .font(.system(size: diameter >= 65 ? 12 : 10, weight: .bold, design: .rounded))
                .foregroundStyle(brass)
                .textCase(.uppercase)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 0) {
                ForEach(panel.parameters, id: \.self) { parameter in
                    Group {
                        switch parameter {
                        case .filterSlope:
                            filterSlopeSwitch
                        case .temperament:
                            temperamentSwitch
                        case .roomProfile:
                            roomProfileSwitch
                        default:
                            SoundKnob(parameter: parameter, value: tone.current[parameter],
                                      room: PianoRoomProfile(percent: tone.current[.roomProfile]), diameter: diameter) {
                                setToneParameter(parameter, percent: $0)
                            }
                        }
                    }
                    .frame(width: slot * CGFloat(TonePanel.span(parameter)), height: diameter + (diameter >= 65 ? 34 : 28))
                }
            }
        }
        .frame(width: slot * CGFloat(panel.slots), alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(LinearGradient(colors: [Color(white: 0.155), Color(white: 0.09)],
                                   startPoint: .top, endPoint: .bottom), in: edge)
        .overlay {
            edge.strokeBorder(brass.opacity(0.26), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var temperamentSwitch: some View {
        let control = PianoParameter.temperament
        let index = Int(control.displayed(Float(tone.current[control])).rounded())
        let selected = PianoTemperament(rawValue: index) ?? .equal
        return toneSwitches(PianoTemperament.allCases, control: control, selected: selected,
                            shortTitle: \.shortTitle, title: \.title, index: \.rawValue)
    }

    private var roomProfileSwitch: some View {
        toneSwitches(PianoRoomProfile.allCases, control: .roomProfile,
                     selected: PianoRoomProfile(percent: tone.current[.roomProfile]),
                     shortTitle: \.shortTitle, title: \.title, index: \.rawValue, showTitle: false)
    }

    private func toneSwitches<Option: Hashable>(_ options: [Option], control: PianoParameter,
                                                 selected: Option, shortTitle: KeyPath<Option, String>,
                                                 title: KeyPath<Option, String>, index: KeyPath<Option, Int>,
                                                 showTitle: Bool = true) -> some View {
        VStack(spacing: 1) {
            if showTitle {
                Text(LocalizedStringKey(control.title))
                    .accessibilityHidden(true)
            }
            HStack(spacing: 3) {
                ForEach(options, id: \.self) { mode in
                    let active = mode == selected
                    let edge = RoundedRectangle(cornerRadius: 6)
                    Button {
                        let value = control.normalized(Float(mode[keyPath: index]))
                        setToneParameter(control, percent: Int(value.rounded()))
                    } label: {
                        Text(LocalizedStringKey(mode[keyPath: shortTitle]))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(active ? SynthControlFinish.amber : SynthControlFinish.ink)
                            .padding(.horizontal, 2)
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .background(LinearGradient(colors: [Color(white: 0.20), Color(white: 0.07)],
                                                       startPoint: .top, endPoint: .bottom), in: edge)
                            .overlay { edge.strokeBorder(brass.opacity(active ? 0.68 : 0.20), lineWidth: 1) }
                            .frame(height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PianoButtonStyle())
                    .accessibilityLabel(Text(LocalizedStringKey(mode[keyPath: title])))
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .help(Text(LocalizedStringKey(mode[keyPath: title])))
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(LocalizedStringKey(control.title)))
        }
        .font(SynthControlFinish.legend)
        .foregroundStyle(SynthControlFinish.ink)
    }

    private var maximumOctave: Int { visibleNotes == 14 ? 6 : 7 }

    private var keyboardControls: some View {
        HStack(spacing: 8) {
            #if !os(macOS)
            HStack(spacing: 0) {
                iconButton("chevron.left", label: "Lower octave") { shift(-1) }
                    .disabled(octave == 0)
                Group {
                    if octave == 0 {
                        Text("Bass")
                    } else if octave == maximumOctave {
                        Text("Treble")
                    } else {
                        Text(verbatim: "C\(octave)")
                    }
                }
                    .font(.subheadline.monospacedDigit().weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .frame(minWidth: 30)
                    .accessibilityLabel(Text("Octave range"))
                    .accessibilityValue(Text(verbatim: rangeDescription))
                iconButton("chevron.right", label: "Higher octave") { shift(1) }
                    .disabled(octave == maximumOctave)
            }
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
            #endif

            HStack(spacing: 5) {
                Image(systemName: "speedometer")
                    .font(.footnote)
                    .foregroundStyle(SynthControlFinish.amber)
                    .accessibilityHidden(true)
                #if os(macOS)
                Text("Velocity").accessibilityHidden(true)
                #endif
                SynthFader(
                    value: $performance.velocity, range: 5...100, step: 1, label: "Velocity",
                    readout: Text(verbatim: "\(Int((performance.velocity * 1.27).rounded()))")
                )
            }
        }
    }

    private var languageMenu: some View {
        Menu {
            Picker("Language", selection: $language) {
                ForEach(PianoLanguage.allCases, id: \.self) { option in
                    option.label.tag(option)
                        .help(option.label)
                }
            }
        } label: {
            Image(systemName: "globe")
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .foregroundStyle(brass)
        .accessibilityLabel(Text("Language"))
        .help(Text("Language"))
    }

    private func midiTransport(_ file: MIDIFile?) -> some View {
        let duration = file?.duration ?? 0
        return TabTimeline(interval: 0.1, running: filePlayer.playing) { _ in
            let position = min(duration, scrubPosition ?? filePlayer.currentPosition)
            let elapsed = playbackTime(position)
            let total = playbackTime(duration)
            HStack(spacing: 8) {
                Text(verbatim: elapsed).accessibilityHidden(true)
                if filePlayer.preparing {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel(Text("Preparing playback"))
                }
                SynthFader(value: Binding(
                    get: { min(duration, scrubPosition ?? filePlayer.currentPosition) },
                    set: { value in
                        guard let file else { return }
                        if scrubPosition != nil {
                            scrubPosition = value
                        } else {
                            seek(file, to: value)
                        }
                    }
                ), range: 0...max(duration, 0.001), label: "MIDI playback position",
                    readout: Text("\(elapsed) of \(total)")
                ) { editing in
                    guard let file else { return }
                    if editing {
                        scrubPosition = min(duration, filePlayer.currentPosition)
                    } else if let target = scrubPosition {
                        scrubPosition = nil
                        seek(file, to: target)
                    }
                }
                Text(verbatim: total).accessibilityHidden(true)
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(SynthControlFinish.ink)
        }
        .disabled(file == nil)
    }

    private func midiHandControls(_ file: MIDIFile?) -> some View {
        HStack(spacing: 6) {
            ForEach(MIDIFile.PlayHands.allCases, id: \.self) { mode in
                let active = midiHands.playback == mode
                let help: LocalizedStringKey = switch mode {
                case .all: "Play all MIDI tracks."
                case .left: "Play only the left-hand tracks."
                case .right: "Play only the right-hand tracks."
                }
                let available = mode.solo.map { hand in
                    file?.tracks.contains { midiHands.hand(for: $0) == hand } == true
                } ?? (file != nil)
                Button {
                    guard let file else { return }
                    var next = midiHands
                    next.playback = mode
                    updateMIDIHands(next, for: file)
                } label: {
                    HStack(spacing: 4) {
                        if let hand = mode.solo { handDot(hand) }
                        Text(LocalizedStringKey(mode.title))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .font(SynthControlFinish.legend)
                    .foregroundStyle(active ? brass : SynthControlFinish.ink)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(Color(white: active ? 0.21 : 0.13), in: RoundedRectangle(cornerRadius: 6))
                    .frame(height: 44)
                    .contentShape(Rectangle())
                    .opacity(available ? 1 : 0.45)
                }
                .buttonStyle(PianoButtonStyle())
                .disabled(!available)
                .accessibilityAddTraits(active ? .isSelected : [])
                .help(Text(help))
            }
            iconButton("slider.horizontal.3", label: "Assign MIDI tracks") {
                editingMIDITracks = true
            }
        }
        .disabled(file == nil)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func handDot(_ hand: MIDIFile.Hand) -> some View {
        let color = switch hand {
        case .left: KeyboardView.leftHandColor
        case .right: KeyboardView.rightHandColor
        case .unassigned: brass
        }
        return Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
    }

    private func midiTrackAssignments(_ file: MIDIFile) -> some View {
        NavigationStack {
            List {
                ForEach(Array(file.tracks.enumerated()), id: \.element.id) { index, track in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            handDot(midiHands.hand(for: track))
                            if let name = track.name {
                                Text(verbatim: name)
                                    .lineLimit(2)
                            } else {
                                Text("Track \(index + 1)")
                            }
                        }
                        Picker("Hand assignment", selection: Binding(
                            get: { midiHands.hand(for: track) },
                            set: { hand in
                                var next = midiHands
                                next.assignments[track.id] = hand
                                updateMIDIHands(next, for: file)
                            }
                        )) {
                            ForEach(MIDIFile.Hand.allCases, id: \.self) { hand in
                                Text(LocalizedStringKey(hand.title)).tag(hand)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .accessibilityLabel(Text("Hand assignment"))
                        .help(Text("Assign this track to a hand"))
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("Assign MIDI tracks")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { editingMIDITracks = false }
                        .help(Text("Close track assignments"))
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Use track names") {
                        var next = midiHands
                        next.assignments.removeAll()
                        updateMIDIHands(next, for: file)
                    }
                    .disabled(midiHands.assignments.isEmpty)
                    .help(Text("Use track names"))
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 370, minHeight: 290)
        #endif
    }

    private func updateMIDIHands(_ selection: MIDIFile.HandSelection, for file: MIDIFile) {
        var next = selection
        if let hand = next.playback.solo, !file.tracks.contains(where: { next.hand(for: $0) == hand }) {
            next.playback = .all
        }
        guard next != midiHands else { return }
        midiHands = next
        if filePlayer.playing {
            seek(file, to: filePlayer.currentPosition)
        }
    }

    private func playbackTime(_ time: TimeInterval) -> String {
        let seconds = Int(time)
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func seek(_ file: MIDIFile, to time: TimeInterval) {
        filePlayer.seek(file, to: time, selection: midiHands, speed: playbackSpeed,
                        release: stopFileSound, prepare: prepareFile,
                        receive: receiveFileEvent, finished: { finishPlayback(of: file) })
    }

    private var pedalControls: some View {
        let percent = performance.damper.formatted(.percent.precision(.fractionLength(0)).locale(language.locale))
        let damper = Binding(
            get: { performance.pedal > 0 },
            set: { performance.pedal = $0 ? 100 : 0 }
        )
        return HStack(spacing: 6) {
            HStack(spacing: 0) {
                pedalToggle("waveform.path", label: "Damper pedal", caption: "Damper",
                            help: "Lift the dampers so released notes keep ringing.",
                            isOn: damper, light: Double(performance.damper))
                    .accessibilityValue(Text(percent))
                    .accessibilityIdentifier("pedal.damper")
                pedalToggle("pianokeys", label: "Sostenuto pedal", caption: "Sostenuto",
                            help: "Sustain only the notes held when you press this pedal.", isOn: Binding(
                    get: { performance.sostenuto },
                    set: { performance.setSostenuto($0, send: audio.send) }
                ))
                .accessibilityIdentifier("pedal.sostenuto")
                pedalToggle("speaker.wave.1", label: "Soft pedal", caption: "Soft",
                            help: "Soften the tone of the next notes you play.", isOn: Binding(
                    get: { performance.softPedal },
                    set: { performance.setSoftPedal($0, send: audio.send) }
                ))
                .accessibilityIdentifier("pedal.soft")
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 2)
            .padding(.bottom, 4)
            .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))

            SynthFader(value: $performance.pedal, range: 0...100, step: 1,
                       label: "Damper pedal", readout: Text(percent))
            Text(percent)
                .font(SynthControlFinish.legend)
                .foregroundStyle(SynthControlFinish.muted)
                .frame(minWidth: 42, alignment: .trailing)
                .accessibilityHidden(true)
            wavExportMenu
        }
    }

    private var filterSlopeSwitch: some View {
        let filterSlope = tone.current[.filterSlope]
        let steep = Binding(
            get: { filterSlope >= 50 },
            set: { setToneParameter(.filterSlope, percent: $0 ? 100 : 0) }
        )
        let slope = filterSlope >= 50 ? "24 dB/oct" : "12 dB/oct"
        return VStack(spacing: 1) {
            Text("Filter slope")
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityHidden(true)
            Toggle("Filter slope", isOn: steep)
                .toggleStyle(SynthSwitchStyle(symbol: "line.3.horizontal.decrease"))
                .accessibilityValue(Text(verbatim: slope))
                .help(Text("Filter slope"))
            Text(verbatim: slope)
                .foregroundStyle(SynthControlFinish.muted)
                .accessibilityHidden(true)
        }
        .font(SynthControlFinish.legend)
        .foregroundStyle(SynthControlFinish.ink)
    }

    private var wavExportMenu: some View {
        Menu {
            if wavTask != nil {
                Button("Cancel WAV export", systemImage: "xmark.circle") { wavTask?.cancel() }
                    .help(Text("Cancel WAV export"))
            } else if let midiFile {
                Button("Export WAV", systemImage: "waveform.badge.plus") { exportWAV(midiFile) }
                    .disabled(temporaryWAV != nil)
                    .help(Text("Export WAV"))
            }
        } label: {
            Group {
                if wavTask != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "waveform.badge.plus")
                }
            }
            .frame(width: 44, height: 44)
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .foregroundStyle(brass)
        .disabled(midiFile == nil && wavTask == nil)
        .accessibilityLabel(wavTask == nil ? Text("Export WAV") : Text("Exporting WAV"))
        .help(wavTask == nil ? Text("Export WAV") : Text("Exporting WAV"))
    }

    private func exportWAV(_ file: MIDIFile) {
        guard wavTask == nil, temporaryWAV == nil else { return }
        let settings = tone.current
        let worker = Task.detached(priority: .utility) { try MIDIWAVExport.render(file, settings: settings) }
        wavTask = Task { @MainActor in
            defer { wavTask = nil }
            do {
                let url = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                if Task.isCancelled {
                    MIDIWAVExport.discard(url)
                } else {
                    temporaryWAV = url
                    savingWAV = true
                }
            } catch {
                if !Task.isCancelled { showWAVError(error) }
            }
        }
    }

    private func discardTemporaryWAV() {
        if let temporaryWAV { MIDIWAVExport.discard(temporaryWAV) }
        temporaryWAV = nil
    }

    private func showWAVError(_ error: (any Error)? = nil) {
        if let exportError = error as? MIDIWAVExport.ExportError, case .tooLong = exportError {
            wavFailureMessage = "This MIDI file is too long for a WAV file."
        } else {
            wavFailureMessage = "Check that enough storage is available and try again."
        }
        wavExportFailed = true
    }

    private enum FileKind: Sendable {
        case midi, preset

        var contentType: UTType { self == .midi ? .midi : .json }

        func load(_ url: URL, savedName: String?, savingPlaylistCopy: Bool) throws -> ImportedFile {
            switch self {
            case .midi:
                let data = try MIDIFile.readData(from: url)
                let name = savedName ?? url.deletingPathExtension().lastPathComponent
                let file = try MIDIFile(name: name, data: data)
                guard savingPlaylistCopy else { return .midi(file, copy: nil) }
                let copy = PianoPlaylist.Entry(file: file)
                try Task.checkCancellation()
                try copy.store(data)
                return .midi(file, copy: copy)
            case .preset:
                return .preset(try PianoTonePreset(url: url))
            }
        }
    }

    private enum ImportedFile: Sendable {
        case midi(MIDIFile, copy: PianoPlaylist.Entry?)
        case preset(PianoTonePreset)
    }

    private enum PresetError {
        case open, save, version

        var message: LocalizedStringKey {
            switch self {
            case .open: "Choose a tone preset saved by Piano."
            case .save: "The tone preset could not be saved."
            case .version: "This tone preset needs a newer version of Piano."
            }
        }
    }

    private func chooseFile(_ kind: FileKind) {
        importKind = kind
        importingFile = true
    }

    private func showMIDIFilePicker(addToPlaylist: Bool = false) {
        addingMIDIToPlaylist = addToPlaylist
        #if os(iOS)
        choosingLocalMIDI = true
        #else
        chooseFile(.midi)
        #endif
    }

    private func showImportError(_ kind: FileKind, error: (any Error)? = nil) {
        if kind == .midi {
            midiImportFailed = true
        } else if let error = error as? PianoTonePreset.ReadError, case .unsupportedVersion = error {
            presetError = .version
        } else {
            presetError = .open
        }
    }

    private func importFile(_ url: URL, kind: FileKind, demo: PianoDemo? = nil,
                            entry: PianoPlaylist.Entry? = nil, addToPlaylist: Bool = false, autoplay: Bool = false) {
        importTask?.cancel()
        importTask = Task { @MainActor in
            defer { if !Task.isCancelled { importTask = nil } }
            let load = Task.detached(priority: .userInitiated) {
                try kind.load(url, savedName: entry?.fileName, savingPlaylistCopy: addToPlaylist)
            }
            do {
                let file = try await withTaskCancellationHandler {
                    try await load.value
                } onCancel: {
                    load.cancel()
                }
                if Task.isCancelled {
                    if case .midi(_, let copy?) = file {
                        Task.detached(priority: .utility) { copy.discardCopy() }
                    }
                    return
                }
                switch file {
                case let .midi(midi, copy):
                    if let copy {
                        playlist.add(copy)
                        savePlaylist()
                    }
                    if let entry, !playlist.contains(entry.id) { return }
                    loadMIDI(midi, demo: demo, playlistID: (copy ?? entry)?.id)
                    if autoplay { play(midi) }
                case let .preset(preset):
                    pendingPreset = preset
                    confirmingPreset = true
                }
            } catch {
                if !Task.isCancelled { showImportError(kind, error: error) }
            }
        }
    }

    private func loadMIDI(_ file: MIDIFile, demo: PianoDemo? = nil, playlistID: PianoPlaylist.Entry.ID? = nil) {
        stopFilePlayback()
        midiFile = file
        midiHands = MIDIFile.HandSelection()
        selectedDemo = demo
        selectedPlaylistID = playlistID
    }

    private func stopFilePlayback() {
        scrubPosition = nil
        stopFileSound()
        filePlayer.stop()
    }

    private func stopFileSound() {
        audio.stopFile()
        releaseFileInput()
    }

    private func prepareFile(_ file: MIDIFile, at time: TimeInterval, speed: MIDIFile.Speed) async -> Set<Int>? {
        await audio.prepareFile(file, at: time, speed: speed, tone: tone.current)
    }

    private func receiveFileEvent(_ event: PianoMIDI) {
        // CoreMIDI's endpoint 0 is invalid and reserved here for file playback.
        let keysHeld = !performance.pressed.isEmpty
        performance.receive(event, from: 0) { audio.sendFilePedal($0, keysHeld: keysHeld) }
    }

    private func releaseFileInput() {
        let keysHeld = !performance.pressed.isEmpty
        performance.disconnect(0) { audio.sendFilePedal($0, keysHeld: keysHeld) }
    }

    private func pedalToggle(_ symbol: String, label: LocalizedStringKey, caption: LocalizedStringKey,
                             help: LocalizedStringKey, isOn: Binding<Bool>, light: Double? = nil) -> some View {
        Toggle(isOn: isOn) { Text(label) }
            .toggleStyle(SynthSwitchStyle(symbol: symbol, light: light, caption: caption))
            .help(Text(help))
    }

    private var rangeDescription: String {
        let layout = KeyboardLayout(octave: octave, whiteCount: visibleNotes)
        return "\(noteName(layout.white.first ?? 21)) – \(noteName(layout.white.last ?? 108))"
    }

    private func iconButton(_ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PianoButtonStyle())
        .foregroundStyle(brass)
        .accessibilityLabel(Text(label))
        .help(Text(label))
    }

    private func shift(_ direction: Int) {
        releaseKeys()
        octave = min(maximumOctave, max(0, octave + direction))
    }

    private func releaseKeys() {
        performance.releaseLocalKeys(send: audio.send)
    }

    private func receiveMIDI(_ source: MIDIEndpointRef, _ event: PianoMIDI) {
        #if os(iOS)
        guard phase != .background else { return }
        #endif
        performance.receive(event, from: source, send: audio.send)
    }

    private func playAccessibleNote(_ note: Int) {
        let token = performance.beginAccessibleNote(note, send: audio.send)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(340))
            performance.endAccessibleNote(note, token: token, send: audio.send)
        }
    }
}

private struct TabTimeline<Content: View>: View {
    @Environment(\.isEnabled) private var enabled
    let interval: TimeInterval
    let running: Bool
    @ViewBuilder let content: (Date?) -> Content

    var body: some View {
        let paused = !enabled || !running
        TimelineView(.animation(minimumInterval: interval, paused: paused)) { timeline in
            content(paused ? nil : timeline.date)
        }
    }
}

private enum PianoLanguage: String, CaseIterable {
    case system
    case english = "en"
    case japanese = "ja"
    case simplifiedChinese = "zh-Hans"

    var locale: Locale { self == .system ? .autoupdatingCurrent : Locale(identifier: rawValue) }

    var label: Text {
        switch self {
        case .system: Text("System default")
        case .english: Text(verbatim: "English")
        case .japanese: Text(verbatim: "日本語")
        case .simplifiedChinese: Text(verbatim: "简体中文")
        }
    }
}

// Adapted from Ongaku's dark HardwareDial and PrimaryControlFlatButton.
private struct PlaybackDialStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isEnabled) private var enabled
    let playing: Bool
    let preparing: Bool
    let accent: Color

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        ZStack {
            Circle()
                .fill(.black)
                .overlay {
                    Circle().strokeBorder(LinearGradient(colors: [.black, .white.opacity(0.14)],
                                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .padding(2)
            illuminatedRing.padding(5)
            Circle()
                .fill(LinearGradient(colors: [Color(white: 0.17), Color(white: 0.115), Color(white: 0.09)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.24), .white.opacity(0.07),
                                                                  .black.opacity(0.35), .black.opacity(0.65)],
                                                         startPoint: .topLeading, endPoint: .bottomTrailing),
                                          lineWidth: 1.25)
                }
                .shadow(color: .black.opacity(0.55), radius: pressed ? 1 : 2,
                        x: pressed ? 0.5 : 2, y: pressed ? 0.5 : 3)
                .overlay { configuration.label.foregroundStyle(playing ? accent : SynthControlFinish.ink) }
                .padding(8.4)
        }
        .frame(width: 60, height: 60)
        .contentShape(Circle())
        .opacity(enabled ? 1 : 0.4)
        .scaleEffect(pressed && !reduceMotion ? 0.92 : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.1), value: pressed)
    }

    @ViewBuilder private var illuminatedRing: some View {
        let ring = Circle().stroke(accent, lineWidth: 2)
            .shadow(color: accent.opacity(0.18), radius: 2)
        if playing && !preparing && enabled && scenePhase == .active && !reduceMotion {
            ring.phaseAnimator([false, true]) { content, bright in
                content.opacity(bright ? 1 : 0.55).brightness(bright ? 0.08 : 0)
            } animation: { _ in
                .easeInOut(duration: 1.8)
            }
        } else {
            ring
        }
    }
}

// Palette and rotary styling adapted from Synth's InstrumentFinish and FXKnob.
private enum SynthControlFinish {
    static let ink = Color(red: 0.83, green: 0.84, blue: 0.77)
    static let muted = Color(red: 0.62, green: 0.66, blue: 0.64)
    static let amber = Color(red: 1, green: 0.61, blue: 0.25)
    static let legend = Font.system(size: 10, weight: .semibold, design: .monospaced)
}

private struct SynthControlFace: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(colors: [.black, Color(white: 0.21), .black],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay { Circle().strokeBorder(.black, lineWidth: 1) }
                .shadow(color: .black.opacity(0.65), radius: 2, x: 1, y: 2)
                .frame(width: 31, height: 31)
            Circle()
                .fill(AngularGradient(colors: [Color(white: 0.75), Color(white: 0.25), .white,
                                               Color(white: 0.35), Color(white: 0.75)], center: .center))
                .frame(width: 19, height: 19)
        }
        .accessibilityHidden(true)
    }
}

private struct SynthFader: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var focused: Bool
    @GestureState private var tracking = false
    @State private var grabOffset: CGFloat?

    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    let label: LocalizedStringKey
    let readout: Text
    var origin: Double? = nil
    var onEditingChanged: (Bool) -> Void = { _ in }

    private let capWidth: CGFloat = 22
    #if os(macOS)
    private let hitHeight: CGFloat = 30
    #else
    private let hitHeight: CGFloat = 44
    #endif

    var body: some View {
        GeometryReader { proxy in
            let inset = min(capWidth / 2 + 2, proxy.size.width / 2)
            let travel = proxy.size.width - 2 * inset
            let mark = inset + travel * fraction(value)
            let reference = inset + travel * fraction(origin ?? range.lowerBound)
            let centerY = proxy.size.height / 2
            ZStack {
                scale(inset: inset, travel: travel)
                track(left: inset, right: inset + travel, mark: mark, reference: reference, y: centerY)
                cap.position(x: mark, y: centerY)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($tracking) { _, active, _ in active = true }
                .onChanged { drag in
                    guard travel > 0 else { return }
                    if grabOffset == nil {
                        let distance = drag.startLocation.x - mark
                        grabOffset = abs(distance) <= capWidth / 2 ? distance : 0
                        focused = true
                        onEditingChanged(true)
                    }
                    move(to: drag.location.x, inset: inset, travel: travel)
                }
                .onEnded { drag in
                    move(to: drag.location.x, inset: inset, travel: travel)
                    finishEditing()
                }, isEnabled: isEnabled)
            .onChange(of: tracking) { _, isTracking in
                if !isTracking { finishEditing() }
            }
        }
        .frame(height: hitHeight)
        .focusable(isEnabled, interactions: .edit)
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            let direction = (press.key == .rightArrow || press.key == .upArrow) ? 1.0 : -1.0
            setValue(value + direction * (step ?? 1))
            return .handled
        }
        .accessibilityRepresentation {
            Group {
                if let step {
                    Slider(value: $value, in: range, step: step) { Text(label) }
                } else {
                    Slider(value: $value, in: range) { Text(label) }
                }
            }
            .accessibilityValue(readout)
        }
        .help(Text(label))
        .opacity(isEnabled ? 1 : 0.5)
    }

    private func fraction(_ value: Double) -> CGFloat {
        CGFloat(min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound))))
    }

    private func move(to x: CGFloat, inset: CGFloat, travel: CGFloat) {
        guard let grabOffset, travel > 0 else { return }
        let position = Double((x - grabOffset - inset) / travel)
        setValue(range.lowerBound + position * (range.upperBound - range.lowerBound))
    }

    private func setValue(_ requested: Double) {
        let bounded = min(range.upperBound, max(range.lowerBound, requested))
        let adjusted = step.map { range.lowerBound + ((bounded - range.lowerBound) / $0).rounded() * $0 } ?? bounded
        let next = min(range.upperBound, adjusted)
        if next != value { value = next }
    }

    private func finishEditing() {
        guard grabOffset != nil else { return }
        grabOffset = nil
        onEditingChanged(false)
    }

    private func scale(inset: CGFloat, travel: CGFloat) -> some View {
        Canvas { context, size in
            let count = travel < 72 ? 4 : travel < 220 ? 8 : 16
            let y = size.height / 2
            var ticks = Path()
            for index in 0...count {
                let x = inset + travel * CGFloat(index) / CGFloat(count)
                let length: CGFloat = (index == count || index.isMultiple(of: count / 2)) ? 5 : 2
                for side in [-1.0, 1.0] {
                    ticks.move(to: CGPoint(x: x, y: y + side * 7))
                    ticks.addLine(to: CGPoint(x: x, y: y + side * (7 + length)))
                }
            }
            context.stroke(ticks, with: .color(SynthControlFinish.muted.opacity(0.52)), lineWidth: 1)
        }
    }

    private func track(left: CGFloat, right: CGFloat, mark: CGFloat, reference: CGFloat, y: CGFloat) -> some View {
        let edge = RoundedRectangle(cornerRadius: 3)
        return ZStack {
            edge.fill(LinearGradient(colors: [.black, Color(white: 0.09)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay { edge.strokeBorder(Color(white: 0.34), lineWidth: 1) }
                .frame(width: right - left + 6, height: 7)
                .position(x: (left + right) / 2, y: y)
            Capsule()
                .fill(SynthControlFinish.amber.opacity(grabOffset == nil ? 0.58 : 0.88))
                .frame(width: abs(mark - reference), height: 2)
                .position(x: (mark + reference) / 2, y: y)
        }
    }

    private var cap: some View {
        let edge = RoundedRectangle(cornerRadius: 4)
        let face = RoundedRectangle(cornerRadius: 2)
        let engaged = focused || grabOffset != nil
        return ZStack {
            edge.fill(LinearGradient(colors: [Color(white: 0.31), .black],
                                     startPoint: .top, endPoint: .bottom))
                .overlay { edge.strokeBorder(engaged ? SynthControlFinish.amber : Color(white: 0.42), lineWidth: 1) }
            face.fill(LinearGradient(
                colors: [Color(white: 0.77), Color(white: 0.37), Color(white: 0.82), Color(white: 0.30)],
                startPoint: .top, endPoint: .bottom
            ))
            .padding(3)
            Capsule()
                .fill(engaged ? SynthControlFinish.amber : Color(white: 0.15))
                .frame(width: 1.5, height: 14)
        }
        .frame(width: capWidth, height: 22)
        .shadow(color: .black.opacity(0.8), radius: 2, x: 0, y: grabOffset == nil ? 2 : 1)
        .animation(PianoMotion.control.animation(reduceMotion: reduceMotion), value: engaged)
    }
}

private struct SynthSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let symbol: String
    var light: Double? = nil
    var caption: LocalizedStringKey? = nil

    func makeBody(configuration: Configuration) -> some View {
        let intensity = light ?? (configuration.isOn ? 1 : 0)
        Button {
            configuration.isOn.toggle()
        } label: {
            VStack(spacing: 0) {
                ZStack {
                    SynthControlFace()
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(white: 0.08))
                    Capsule()
                        .fill(SynthControlFinish.amber.opacity(0.22 + intensity * 0.78))
                        .frame(width: 5, height: 2)
                        .offset(y: -12)
                }
                .frame(width: 44, height: 44)
                if let caption {
                    Text(caption)
                        .font(SynthControlFinish.legend)
                        .foregroundStyle(SynthControlFinish.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: 60)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .animation(PianoMotion.control.animation(reduceMotion: reduceMotion), value: intensity)
        }
        .buttonStyle(PianoButtonStyle())
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        }
    }
}

private struct SoundKnob: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    let parameter: PianoParameter
    let value: Int
    let room: PianoRoomProfile
    let diameter: CGFloat
    let update: (Int) -> Void
    @State private var dragStart: Int?
    private var readout: Text {
        if parameter == .lidOpening {
            let position: LocalizedStringKey = value == 0 ? "Closed" : value == 50 ? "Half-open" : "Open"
            return Text(position)
        }
        return Text(verbatim: formattedValue)
    }

    private var formattedValue: String {
        let amount = parameter.displayed(Float(value))
        switch parameter {
        case .minimumVelocity, .maximumVelocity: return String(Int(amount.rounded()))
        case .stringDetune: return amount.formatted(.number.precision(.fractionLength(1)).locale(locale)) + " ¢"
        case .referencePitch: return amount.formatted(.number.precision(.fractionLength(1)).locale(locale)) + " Hz"
        case .strikePoint:
            return amount.formatted(.percent.scale(1).precision(.fractionLength(0...2))
                .sign(strategy: .always(includingZero: false)).locale(locale))
        case .roomDecay: return room.decaySeconds(at: value).formatted(.number.precision(.fractionLength(2)).locale(locale)) + " s"
        case .eqBass, .eqMid, .eqHigh:
            return amount.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)).locale(locale)) + " dB"
        case .eqBassFrequency, .eqMidFrequency, .eqHighFrequency:
            if amount >= 1_000 {
                return (amount / 1_000).formatted(.number.precision(.fractionLength(0...2)).locale(locale)) + " kHz"
            }
            return amount.formatted(.number.precision(.fractionLength(0)).locale(locale)) + " Hz"
        case .eqBassQ, .eqMidQ, .eqHighQ:
            return amount.formatted(.number.precision(.fractionLength(2)).locale(locale))
        default: return Int(amount.rounded()).formatted(.percent.scale(1).locale(locale))
        }
    }

    private var panelLabel: LocalizedStringKey {
        switch parameter {
        case .minimumVelocity: "Min vel."
        case .maximumVelocity: "Max vel."
        case .actionNoise: "Action noise"
        case .releaseNoise: "Release noise"
        case .halfPedalResponse: "Half-pedal"
        case .softPedalDepth: "Soft pedal"
        case .cabinetResonance: "Cabinet level"
        case .duplexResonance: "Duplex"
        case .attackGrain: "Grain"
        case .quietCompensation: "Quiet comp."
        case .referencePitch: "A4"
        case .eqBass, .eqMid, .eqHigh: "Gain"
        case .eqBassFrequency, .eqMidFrequency, .eqHighFrequency: "Frequency"
        case .eqBassQ, .eqMidQ, .eqHighQ: "Q"
        default: LocalizedStringKey(parameter.title)
        }
    }

    private var helpLabel: LocalizedStringKey {
        switch parameter {
        case .filterCutoff: "Low-pass filter. At 100%, the filter is bypassed."
        case .warmth: "Softens the attack and adds low-mid body. Set to 0% for the original voicing."
        case .attackGrain: "Adds felt texture and slight differences in how the hammer strikes each string. Stronger strokes bring it out."
        case .strikePoint: "Moves the hammer contact toward the bridge at positive values. Applies to the next strike."
        case .quietCompensation: "Brings out soundboard body and pedal tails as Volume falls below 50%."
        case .referencePitch: "Sets the pitch of A4 in hertz."
        case .stretchTuning: "Adjusts how flat the bass and how sharp the treble are relative to A4."
        case .eqBassQ, .eqMidQ, .eqHighQ: "Higher Q narrows the affected frequency range."
        default: LocalizedStringKey(parameter.title)
        }
    }

    var body: some View {
        let label = LocalizedStringKey(parameter.title)
        let readout = self.readout
        let legend = diameter >= 65 ? Font.system(size: 12, weight: .medium, design: .monospaced) : SynthControlFinish.legend
        VStack(spacing: 1) {
            Text(panelLabel)
                .font(legend)
                .foregroundStyle(SynthControlFinish.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            knob.scaleEffect(diameter / 44).frame(width: diameter, height: diameter)
            readout
                .font(legend)
                .foregroundStyle(SynthControlFinish.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(readout)
        .accessibilityAdjustableAction { direction in
            let step = parameter == .referencePitch ? 1 : max(2, parameter.step)
            switch direction {
            case .increment: setValue(value + step)
            case .decrement: setValue(value - step)
            @unknown default: break
            }
        }
        .help(Text(helpLabel))
    }

    private func setValue(_ requested: Int) {
        update(requested)
    }

    private var knob: some View {
        ZStack {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                for tick in 0...10 {
                    let angle = Double(tick * 27 - 225) * .pi / 180
                    let outerRadius: CGFloat = tick.isMultiple(of: 5) ? 21 : 19.5
                    let dx = cos(angle)
                    let dy = sin(angle)
                    var mark = Path()
                    mark.move(to: CGPoint(x: center.x + dx * 17, y: center.y + dy * 17))
                    mark.addLine(to: CGPoint(x: center.x + dx * outerRadius, y: center.y + dy * outerRadius))
                    context.stroke(mark, with: .color(SynthControlFinish.ink.opacity(0.62)), lineWidth: 1)
                }
            }
            SynthControlFace()
            Capsule()
                .fill(SynthControlFinish.ink)
                .frame(width: 1.5, height: 5)
                .offset(y: -12)
                .rotationEffect(.degrees(Double(value) * 2.7 - 135))
                .animation(dragStart == nil ? PianoMotion.control.animation(reduceMotion: reduceMotion) : nil, value: value)
        }
        .scaleEffect(dragStart != nil && !reduceMotion ? 0.94 : 1)
        .animation(PianoMotion.control.animation(reduceMotion: reduceMotion), value: dragStart != nil)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 1).onChanged { event in
            if dragStart == nil { dragStart = value }
            let start = dragStart ?? value
            if parameter.step > 1 {
                // Discrete controls advance by one detent with a short drag.
                let detents = Int((event.translation.height / 16).rounded())
                setValue(start - detents * parameter.step)
            } else {
                let delta = Int((event.translation.height / 1.5).rounded())
                setValue(start - delta)
            }
        }.onEnded { _ in dragStart = nil })
        .onTapGesture(count: 2) { update(parameter.defaultPercent) }
    }
}

private struct KeyLevelPanel: View {
    let audio: PianoAudio
    let levels: [Float]
    let setLevel: (Int, Float) -> Void
    @State private var selected = 60

    private let first = PianoParameters.notes.lowerBound
    private var db: Float { levels[selected - first] }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("Key levels").textCase(.uppercase)
                Stepper(value: $selected, in: PianoParameters.notes) {
                    Text(verbatim: noteName(selected))
                }
                .fixedSize()
                SynthFader(value: Binding(get: { Double(db) }, set: { setLevel(selected, Float($0)) }),
                           range: -6...6, step: 0.25, label: "Key levels",
                           readout: Text(verbatim: db.formatted() + " dB"), origin: 0)
                Text(verbatim: db.formatted(.number.precision(.fractionLength(2))) + " dB")
                    .monospacedDigit().frame(minWidth: 54, alignment: .trailing)
            }
            HStack(spacing: 8) {
                keyOverview
                StereoMeter(audio: audio)
                    .frame(width: 66)
            }
            .frame(height: 19)
        }
        .font(SynthControlFinish.legend)
        .foregroundStyle(SynthControlFinish.ink)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(SynthControlFinish.amber.opacity(0.3)) }
    }

    private var keyOverview: some View {
        GeometryReader { proxy in
            let cell = proxy.size.width / CGFloat(levels.count)
            Canvas { context, size in
                let mid = size.height / 2
                for (i, gain) in levels.enumerated() {
                    let x = CGFloat(i) * cell
                    let y = mid - CGFloat(gain) / 6 * (mid - 2)
                    let selectedKey = i + first == selected
                    let color = selectedKey ? SynthControlFinish.amber : SynthControlFinish.muted
                    if selectedKey {
                        context.fill(Path(CGRect(x: x, y: 0, width: cell, height: size.height)),
                                     with: .color(color.opacity(0.24)))
                    }
                    context.fill(Path(CGRect(x: x, y: min(y, mid) - 1,
                                             width: max(1, cell - 1), height: abs(y - mid) + 2)),
                                 with: .color(color))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard cell > 0 else { return }
                selected = min(108, max(first, first + Int(value.location.x / cell)))
            })
            .accessibilityHidden(true)
        }
    }
}

private struct StereoMeter: View {
    @ObservedObject var audio: PianoAudio

    var body: some View {
        TabTimeline(interval: 1.0 / 15, running: audio.ready) { _ in
            let (left, right) = audio.outputLevels
            VStack(spacing: 2) {
                channel("L", left)
                channel("R", right)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Output level"))
            .accessibilityValue(Text(verbatim: String(format: "L %.0f, R %.0f dBFS", db(left), db(right))))
            .help(Text("Output level"))
        }
    }

    private func db(_ peak: Float) -> Float {
        max(-60, 20 * log10(max(0.001, peak)))
    }

    private func channel(_ label: String, _ peak: Float) -> some View {
        HStack(spacing: 3) {
            Text(verbatim: label)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.12))
                    Capsule().fill(peak >= 0.99 ? Color.red : SynthControlFinish.amber)
                        .frame(width: proxy.size.width * CGFloat(min(1, (db(peak) + 60) / 60)))
                }
            }
            .frame(height: 4)
        }
    }
}

private struct SignalMonitorPanel: View {
    @ObservedObject var audio: PianoAudio
    var compact = false
    @State private var analyzer: OutputSpectrumAnalyzer?
    @State private var spectrum = OutputSpectrumAnalyzer.silence

    @State private var peakHolds = OutputSpectrumAnalyzer.silence

    var body: some View {
        TabTimeline(interval: 1.0 / 15, running: audio.ready) { timeline in
            let peaks = audio.stagePeaks
            VStack(spacing: compact ? 6 : 16) {
                HStack(spacing: 10) {
                    Label("Output spectrum", systemImage: "waveform")
                        .font(.system(size: compact ? 11 : 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color(red: 1, green: 0.83, blue: 0.58))
                    Spacer(minLength: 0)
                    StereoMeter(audio: audio).frame(width: compact ? 70 : 94, height: 22)
                    Text(verbatim: "dBFS").foregroundStyle(SynthControlFinish.muted)
                }
                spectrumChart
                HStack(spacing: 12) {
                    stage("Strings", peak: peaks.string_drive, reference: 64)
                    stage("Bridge", peak: peaks.bridge_motion, reference: 0.125)
                    stage("Soundboard", peak: peaks.soundboard_radiation, reference: 80)
                }
                .help(Text("Relative levels at the strings, bridge and soundboard."))
            }
            .font(SynthControlFinish.legend)
            .foregroundStyle(SynthControlFinish.ink)
            .padding(compact ? 8 : 16)
            .background(LinearGradient(colors: [Color(red: 0.09, green: 0.105, blue: 0.11), Color(white: 0.04)],
                                       startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.14)) }
            .onChange(of: timeline, initial: true) { _, _ in
                guard timeline != nil else {
                    spectrum = OutputSpectrumAnalyzer.silence
                    peakHolds = spectrum
                    return
                }
                let fft = analyzer ?? OutputSpectrumAnalyzer()
                if analyzer == nil { analyzer = fft }
                if let levels = audio.readSpectrum(using: fft) { spectrum = levels }
                peakHolds = zip(peakHolds, spectrum).map { max($0 - 1, $1) }
            }
        }
    }

    private var spectrumChart: some View {
        GeometryReader { proxy in
            let height = max(1, proxy.size.height - 24)
            let width = max(1, proxy.size.width - 40)
            let step = width / CGFloat(spectrum.count)
            let intervals = height < 100 ? 2 : 6
            ZStack(alignment: .topLeading) {
                ForEach(0...intervals, id: \.self) { tick in
                    let y = 5 + height * CGFloat(tick) / CGFloat(intervals)
                    Text(verbatim: String(-72 * tick / intervals))
                        .position(x: 10, y: y)
                    Rectangle().fill(.white.opacity(0.11))
                        .frame(width: width, height: 1)
                        .offset(x: 30, y: y)
                }
                ForEach(spectrum.indices, id: \.self) { index in
                    let x = 30 + step * (CGFloat(index) + 0.5)
                    band(index, height: height)
                        .frame(width: max(1, step * 0.73), height: height)
                        .position(x: x, y: height / 2 + 5)
                    if index.isMultiple(of: 3) {
                        Text(verbatim: Self.axisLabels[index / 3])
                            .position(x: x, y: height + 18)
                    }
                }
            }
            .foregroundStyle(SynthControlFinish.muted)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Output spectrum"))
    }

    private static let axisLabels = ["31", "63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]

    private func band(_ index: Int, height: CGFloat) -> some View {
        let db = spectrum[index]
        let floor = OutputSpectrumAnalyzer.floor
        let frequency = OutputSpectrumAnalyzer.centers[index]
        let level = db.formatted(.number.precision(.fractionLength(0))) + " dBFS"
        let fill = height * CGFloat((db - floor) / -floor)
        let peak = height * CGFloat((peakHolds[index] - floor) / -floor)
        return ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.04))
            LinearGradient(colors: [Color(red: 0.21, green: 0.67, blue: 0.71),
                                    Color(red: 0.55, green: 0.92, blue: 0.78),
                                    .yellow, SynthControlFinish.amber],
                           startPoint: .bottom, endPoint: .top)
                .mask(alignment: .bottom) { RoundedRectangle(cornerRadius: 2).frame(height: fill) }
            Capsule().fill(peak > 0 ? Color.white : SynthControlFinish.muted.opacity(0.5))
                .frame(height: 2)
                .offset(y: -max(0, peak - 2))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: frequency.formatted(.number.precision(.fractionLength(0))) + " Hz"))
        .accessibilityValue(Text(verbatim: level))
        .accessibilityIdentifier("spectrumBand.\(index)")
        .help(Text(verbatim: frequency.formatted(.number.precision(.fractionLength(0))) + " Hz · " + level))
    }

    private func stage(_ title: LocalizedStringKey, peak: Float, reference: Float) -> some View {
        let db = min(0, max(-60, 20 * log10(max(0.001, peak / reference))))
        return VStack(alignment: .leading, spacing: 3) {
            Text(title).lineLimit(1).minimumScaleFactor(0.8)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.10))
                    Capsule().fill(SynthControlFinish.amber)
                        .frame(width: proxy.size.width * CGFloat((db + 60) / 60))
                }
            }
            .frame(height: 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(verbatim: db.formatted(.number.precision(.fractionLength(0))) + " dB"))
    }

}

struct PianoView_Previews: PreviewProvider {
    static var previews: some View {
        #if os(macOS)
        PianoView(playsAudio: false).frame(width: 960, height: 720)
        #else
        Group {
            PianoView(playsAudio: false)
                .previewDevice("iPhone SE (3rd generation)")
            PianoView(playsAudio: false)
                .previewDevice("iPhone 16 Pro Max")
        }
        #endif
    }
}
