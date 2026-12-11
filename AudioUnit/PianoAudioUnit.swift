import AVFoundation
import AudioToolbox
import CoreMIDI

@objc(PianoAUFactory)
final class PianoAUFactory: NSObject, AUAudioUnitFactory {
    func beginRequest(with context: NSExtensionContext) {}

    func createAudioUnit(with description: AudioComponentDescription) throws -> AUAudioUnit {
        try PianoAudioUnit(componentDescription: description, options: [])
    }
}

final class PianoAudioUnit: AUAudioUnit {
    private let output: AUAudioUnitBus
    private var outputs: AUAudioUnitBusArray!
    private var inputs: AUAudioUnitBusArray!
    private var renderer: InstrumentRender?
    private let parameters = PianoParameters()

    override init(componentDescription: AudioComponentDescription,
                  options: AudioComponentInstantiationOptions = []) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        output = try AUAudioUnitBus(format: format)
        try super.init(componentDescription: componentDescription, options: options)
        output.maximumChannelCount = 2
        outputs = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [output])
        inputs = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [])

        let bundle = Bundle(for: PianoAUFactory.self)
        let controls = PianoParameter.allCases.map { control in
            let unit: AudioUnitParameterUnit
            switch control {
            case .filterSlope, .concertGrand, .temperament: unit = .indexed
            case .referencePitch: unit = .hertz
            case .stringDetune: unit = .cents
            case .roomDecay: unit = .seconds
            case .eqBass, .eqMid, .eqHigh: unit = .decibels
            case .minimumVelocity, .maximumVelocity: unit = .generic
            default: unit = .percent
            }
            let valueStrings: [String]?
            switch control {
            case .filterSlope: valueStrings = ["12 dB/oct", "24 dB/oct"]
            case .concertGrand: valueStrings = ConcertGrand.allCases.map(\.name)
            case .temperament:
                valueStrings = PianoTemperament.allCases.map {
                    NSLocalizedString($0.title, bundle: bundle, comment: "")
                }
            default: valueStrings = nil
            }
            let parameter = AUParameterTree.createParameter(
                withIdentifier: control.identifier,
                name: NSLocalizedString(control.title, bundle: bundle, comment: ""),
                address: AUParameterAddress(control.rawValue), min: control.displayRange.lowerBound,
                max: control.displayRange.upperBound, unit: unit,
                unitName: nil, flags: [.flag_IsReadable, .flag_IsWritable],
                valueStrings: valueStrings, dependentParameters: nil
            )
            parameter.value = control.displayed(Float(control.defaultPercent))
            return parameter
        }
        let keys = PianoParameters.notes.map { note in
            AUParameterTree.createParameter(withIdentifier: "keyLevel\(note)", name: noteName(note),
                address: AUParameterAddress(PianoParameters.keyAddressBase + note), min: -6, max: 6,
                unit: .decibels, unitName: nil, flags: [.flag_IsReadable, .flag_IsWritable],
                valueStrings: nil, dependentParameters: nil)
        }
        let group = AUParameterTree.createGroup(withIdentifier: "keyLevels",
            name: NSLocalizedString("Key levels", bundle: bundle, comment: ""), children: keys)
        let tree = AUParameterTree.createTree(withChildren: controls + [group as AUParameterNode])
        tree.implementorValueObserver = { [parameters] parameter, value in
            parameters.setHostValue(at: parameter.address, value: value)
        }
        tree.implementorValueProvider = { [parameters] parameter in
            if let control = UInt32(exactly: parameter.address).flatMap(PianoParameter.init(rawValue:)) {
                return control.displayed(parameters.get(control))
            }
            guard let note = PianoParameters.note(at: parameter.address) else { return 0 }
            return parameters.keyLevel(note)
        }
        parameterTree = tree
        super.currentPreset = Self.factoryPreset(for: .f1)
    }

    override var inputBusses: AUAudioUnitBusArray { inputs }
    override var outputBusses: AUAudioUnitBusArray { outputs }
    override var channelCapabilities: [NSNumber]? { [0, 1, 0, 2] }

    override var factoryPresets: [AUAudioUnitPreset]? {
        ConcertGrand.allCases.map(Self.factoryPreset(for:))
    }

    override var supportsUserPresets: Bool { true }

    override var currentPreset: AUAudioUnitPreset? {
        get { super.currentPreset }
        set {
            guard let preset = newValue else {
                super.currentPreset = nil
                return
            }
            if preset.number < 0 {
                guard let state = try? presetState(for: preset) else { return }
                fullStateForDocument = state
                super.currentPreset = preset
                return
            }
            guard let voicing = ConcertGrand(rawValue: preset.number), let tree = parameterTree else { return }
            applyFactoryPreset(voicing, to: tree)
            super.currentPreset = Self.factoryPreset(for: voicing)
        }
    }

    private static func factoryPreset(for voicing: ConcertGrand) -> AUAudioUnitPreset {
        let preset = AUAudioUnitPreset()
        preset.number = voicing.rawValue
        preset.name = voicing == .f1
            ? NSLocalizedString("Factory defaults", bundle: Bundle(for: PianoAUFactory.self), comment: "AUv3 reset preset")
            : voicing.name
        return preset
    }

    private func applyFactoryPreset(_ voicing: ConcertGrand, to tree: AUParameterTree) {
        for control in PianoParameter.allCases {
            let value = control == .concertGrand ? Float(voicing.rawValue) : control.displayed(Float(control.defaultPercent))
            tree.parameter(withAddress: AUParameterAddress(control.rawValue))?.value = value
        }
        for note in PianoParameters.notes {
            tree.parameter(withAddress: AUParameterAddress(PianoParameters.keyAddressBase + note))?.value = 0
        }
    }

    override func shouldChange(to format: AVAudioFormat, for bus: AUAudioUnitBus) -> Bool {
        bus === output && Self.supports(format)
    }

    override func allocateRenderResources() throws {
        guard Self.supports(output.format), maximumFramesToRender > 0 else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        try super.allocateRenderResources()
        renderer = InstrumentRender(sampleRate: output.format.sampleRate, capacity: maximumFramesToRender)
    }

    override func deallocateRenderResources() {
        renderer = nil
        super.deallocateRenderResources()
    }

    override func reset() {
        super.reset()
        renderer?.clear()
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        { [weak self] flags, timestamp, count, bus, output, events, _ in
            guard let self, let renderer = self.renderer else { return kAudioUnitErr_Uninitialized }
            guard bus == 0 else { return kAudioUnitErr_InvalidElement }
            guard count <= renderer.capacity else { return kAudioUnitErr_TooManyFramesToProcess }
            flags.pointee.remove(.unitRenderAction_OutputIsSilence)
            self.parameters.apply(to: renderer.model)
            return renderer.render(frames: count, time: timestamp.pointee.mSampleTime, output: output,
                                   events: events, parameters: self.parameters)
        }
    }

    private static func supports(_ format: AVAudioFormat) -> Bool {
        (44_100...96_000).contains(format.sampleRate) &&
            (1...2).contains(format.channelCount) &&
            format.commonFormat == .pcmFormatFloat32 && !format.isInterleaved
    }
}

