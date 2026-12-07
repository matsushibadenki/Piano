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
    @AppStorage(PianoParameter.filterSlope.storageKey) private var filterSlope = PianoParameter.filterSlope.defaultPercent
    @StateObject private var filePlayer = MIDIFilePlayer()
    @State private var midiFile: MIDIFile?
    @State private var isSoundTest = false
    @State private var scrubPosition: TimeInterval?
    @State private var importingMIDI = false
    @State private var midiImportFailed = false
    @State private var importTask: Task<Void, Never>?
    @State private var info = false
    @State private var visibleNotes = 14
    var playsAudio = true

    private let brass = Color(red: 0.94, green: 0.75, blue: 0.47)

    @ViewBuilder private var instrumentLayout: some View {
        #if os(macOS)
        GeometryReader { proxy in
            VStack(spacing: 8) {
                ViewThatFits(in: .vertical) {
                    toneControls(width: proxy.size.width - 32)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView { toneControls(width: proxy.size.width - 32) }
                }
                KeyLevelPanel(audio: audio)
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
                            ForEach(Self.tonePanels) { tonePanel($0) }
                            KeyLevelPanel(audio: audio)
                                .frame(width: 300)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    let width = proxy.size.width - 32
                    ViewThatFits(in: .vertical) {
                        toneControls(width: width)
                            .fixedSize(horizontal: false, vertical: true)
                        ScrollView {
                            toneControls(width: width)
                        }
                    }
                    .frame(maxHeight: proxy.size.height * 0.48)
                    KeyLevelPanel(audio: audio)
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
                for parameter in PianoParameter.allCases {
                    let percent = UserDefaults.standard.object(forKey: parameter.storageKey) as? Int
                    audio.setParameter(parameter, percent: percent ?? parameter.defaultPercent)
                }
                for note in PianoParameters.notes {
                    let db = UserDefaults.standard.float(forKey: PianoParameters.keyStorage(note))
                    audio.setKeyLevel(note, db: db)
                }
                midi.start(receive: receiveMIDI) { source in
                    performance.disconnect(source, send: audio.send)
                }
                if phase == .active { audio.start(damper: performance.damper) }
            }
            .onDisappear {
                importTask?.cancel()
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
            .fileImporter(isPresented: $importingMIDI, allowedContentTypes: [.midi]) { result in
                guard case let .success(url) = result else {
                    midiImportFailed = true
                    return
                }
                importMIDI(url)
            }
            .alert("Could not open MIDI file", isPresented: $midiImportFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Choose a standard MIDI file with playable piano notes.")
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

    @ViewBuilder private var retryAudio: some View {
        if audio.unavailable {
            Button("Retry audio", systemImage: "speaker.slash") { audio.start(damper: performance.damper) }
                .font(.callout)
        }
    }

    private func keyboard(layout: KeyboardLayout, showLabels: Bool, miniature: Bool = false) -> some View {
        KeyboardView(layout: layout,
                     pressed: performance.pressed,
                     showLabels: showLabels, miniature: miniature,
                     onTouches: { performance.updateTouches($0, send: audio.send) },
                     onAccessibilityPlay: playAccessibleNote)
    }

    private struct TonePanel: Identifiable {
        let id: String
        let parameters: [PianoParameter]
    }

    private static let panelGap: CGFloat = 6
    private static let tonePanels: [TonePanel] = [
        TonePanel(id: "Voicing", parameters: [.hammer, .brightness, .unison, .inharmonicity, .duplexResonance]),
        TonePanel(id: "Action & pedals", parameters: [.actionNoise, .releaseNoise, .halfPedalResponse, .softPedalDepth, .pedalNoise]),
        TonePanel(id: "Soundboard & space", parameters: [.decay, .resonance, .body]),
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
                        if parameter == .filterSlope {
                            filterSlopeSwitch
                        } else {
                            SoundKnob(parameter: parameter) {
                                audio.setParameter(parameter, percent: $0)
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
        case .body, .inharmonicity: 64
        case .actionNoise, .releaseNoise, .halfPedalResponse: 52
        case .brightness, .resonance, .reverb, .filterSlope, .softPedalDepth,
             .cabinetResonance, .cabinetBass, .cabinetMid, .cabinetTreble: 54
        default: 46
        }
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
        filePlayer.seek(file, to: time, release: releaseFileInput,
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
        let steep = Binding(
            get: { filterSlope >= 50 },
            set: { filterSlope = $0 ? 100 : 0 }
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
        .onChange(of: filterSlope, initial: true) { _, value in
            audio.setParameter(.filterSlope, percent: value)
        }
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
            filePlayer.play(demo, receive: receiveFileEvent, finished: releaseFileInput)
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
                        filePlayer.play(midiFile, receive: receiveFileEvent, finished: releaseFileInput)
                    }
                    .disabled(!audio.ready)
                }
            }
            Button("Open MIDI file", systemImage: "folder") { importingMIDI = true }
        } label: {
            Image(systemName: filePlayer.playing ? "play.circle.fill" : "music.note.list")
                .frame(width: 44, height: 44)
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .foregroundStyle(brass)
        .accessibilityLabel(Text("MIDI file"))
        .help(Text("MIDI file"))
    }

    private func importMIDI(_ url: URL) {
        importTask?.cancel()
        importTask = Task { @MainActor in
            let load = Task.detached(priority: .userInitiated) { try MIDIFile(url: url) }
            do {
                let file = try await withTaskCancellationHandler {
                    try await load.value
                } onCancel: {
                    load.cancel()
                }
                try Task.checkCancellation()
                stopFilePlayback()
                midiFile = file
                isSoundTest = false
            } catch {
                if !Task.isCancelled { midiImportFailed = true }
            }
        }
    }

    private func stopFilePlayback() {
        scrubPosition = nil
        if filePlayer.playing { releaseFileInput() }
        filePlayer.stop()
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
    let update: (Int) -> Void
    @AppStorage private var percent: Int
    @State private var dragStart: Int?

    init(parameter: PianoParameter, update: @escaping (Int) -> Void) {
        self.parameter = parameter
        self.update = update
        _percent = AppStorage(wrappedValue: parameter.defaultPercent, parameter.storageKey)
    }

    private var value: Int { Int(parameter.boundedPercent(Float(percent))) }
    private var readout: String {
        if parameter == .lidOpening {
            let position: String.LocalizationValue = value == 0 ? "Closed" : value == 50 ? "Half-open" : "Open"
            return String(localized: position, locale: locale)
        }
        let amount = parameter.displayed(Float(value))
        switch parameter {
        case .minimumVelocity, .maximumVelocity: return String(Int(amount.rounded()))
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
            let step = max(2, parameter.step)
            switch direction {
            case .increment: setValue(value + step)
            case .decrement: setValue(value - step)
            @unknown default: break
            }
        }
        .help(parameter == .filterCutoff ? Text("Low-pass filter. At 100%, the filter is bypassed.") : Text(label))
        .onChange(of: percent, initial: true) { _, value in update(value) }
    }

    private func setValue(_ requested: Int) {
        percent = Int(parameter.boundedPercent(Float(requested)))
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
        .onTapGesture(count: 2) { percent = parameter.defaultPercent }
    }
}

private struct KeyLevelPanel: View {
    let audio: PianoAudio
    @State private var selected = 60
    @State private var levels = [Float](repeating: 0, count: PianoParameters.notes.count)

    private let first = PianoParameters.notes.lowerBound
    private var db: Float { levels[selected - first] }

    private func setLevel(_ value: Float) {
        levels[selected - first] = value
        UserDefaults.standard.set(value, forKey: PianoParameters.keyStorage(selected))
        audio.setKeyLevel(selected, db: value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("Key levels").textCase(.uppercase)
                Stepper(value: $selected, in: PianoParameters.notes) {
                    Text(verbatim: noteName(selected))
                }
                .fixedSize()
                Slider(value: Binding(get: { db }, set: setLevel), in: -6...6, step: 0.25) {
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
        .onAppear {
            levels = PianoParameters.notes.map {
                let value = UserDefaults.standard.float(forKey: PianoParameters.keyStorage($0))
                return value.isFinite ? min(6, max(-6, value)) : 0
            }
        }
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
