import CoreMIDI
import SwiftUI
import UniformTypeIdentifiers

@main
struct PianoApp: App {
    #if os(macOS)
    @AppStorage("pianoLanguage") private var language = PianoLanguage.system
    #endif

    var body: some Scene {
        #if os(macOS)
        Window(Text(verbatim: language.windowTitle), id: "instrument") {
            PianoView()
                .frame(minWidth: 600, minHeight: 460)
        }
        .defaultSize(width: 960, height: 530)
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
    @StateObject private var filePlayer = MIDIFilePlayer()
    @State private var midiFile: MIDIFile?
    @State private var isSoundTest = false
    @State private var scrubPosition: TimeInterval?
    @State private var showingTranscription = false
    @State private var importingFile = false
    @State private var importKind = FileKind.midi
    @State private var midiImportFailed = false
    @State private var importTask: Task<Void, Never>?
    @State private var presetToSave: PianoTonePreset?
    @State private var presetFilename = ""
    @State private var savingPreset = false
    @State private var pendingPreset: PianoTonePreset?
    @State private var confirmingPreset = false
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

    @ViewBuilder private var instrumentLayout: some View {
        #if os(macOS)
        GeometryReader { proxy in
            VStack(spacing: 8) {
                toneSelection
                ViewThatFits(in: .vertical) {
                    toneControls(width: proxy.size.width - 32)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView { toneControls(width: proxy.size.width - 32) }
                }
                keyLevelPanel
                controls.modifier(PianoReveal(delay: 0.035))
                retryAudio
                keyboard(layout: .full, showLabels: true, miniature: true)
                    .frame(minHeight: 76, idealHeight: 112, maxHeight: 112)
                    .modifier(PianoReveal(delay: 0.07))
                performanceControls.modifier(PianoReveal(delay: 0.105))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxHeight: .infinity)
        }
        #else
        GeometryReader { proxy in
            let wide = proxy.size.width >= 580
            let compact = proxy.size.height < 450
            VStack(spacing: compact ? 8 : 12) {
                if compact {
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: Self.panelGap) {
                            toneSelection
                            ForEach(Self.tonePanels) { tonePanel($0) }
                            keyLevelPanel
                                .frame(width: 300)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    let width = proxy.size.width - 32
                    toneSelection
                    ViewThatFits(in: .vertical) {
                        toneControls(width: width)
                            .fixedSize(horizontal: false, vertical: true)
                        ScrollView {
                            toneControls(width: width)
                        }
                    }
                    .frame(maxHeight: proxy.size.height * 0.48)
                    keyLevelPanel
                }
                retryAudio
                controls.modifier(PianoReveal(delay: 0.035))
                keyboard(layout: KeyboardLayout(octave: octave, whiteCount: wide ? 14 : 7),
                         showLabels: !compact)
                    .frame(maxHeight: 460)
                    .modifier(PianoReveal(delay: 0.07))
                    .id(KeyWindow(octave: octave, wide: wide))
                performanceControls.modifier(PianoReveal(delay: 0.105))
            }
            .frame(maxHeight: .infinity)
            .padding(.horizontal, 16)
            .padding(.vertical, compact ? 8 : 16)
            .onChange(of: wide, initial: true) { _, newValue in
                releaseKeys()
                visibleNotes = newValue ? 14 : 7
                octave = min(octave, maximumOctave)
            }
        }
        #endif
    }

    var body: some View {
        fileDialogs
            .sheet(isPresented: $showingTranscription) {
                AudioTranscriptionView(onPlay: { file in
                    importTask?.cancel()
                    importTask = nil
                    stopFilePlayback()
                    midiFile = file
                    isSoundTest = false
                    if audio.ready {
                        filePlayer.play(file, prepare: prepareFile, receive: receiveFileEvent, finished: releaseFileInput)
                    }
                })
            }
            .alert("Playing the piano", isPresented: $info) {
                Button("OK", role: .cancel) {}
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
                guard playsAudio else { return }
                audio.applyTone(tone.current)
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
            .onChange(of: performance.livePedals, initial: true) { _, pedals in
                audio.setLivePedals(pedals)
            }
            .onDisappear {
                importTask?.cancel()
                wavTask?.cancel()
                if !savingWAV { discardTemporaryWAV() }
                stopFilePlayback()
                midi.stop()
                performance.resetInputs()
                audio.send(.allOff)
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
                case let .success(url): importFile(url, kind: importKind)
                case .failure: showImportError(importKind)
                }
            }
            .alert("Could not open MIDI file", isPresented: $midiImportFailed) {
                Button("OK", role: .cancel) {}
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
                Button("Cancel", role: .cancel) { pendingPreset = nil }
            } message: { _ in
                Text("Replace the tone settings in slot \(tone.active.rawValue)?")
            }
            .alert("Tone preset", isPresented: Binding(
                get: { presetError != nil },
                set: { if !$0 { presetError = nil } }
            ), presenting: presetError) { _ in
                Button("OK", role: .cancel) {}
            } message: { error in
                Text(error.message)
            }
    }

    @ViewBuilder private var retryAudio: some View {
        if audio.unavailable {
            Button("Retry audio", systemImage: "speaker.slash") { audio.start(damper: performance.damper) }
                .font(.callout)
        }
    }

    private func keyboard(layout: KeyboardLayout, showLabels: Bool, miniature: Bool = false) -> some View {
        KeyboardView(layout: layout,
                     pressed: performance.pressed.union(filePlayer.pressed),
                     showLabels: showLabels, miniature: miniature,
                     onTouches: { performance.updateTouches($0, send: audio.send) },
                     onAccessibilityPlay: playAccessibleNote)
    }

    private var toneSelection: some View {
        HStack(alignment: .bottom, spacing: 8) {
            concertSelector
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
            Button("Open tone preset", systemImage: "folder") { chooseFile(.preset) }
        } label: {
            Image(systemName: "doc")
                .frame(width: 44, height: 32)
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
        }
        .frame(maxWidth: 300, alignment: .leading)
    }

    private struct TonePanel: Identifiable {
        let id: String
        let parameters: [PianoParameter]
    }

    private static let panelGap: CGFloat = 6
    private static let tonePanels: [TonePanel] = [
        TonePanel(id: "Tuning", parameters: [.referencePitch, .stretchTuning, .temperament]),
        TonePanel(id: "Voicing", parameters: [.hammer, .brightness, .attackGrain]),
        TonePanel(id: "Strings", parameters: [.unison, .stringDetune, .inharmonicity]),
        TonePanel(id: "Action & pedals", parameters: [.actionNoise, .releaseNoise, .halfPedalResponse, .softPedalDepth, .pedalNoise]),
        TonePanel(id: "Soundboard & space", parameters: [.warmth, .decay, .resonance, .body, .duplexResonance]),
        TonePanel(id: "Touch & travel", parameters: [.touchCurve, .minimumVelocity, .maximumVelocity, .pedalStart, .pedalFull]),
        TonePanel(id: "Listening position", parameters: [.audience, .stereoWidth, .reverb, .roomDecay]),
        TonePanel(id: "Output EQ", parameters: [.eqBass, .eqMid, .eqHigh]),
        TonePanel(id: "Cabinet", parameters: [.cabinetResonance, .cabinetBass, .cabinetMid, .cabinetTreble]),
        TonePanel(id: "Output", parameters: [.lidOpening, .lidReflection, .filterCutoff, .filterSlope, .volume]),
    ]

    private func toneControls(width: CGFloat) -> some View {
        let rows = tonePanelRows(width: width)
        return VStack(alignment: .leading, spacing: Self.panelGap) {
            ForEach(rows.indices, id: \.self) { index in
                HStack(alignment: .top, spacing: Self.panelGap) {
                    ForEach(rows[index]) { tonePanel($0) }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func tonePanelRows(width: CGFloat) -> [[TonePanel]] {
        var rows: [[TonePanel]] = [[]]
        var remaining = width
        for panel in Self.tonePanels {
            let panelWidth = panel.parameters.reduce(CGFloat(16)) { $0 + knobWidth(for: $1) }
                + CGFloat(panel.parameters.count - 1) * 4
            if panelWidth > remaining, rows.last?.isEmpty == false {
                rows.append([])
                remaining = width
            }
            rows[rows.count - 1].append(panel)
            remaining -= panelWidth + Self.panelGap
        }
        return rows
    }

    private func tonePanel(_ panel: TonePanel) -> some View {
        let edge = RoundedRectangle(cornerRadius: 8)
        return VStack(alignment: .leading, spacing: 5) {
            Text(LocalizedStringKey(panel.id))
                .font(SynthControlFinish.legend)
                .foregroundStyle(brass)
                .textCase(.uppercase)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 4) {
                ForEach(panel.parameters, id: \.self) { parameter in
                    Group {
                        switch parameter {
                        case .filterSlope:
                            filterSlopeSwitch
                        case .temperament:
                            temperamentSwitch
                        default:
                            SoundKnob(parameter: parameter, value: tone.current[parameter]) {
                                setToneParameter(parameter, percent: $0)
                            }
                        }
                    }
                    .frame(width: knobWidth(for: parameter))
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.black.opacity(0.18), in: edge)
        .overlay {
            edge.strokeBorder(brass.opacity(0.30), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private func knobWidth(for parameter: PianoParameter) -> CGFloat {
        switch parameter {
        case .temperament: 150
        case .stretchTuning: 58
        case .body, .inharmonicity: 64
        case .actionNoise, .releaseNoise, .halfPedalResponse: 52
        case .brightness, .resonance, .reverb, .filterSlope, .softPedalDepth,
             .cabinetResonance, .cabinetBass, .cabinetMid, .cabinetTreble: 54
        default: 46
        }
    }

    private var temperamentSwitch: some View {
        let control = PianoParameter.temperament
        let index = Int(control.displayed(Float(tone.current[control])).rounded())
        let selected = PianoTemperament(rawValue: index) ?? .equal
        return VStack(spacing: 1) {
            Text("Temperament")
                .accessibilityHidden(true)
            HStack(spacing: 3) {
                ForEach(PianoTemperament.allCases, id: \.self) { mode in
                    let active = mode == selected
                    let edge = RoundedRectangle(cornerRadius: 6)
                    Button {
                        setToneParameter(control, percent: Int(control.normalized(Float(mode.rawValue))))
                    } label: {
                        Text(LocalizedStringKey(mode.shortTitle))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(active ? SynthControlFinish.amber : SynthControlFinish.ink)
                            .padding(.horizontal, 2)
                            .frame(width: 48, height: 28)
                            .background(LinearGradient(colors: [Color(white: 0.20), Color(white: 0.07)],
                                                       startPoint: .top, endPoint: .bottom), in: edge)
                            .overlay { edge.strokeBorder(brass.opacity(active ? 0.68 : 0.20), lineWidth: 1) }
                            .frame(height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PianoButtonStyle())
                    .accessibilityLabel(Text(LocalizedStringKey(mode.title)))
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .help(Text(LocalizedStringKey(mode.title)))
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Temperament"))
        }
        .font(SynthControlFinish.legend)
        .foregroundStyle(SynthControlFinish.ink)
    }

    private var maximumOctave: Int { visibleNotes == 14 ? 6 : 7 }

    private var controls: some View {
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
                Slider(value: $performance.velocity, in: 5...100, step: 1) {
                    Text("Velocity")
                }
                .tint(SynthControlFinish.amber)
                .accessibilityValue(Text(verbatim: "\(Int((performance.velocity * 1.27).rounded()))"))
            }

            pedalToggle("speaker.wave.1", label: "Soft pedal", isOn: Binding(
                get: { performance.softPedal },
                set: { performance.setSoftPedal($0, send: audio.send) }
            ))
            HStack(spacing: 0) {
                languageMenu
                iconButton("info.circle", label: "Playing the piano") { info = true }
            }
        }
    }

    private var languageMenu: some View {
        Menu {
            Picker("Language", selection: $language) {
                ForEach(PianoLanguage.allCases, id: \.self) { option in
                    option.label.tag(option)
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

    private var performanceControls: some View {
        VStack(spacing: 3) {
            if let midiFile {
                midiTransport(midiFile)
            }
            damperControl
        }
    }

    private func midiTransport(_ file: MIDIFile) -> some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let position = min(file.duration, scrubPosition ?? filePlayer.currentPosition)
            let elapsed = playbackTime(position)
            let total = playbackTime(file.duration)
            HStack(spacing: 8) {
                Text(verbatim: elapsed).accessibilityHidden(true)
                if filePlayer.preparing {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel(Text("Preparing playback"))
                }
                Slider(value: Binding(
                    get: { position },
                    set: { value in
                        if scrubPosition != nil {
                            scrubPosition = value
                        } else {
                            seek(file, to: value)
                        }
                    }
                ), in: 0...max(file.duration, 0.001)) {
                    Text("MIDI playback position")
                } onEditingChanged: { editing in
                    if editing {
                        scrubPosition = position
                    } else if let target = scrubPosition {
                        scrubPosition = nil
                        seek(file, to: target)
                    }
                }
                .tint(SynthControlFinish.amber)
                .accessibilityValue(Text("\(elapsed) of \(total)"))
                Text(verbatim: total).accessibilityHidden(true)
            }
            .font(SynthControlFinish.legend)
            .foregroundStyle(SynthControlFinish.ink)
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
        filePlayer.seek(file, to: time, release: stopFileSound, prepare: prepareFile,
                        receive: receiveFileEvent, finished: releaseFileInput)
    }

    private var damperControl: some View {
        let percent = performance.damper.formatted(.percent.precision(.fractionLength(0)).locale(language.locale))
        return HStack(spacing: 6) {
            soundTestButton
            midiFileMenu
            pedalToggle("pianokeys", label: "Sostenuto pedal", isOn: Binding(
                get: { performance.sostenuto },
                set: { performance.setSostenuto($0, send: audio.send) }
            ))
            let damperSwitch = Binding(
                get: { performance.pedal > 0 },
                set: { performance.pedal = $0 ? 100 : 0 }
            )
            Toggle("Toggle damper pedal", isOn: damperSwitch)
                .toggleStyle(SynthSwitchStyle(symbol: "waveform.path", light: Double(performance.damper)))
                .accessibilityValue(Text(percent))
                .help(Text("Toggle damper pedal"))
            Slider(value: $performance.pedal, in: 0...100, step: 1) {
                Text("Damper pedal")
            }
            .tint(SynthControlFinish.amber)
            .accessibilityValue(Text(percent))
            Text(percent)
                .font(SynthControlFinish.legend)
                .foregroundStyle(SynthControlFinish.muted)
                .frame(minWidth: 42, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .onChange(of: performance.pedal) { _, _ in audio.send(.damper(performance.damper)) }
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

    private var soundTestButton: some View {
        let testing = isSoundTest && filePlayer.playing
        let label: LocalizedStringKey = testing ? "Stop Clair de lune" : "Test sound with Clair de lune"
        return iconButton(testing ? "stop.fill" : "play.circle", label: label) {
            if testing {
                stopFilePlayback()
                return
            }
            guard let url = Bundle.main.url(forResource: "clair-de-lune", withExtension: "mid"),
                  let demo = try? MIDIFile(name: "Clair de lune", data: Data(contentsOf: url)) else {
                midiImportFailed = true
                return
            }
            stopFilePlayback()
            midiFile = demo
            isSoundTest = true
            filePlayer.play(demo, prepare: prepareFile, receive: receiveFileEvent, finished: releaseFileInput)
        }
        .disabled(!audio.ready)
        .help(Text(label))
    }

    private var midiFileMenu: some View {
        Menu {
            if let midiFile {
                Text(verbatim: midiFile.name)
                if filePlayer.playing {
                    Button("Stop MIDI playback", systemImage: "stop.fill", action: stopFilePlayback)
                } else {
                    Button("Play MIDI file", systemImage: "play.fill") {
                        filePlayer.play(midiFile, prepare: prepareFile, receive: receiveFileEvent, finished: releaseFileInput)
                    }
                    .disabled(!audio.ready)
                }
                if wavTask == nil {
                    Button("Export WAV", systemImage: "waveform.badge.plus") { exportWAV(midiFile) }
                        .disabled(temporaryWAV != nil)
                } else {
                    Button("Cancel WAV export", systemImage: "xmark.circle") { wavTask?.cancel() }
                }
            }
            Button("Open MIDI file", systemImage: "folder") { chooseFile(.midi) }
            Button("Audio to MIDI", systemImage: "waveform") { showingTranscription = true }
        } label: {
            Group {
                if wavTask != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: filePlayer.playing ? "play.circle.fill" : "music.note.list")
                }
            }
            .frame(width: 44, height: 44)
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .foregroundStyle(brass)
        .accessibilityLabel(wavTask == nil ? Text("MIDI file") : Text("Exporting WAV"))
        .help(wavTask == nil ? Text("MIDI file") : Text("Exporting WAV"))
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

        func load(_ url: URL) throws -> ImportedFile {
            switch self {
            case .midi: .midi(try MIDIFile(url: url))
            case .preset: .preset(try PianoTonePreset(url: url))
            }
        }
    }

    private enum ImportedFile: Sendable {
        case midi(MIDIFile)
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

    private func showImportError(_ kind: FileKind, error: (any Error)? = nil) {
        if kind == .midi {
            midiImportFailed = true
        } else if let error = error as? PianoTonePreset.ReadError, case .unsupportedVersion = error {
            presetError = .version
        } else {
            presetError = .open
        }
    }

    private func importFile(_ url: URL, kind: FileKind) {
        importTask?.cancel()
        importTask = Task { @MainActor in
            let load = Task.detached(priority: .userInitiated) { try kind.load(url) }
            do {
                let file = try await withTaskCancellationHandler {
                    try await load.value
                } onCancel: {
                    load.cancel()
                }
                try Task.checkCancellation()
                switch file {
                case let .midi(midi):
                    stopFilePlayback()
                    midiFile = midi
                    isSoundTest = false
                case let .preset(preset):
                    pendingPreset = preset
                    confirmingPreset = true
                }
            } catch {
                if !Task.isCancelled { showImportError(kind, error: error) }
            }
        }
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

    private func prepareFile(_ file: MIDIFile, at time: TimeInterval) async -> Set<Int>? {
        await audio.prepareFile(file, at: time, tone: tone.current)
    }

    private func receiveFileEvent(_ event: PianoMIDI) {
        // CoreMIDI's endpoint 0 is invalid and reserved here for file playback.
        performance.receive(event, from: 0, send: audio.send)
    }

    private func releaseFileInput() {
        performance.disconnect(0, send: audio.send)
    }

    private func pedalToggle(_ symbol: String, label: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) { Text(label) }
            .toggleStyle(SynthSwitchStyle(symbol: symbol))
            .help(Text(label))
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

    #if os(macOS)
    var windowTitle: String {
        let bundle = Bundle.main
        if self != .system, let url = bundle.url(forResource: rawValue, withExtension: "lproj"),
           let localized = Bundle(url: url) {
            return localized.localizedString(forKey: "Piano", value: "Piano", table: nil)
        }
        return bundle.localizedString(forKey: "Piano", value: "Piano", table: nil)
    }
    #endif
}

// Palette and rotary styling adapted from Synth's InstrumentFinish and FXKnob.
private enum SynthControlFinish {
    static let ink = Color(red: 0.83, green: 0.84, blue: 0.77)
    static let muted = Color(red: 0.62, green: 0.66, blue: 0.64)
    static let amber = Color(red: 1, green: 0.61, blue: 0.25)
    static let legend = Font.system(size: 9, weight: .semibold, design: .monospaced)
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

private struct SynthSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let symbol: String
    var light: Double? = nil

    func makeBody(configuration: Configuration) -> some View {
        let intensity = light ?? (configuration.isOn ? 1 : 0)
        Button {
            configuration.isOn.toggle()
        } label: {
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
    let update: (Int) -> Void
    @State private var dragStart: Int?
    private var readout: String {
        if parameter == .lidOpening {
            let position: String.LocalizationValue = value == 0 ? "Closed" : value == 50 ? "Half-open" : "Open"
            return String(localized: position, locale: locale)
        }
        let amount = parameter.displayed(Float(value))
        switch parameter {
        case .minimumVelocity, .maximumVelocity: return String(Int(amount.rounded()))
        case .stringDetune: return amount.formatted(.number.precision(.fractionLength(1)).locale(locale)) + " ¢"
        case .referencePitch: return amount.formatted(.number.precision(.fractionLength(1)).locale(locale)) + " Hz"
        case .roomDecay: return amount.formatted(.number.precision(.fractionLength(2)).locale(locale)) + " s"
        case .eqBass, .eqMid, .eqHigh: return amount.formatted(.number.precision(.fractionLength(1)).locale(locale)) + " dB"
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
        case .referencePitch: "A4"
        default: LocalizedStringKey(parameter.title)
        }
    }

    private var helpLabel: LocalizedStringKey {
        switch parameter {
        case .filterCutoff: "Low-pass filter. At 100%, the filter is bypassed."
        case .warmth: "Softens the attack and adds low-mid body. Set to 0% for the original voicing."
        case .attackGrain: "Adds felt texture and slight differences in how the hammer strikes each string. Stronger strokes bring it out."
        case .referencePitch: "Sets the pitch of A4 in hertz."
        case .stretchTuning: "Adjusts how flat the bass and how sharp the treble are relative to A4."
        default: LocalizedStringKey(parameter.title)
        }
    }

    var body: some View {
        let label = LocalizedStringKey(parameter.title)
        VStack(spacing: 1) {
            Text(panelLabel)
                .font(SynthControlFinish.legend)
                .foregroundStyle(SynthControlFinish.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            knob
            Text(readout)
                .font(SynthControlFinish.legend)
                .foregroundStyle(SynthControlFinish.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(readout))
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
                Slider(value: Binding(get: { db }, set: { setLevel(selected, $0) }), in: -6...6, step: 0.25) {
                    Text("Key levels")
                }
                .labelsHidden()
                .accessibilityValue(Text(verbatim: db.formatted() + " dB"))
                .tint(SynthControlFinish.amber)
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
        TimelineView(.periodic(from: .now, by: audio.ready ? 1.0 / 15 : 1)) { _ in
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

private struct KeyWindow: Hashable {
    let octave: Int
    let wide: Bool
}

struct PianoView_Previews: PreviewProvider {
    static var previews: some View {
        #if os(macOS)
        PianoView(playsAudio: false).frame(width: 960, height: 530)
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