private extension PianoParameters {
    static func note(at address: AUParameterAddress) -> Int? {
        guard let index = Int(exactly: address) else { return nil }
        let note = index - keyAddressBase
        return notes.contains(note) ? note : nil
    }

    func setHostValue(at address: AUParameterAddress, value: Float, model: PianoModel? = nil) {
        if let control = UInt32(exactly: address).flatMap(PianoParameter.init(rawValue:)),
           let percent = set(control, control.normalized(value)) {
            model?.setParameter(control, percent: percent)
        } else if let note = Self.note(at: address) {
            setKeyLevel(note, db: value)
        }
    }
}

/// Per-instance render state. The host serializes render and resource lifecycle calls.
private final class InstrumentRender {
    let model: PianoModel
    let capacity: AUAudioFrameCount
    private let scratchLeft: UnsafeMutablePointer<Float>
    private let scratchRight: UnsafeMutablePointer<Float>
    private var keys = [UInt16](repeating: 0, count: 128)
    private var soft = false

    init(sampleRate: Double, capacity: AUAudioFrameCount) {
        self.capacity = capacity
        model = PianoModel(sampleRate: sampleRate)
        scratchLeft = .allocate(capacity: Int(capacity))
        scratchRight = .allocate(capacity: Int(capacity))
    }

