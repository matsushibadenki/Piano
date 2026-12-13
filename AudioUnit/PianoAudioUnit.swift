import AVFoundation
import AudioToolbox
import CoreMIDI
import Synchronization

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
    private let hostOverrides = Atomic<UInt64>(0)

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
            case .filterSlope, .concertGrand, .temperament, .roomProfile: unit = .indexed
            case .referencePitch, .eqBassFrequency, .eqMidFrequency, .eqHighFrequency: unit = .hertz
            case .stringDetune: unit = .cents
            case .roomDecay: unit = .seconds
            case .eqBass, .eqMid, .eqHigh: unit = .decibels
            case .minimumVelocity, .maximumVelocity, .eqBassQ, .eqMidQ, .eqHighQ: unit = .generic
            default: unit = .percent
            }
            let valueStrings: [String]?
            switch control {
            case .filterSlope: valueStrings = ["12 dB/oct", "24 dB/oct"]
            case .concertGrand: valueStrings = ConcertGrand.allCases.map(\.name)
            case .roomProfile:
                valueStrings = PianoRoomProfile.allCases.map {
                    NSLocalizedString($0.title, bundle: bundle, comment: "")
                }
            case .temperament:
                valueStrings = PianoTemperament.allCases.map {
                    NSLocalizedString($0.title, bundle: bundle, comment: "")
                }
            default: valueStrings = nil
            }
            var flags: AudioUnitParameterOptions = [.flag_IsReadable, .flag_IsWritable]
            if control.automationMask != 0 { flags.insert(.flag_CanRamp) }
            let parameter = AUParameterTree.createParameter(
                withIdentifier: control.identifier,
                name: NSLocalizedString(control.title, bundle: bundle, comment: ""),
                address: AUParameterAddress(control.rawValue), min: control.displayRange.lowerBound,
                max: control.displayRange.upperBound, unit: unit,
                unitName: nil, flags: flags,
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
        tree.implementorValueObserver = { [parameters, weak self] parameter, value in
            if let control = parameters.setHostValue(at: parameter.address, value: value),
               control.automationMask != 0 {
                _ = self?.hostOverrides.bitwiseOr(control.automationMask, ordering: .releasing)
            }
        }
        tree.implementorValueProvider = { [parameters] parameter in
            if let control = PianoParameter(address: parameter.address) {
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
    override var audioUnitMIDIProtocol: MIDIProtocolID { ._2_0 }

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
                guard !preset.name.isEmpty,
                      let saved = userPresets.first(where: { $0.name == preset.name }),
                      let state = try? presetState(for: saved) else { return }
                fullStateForDocument = state
                super.currentPreset = saved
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
        renderer?.reset()
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        { [weak self] flags, timestamp, count, bus, output, events, _ in
            guard let self, let renderer = self.renderer else { return kAudioUnitErr_Uninitialized }
            guard bus == 0 else { return kAudioUnitErr_InvalidElement }
            guard count <= renderer.capacity else { return kAudioUnitErr_TooManyFramesToProcess }
            flags.pointee.remove(.unitRenderAction_OutputIsSilence)
            let overrides = self.hostOverrides.exchange(0, ordering: .acquiringAndReleasing)
            let status = renderer.render(frames: count, time: timestamp.pointee.mSampleTime, output: output,
                                         events: events, parameters: self.parameters, overrides: overrides)
            if status != noErr, overrides != 0 {
                _ = self.hostOverrides.bitwiseOr(overrides, ordering: .releasing)
            }
            return status
        }
    }

    private static func supports(_ format: AVAudioFormat) -> Bool {
        (44_100...96_000).contains(format.sampleRate) &&
            (1...2).contains(format.channelCount) &&
            format.commonFormat == .pcmFormatFloat32 && !format.isInterleaved
    }
}

private extension PianoParameter {
    init?(address: AUParameterAddress) {
        guard let rawValue = UInt32(exactly: address) else { return nil }
        self.init(rawValue: rawValue)
    }

    var automationMask: UInt64 {
        // Continuous controls that affect the sound of notes already playing.
        switch self {
        case .volume, .quietCompensation, .brightness, .warmth, .body, .resonance,
             .reverb, .stereoWidth, .audience, .filterCutoff, .eqBass, .eqMid, .eqHigh,
             .eqBassFrequency, .eqMidFrequency, .eqHighFrequency, .eqBassQ, .eqMidQ, .eqHighQ:
            return UInt64(1) << rawValue
        default:
            return 0
        }
    }
}

private extension PianoParameters {
    static func note(at address: AUParameterAddress) -> Int? {
        guard let index = Int(exactly: address) else { return nil }
        let note = index - keyAddressBase
        return notes.contains(note) ? note : nil
    }

    @discardableResult
    func setHostValue(at address: AUParameterAddress, value: Float, model: PianoModel? = nil) -> PianoParameter? {
        if let control = PianoParameter(address: address),
           let percent = set(control, control.normalized(value)) {
            model?.setParameter(control, percent: percent)
            return control
        } else if let note = Self.note(at: address) {
            setKeyLevel(note, db: value)
        }
        return nil
    }
}

/// Per-instance render state. The host serializes render and resource lifecycle calls.
private final class InstrumentRender {
    private typealias MIDIContext = (renderer: InstrumentRender, parameters: PianoParameters)

    private struct Ramp {
        static let unused = Ramp(firstFrame: 0, endFrame: 0, start: 0, target: 0)

        let firstFrame: UInt64
        let endFrame: UInt64
        let start: Float
        let target: Float

        func value(at frame: UInt64) -> Float {
            if frame >= endFrame { return target }
            let elapsed = Float(frame - firstFrame)
            return start + (target - start) * (elapsed / Float(endFrame - firstFrame))
        }
    }

    let model: PianoModel
    let capacity: AUAudioFrameCount
    private let scratchLeft: UnsafeMutablePointer<Float>
    private let scratchRight: UnsafeMutablePointer<Float>
    // One channel mask per UMP group for each note, preallocated off the render thread.
    private var keys = [SIMD16<UInt16>](repeating: .zero, count: 128)
    private let eventListOffset = MemoryLayout<AUMIDIEventList>.offset(of: \.eventList)!
    private let controls = PianoParameter.allCases
    // One preallocated slot per parameter address.
    private var ramps = [Ramp](repeating: .unused, count: PianoParameter.allCases.count)
    private var activeRamps: UInt64 = 0
    private var renderFrame: UInt64 = 0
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

    func reset() {
        clear()
        activeRamps = 0
        renderFrame = 0
    }

    private func clear() {
        model.releaseAll()
        for note in keys.indices { keys[note] = .zero }
        soft = false
    }

    func render(frames: AUAudioFrameCount, time: Float64, output: UnsafeMutablePointer<AudioBufferList>,
                events: UnsafePointer<AURenderEvent>?, parameters: PianoParameters, overrides: UInt64) -> AUAudioUnitStatus {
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

        activeRamps &= ~overrides
        if activeRamps == 0 {
            parameters.apply(to: model)
        } else {
            // The parameter tree stores ramp destinations for preset and host readback.
            // Skip them while the renderer owns the intermediate values.
            for control in controls where activeRamps & control.automationMask == 0 {
                model.setParameter(control, percent: parameters.get(control))
            }
        }

        var rendered = 0
        var event = events
        while let current = event {
            let head = current.pointee.head
            let timeOffset = Double(head.eventSampleTime) - time
            if timeOffset.isFinite && timeOffset >= Double(frames) { break }
            let offset = max(rendered, timeOffset > 0 && timeOffset.isFinite ? Int(timeOffset) : 0)
            if offset > rendered {
                renderSamples(left + rendered, right + rendered, frames: offset - rendered)
                rendered = offset
            }
            switch head.eventType {
            case .MIDI:
                let midi = current.pointee.MIDI
                if midi.length == 3, let message = PianoMIDI(status: midi.data.0, first: midi.data.1, second: midi.data.2) {
                    handle(message, parameters: parameters)
                }
            case .midiEventList:
                // Walk the inline list in place. Copying the imported C struct
                // would omit any additional variable-length packets.
                let list = UnsafeRawPointer(current).advanced(by: eventListOffset).assumingMemoryBound(to: MIDIEventList.self)
                var context: MIDIContext = (self, parameters)
                withUnsafeMutablePointer(to: &context) { pointer in
                    MIDIEventListForEachEvent(list, { context, _, message in
                        guard let context, let event = PianoMIDI(ump: message) else { return }
                        let input = context.assumingMemoryBound(to: MIDIContext.self).pointee
                        input.renderer.handle(event, parameters: input.parameters)
                    }, UnsafeMutableRawPointer(pointer))
                }
            case .parameter, .parameterRamp:
                handleParameter(current.pointee.parameter, parameters: parameters)
            default:
                break
            }
            event = head.next.map { UnsafePointer($0) }
        }
        renderSamples(left + rendered, right + rendered, frames: Int(frames) - rendered)
        if buffers.count == 1 {
            for index in 0..<Int(frames) { left[index] = (left[index] + right[index]) * 0.5 }
        }
        return noErr
    }

    private func handleParameter(_ event: AUParameterEvent, parameters: PianoParameters) {
        guard event.value.isFinite else { return }
        let duration = event.eventType == .parameterRamp ? event.rampDurationSampleFrames : 0
        if duration == 0 {
            if let control = parameters.setHostValue(at: event.parameterAddress, value: event.value, model: model) {
                activeRamps &= ~control.automationMask
            }
            return
        }
        guard let control = PianoParameter(address: event.parameterAddress), control.automationMask != 0 else { return }
        let index = Int(control.rawValue)
        let mask = control.automationMask
        let start = activeRamps & mask == 0
            ? control.displayed(parameters.get(control))
            : ramps[index].value(at: renderFrame)
        let range = control.displayRange
        let target = min(range.upperBound, max(range.lowerBound, event.value))
        let percent = control.normalized(target)
        parameters.set(control, percent)
        if start == target {
            activeRamps &= ~mask
            model.setParameter(control, percent: percent)
            return
        }
        ramps[index] = Ramp(firstFrame: renderFrame, endFrame: renderFrame + UInt64(duration),
                            start: start, target: target)
        activeRamps |= mask
    }

    private func renderSamples(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int) {
        var offset = 0
        while offset < frames {
            var count = frames - offset
            var pending = activeRamps
            while pending != 0 {
                let index = pending.trailingZeroBitCount
                let mask = UInt64(1) << index
                let ramp = ramps[index]
                let control = controls[index]
                model.setParameter(control, percent: control.normalized(ramp.value(at: renderFrame)))
                if renderFrame >= ramp.endFrame {
                    activeRamps &= ~mask
                } else {
                    count = min(count, Int(ramp.endFrame - renderFrame))
                }
                pending &= ~mask
            }
            if activeRamps != 0 {
                // Bound DSP coefficient work during automation. Scheduled event and ramp
                // end frames still split a block at their exact sample offsets.
                count = min(count, 16 - Int(renderFrame % 16))
            }
            model.render(left + offset, right + offset, frames: UInt32(count))
            renderFrame += UInt64(count)
            offset += count
        }
    }

    private func handle(_ event: PianoMIDI, parameters: PianoParameters) {
        switch event {
        case let .press(channel, note, velocity):
            keys[note][channel / 16] |= UInt16(1) << (channel % 16)
            model.noteOn(note, velocity: velocity, soft: soft, levelDB: parameters.keyLevel(note))
        case let .release(channel, note, velocity):
            let group = channel / 16
            let bit = UInt16(1) << (channel % 16)
            guard keys[note][group] & bit != 0 else { return }
            keys[note][group] &= ~bit
            if keys[note] == .zero { model.noteOff(note, velocity: velocity ?? 0.5) }
        case let .damper(value):
            model.sustain(value)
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