    deinit {
        scratchLeft.deallocate()
        scratchRight.deallocate()
    }

    func clear() {
        model.releaseAll()
        for note in keys.indices { keys[note] = 0 }
        soft = false
    }

    func render(frames: AUAudioFrameCount, time: Float64, output: UnsafeMutablePointer<AudioBufferList>,
                events: UnsafePointer<AURenderEvent>?, parameters: PianoParameters) -> AUAudioUnitStatus {
        let buffers = UnsafeMutableAudioBufferListPointer(output)
        guard (1...2).contains(buffers.count) else { return kAudioUnitErr_FormatNotSupported }
        let size = frames * UInt32(MemoryLayout<Float>.stride)
        for index in buffers.indices {
            if buffers[index].mData == nil {
                buffers[index].mData = UnsafeMutableRawPointer(index == 0 ? scratchLeft : scratchRight)
            } else if buffers[index].mDataByteSize < size {
                return kAudio_ParamError
            }
            buffers[index].mDataByteSize = size
        }
        let left = buffers[0].mData!.assumingMemoryBound(to: Float.self)
        let right = buffers.count == 2 ? buffers[1].mData!.assumingMemoryBound(to: Float.self) : scratchRight

        var rendered = 0
        var event = events
        while let current = event {
            let head = current.pointee.head
            let timeOffset = Double(head.eventSampleTime) - time
            if timeOffset.isFinite && timeOffset >= Double(frames) { break }
            let offset = max(rendered, timeOffset > 0 && timeOffset.isFinite ? Int(timeOffset) : 0)
            if offset > rendered {
                model.render(left + rendered, right + rendered, frames: UInt32(offset - rendered))
                rendered = offset
            }
            switch head.eventType {
            case .MIDI:
                let midi = current.pointee.MIDI
                if midi.length == 3, let message = PianoMIDI(status: midi.data.0, first: midi.data.1, second: midi.data.2) {
                    handle(message, parameters: parameters)
                }
            case .parameter, .parameterRamp:
                let parameter = current.pointee.parameter
                parameters.setHostValue(at: parameter.parameterAddress, value: parameter.value, model: model)
            default:
                break
            }
            event = head.next.map { UnsafePointer($0) }
        }
        model.render(left + rendered, right + rendered, frames: frames - UInt32(rendered))
        if buffers.count == 1 {
            for index in 0..<Int(frames) { left[index] = (left[index] + right[index]) * 0.5 }
        }
        return noErr
    }

    private func handle(_ event: PianoMIDI, parameters: PianoParameters) {
        switch event {
        case let .press(channel, note, velocity):
            keys[note] |= UInt16(1) << channel
            model.noteOn(note, velocity: Float(velocity) / 127, soft: soft, levelDB: parameters.keyLevel(note))
        case let .release(channel, note, velocity):
            keys[note] &= ~(UInt16(1) << channel)
            if keys[note] == 0 { model.noteOff(note, velocity: velocity.map { Float($0) / 127 } ?? 0.5) }
        case let .damper(value):
            model.sustain(Float(value) / 127)
        case let .sostenuto(down, capture):
            model.sostenuto(down, capture: capture)
        case let .soft(down):
            soft = down
            model.softPedal(down)
        case .panic:
            clear()
        }
    }
}
