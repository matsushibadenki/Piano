import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct KeyboardLayout {
    struct Accidental {
        let note: Int
        let boundary: Int
    }

    let white: [Int]
    let black: [Accidental]

    static let full = KeyboardLayout(octave: 0, whiteCount: 52)

    init(octave: Int, whiteCount: Int) {
        let naturals = (21...108).filter { [0, 2, 4, 5, 7, 9, 11].contains($0 % 12) }
        let requested = naturals.firstIndex { $0 >= (octave + 1) * 12 } ?? 0
        let start = octave == 0 ? 0 : requested
        let end = min(naturals.count, start + whiteCount + (octave == (whiteCount == 14 ? 6 : 7) ? 1 : 0))
        white = Array(naturals[start..<end])
        black = zip(white, white.dropFirst()).enumerated().compactMap { index, pair in
            pair.1 - pair.0 == 2 ? Accidental(note: pair.0 + 1, boundary: index + 1) : nil
        }
    }

    func blackFrame(_ key: Accidental, size: CGSize) -> CGRect {
        let step = size.width / CGFloat(white.count)
        let width = step * 0.59
        return CGRect(x: CGFloat(key.boundary) * step - width / 2, y: 0,
                      width: width, height: size.height * 0.63)
    }

    func note(at point: CGPoint, size: CGSize) -> Int? {
        guard CGRect(origin: .zero, size: size).contains(point) else { return nil }
        if let key = black.first(where: { blackFrame($0, size: size).contains(point) }) { return key.note }
        return white[min(white.count - 1, Int(point.x / size.width * CGFloat(white.count)))]
    }
}

struct KeyboardView: View {
    static let leftHandColor = Color(red: 0.28, green: 0.76, blue: 0.99)
    static let rightHandColor = Color(red: 0.99, green: 0.44, blue: 0.53)

    let layout: KeyboardLayout
    let pressed: Set<Int>
    let filePlayer: MIDIFilePlayer
    let showLabels: Bool
    var miniature = false
    let onTouches: (Set<Int>) -> Void
    let onAccessibilityPlay: (Int) -> Void

    var body: some View {
        GeometryReader { proxy in
            let step = proxy.size.width / CGFloat(layout.white.count)
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(layout.white, id: \.self) { note in
                        key(note, black: false)
                            .frame(width: step, height: proxy.size.height)
                    }
                }
                ForEach(layout.black, id: \.note) { accidental in
                    let rect = layout.blackFrame(accidental, size: proxy.size)
                    key(accidental.note, black: true)
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX)
                }
                TouchSurface(layout: layout, onTouches: onTouches)
                    .accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .top) {
                Rectangle().fill(.black.opacity(0.24)).frame(height: 2).allowsHitTesting(false)
            }
        }
    }

    private func key(_ note: Int, black: Bool) -> some View {
        let assignment = filePlayer.keyHands[note]
        let down = pressed.contains(note) || assignment != nil
        let hands = assignment ?? []
        let left = hands.contains(.left)
        let right = hands.contains(.right)
        return KeyFace(note: note, black: black, down: down, left: left, right: right,
                       showLabels: showLabels, miniature: miniature)
            .equatable()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: noteName(note)))
            .accessibilityValue(handDescription(left: left, right: right))
            .accessibilityAddTraits(.isButton)
            .accessibilitySortPriority(Double(109 - note))
            .accessibilityAction { onAccessibilityPlay(note) }
            .accessibilityHint(Text("Play this note."))
    }

    private func handDescription(left: Bool, right: Bool) -> Text {
        if left && right { return Text("Both hands") }
        if left { return Text("Left hand") }
        if right { return Text("Right hand") }
        return Text(verbatim: "")
    }
}

// MIDI events can arrive much faster than the display refreshes. Only
// rebuild the gradients, legends and animations of keys that changed.
private struct KeyFace: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    let note: Int
    let black: Bool
    let down: Bool
    let left: Bool
    let right: Bool
    let showLabels: Bool
    let miniature: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.note == rhs.note && lhs.black == rhs.black && lhs.down == rhs.down &&
        lhs.left == rhs.left && lhs.right == rhs.right && lhs.showLabels == rhs.showLabels &&
        lhs.miniature == rhs.miniature
    }

    var body: some View {
        let gold = Color(red: 0.88, green: 0.64, blue: 0.33)
        let color = left ? KeyboardView.leftHandColor : right ? KeyboardView.rightHandColor : gold
        let tint = left && right
            ? LinearGradient(stops: [.init(color: KeyboardView.leftHandColor, location: 0),
                                     .init(color: KeyboardView.leftHandColor, location: 0.5),
                                     .init(color: KeyboardView.rightHandColor, location: 0.5),
                                     .init(color: KeyboardView.rightHandColor, location: 1)],
                             startPoint: .leading, endPoint: .trailing)
            : LinearGradient(colors: [color.opacity(0.75), color], startPoint: .top, endPoint: .bottom)
        let radius: CGFloat = miniature ? (black ? 2 : 3) : (black ? 5 : 7)
        // Two pixels across adjacent insets leave a full visible pixel
        // even when the key boundary falls between display pixels.
        let keyInset = max(miniature ? 0.4 : 0.6, 1 / displayScale)
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius)
        return shape
            .fill(LinearGradient(
                colors: black ? [Color(white: 0.11), Color(white: 0.23)]
                    : [Color(red: 0.85, green: 0.82, blue: 0.76), Color(red: 0.99, green: 0.97, blue: 0.92)],
                startPoint: .top, endPoint: .bottom
            ))
            .overlay {
                shape.fill(tint)
                    .opacity(down ? 1 : 0)
            }
            .padding(.horizontal, black ? 0 : keyInset)
            .shadow(color: .black.opacity(black ? 0.4 : 0), radius: 3, y: 3)
            .overlay(alignment: .bottom) {
                if showLabels && !black && (!miniature || note % 12 == 0) {
                    Text(verbatim: noteName(note))
                        .font(miniature ? .system(size: 8, weight: .medium, design: .monospaced)
                            : .caption2.monospaced().weight(note % 12 == 0 ? .bold : .regular))
                        .foregroundStyle(Color(white: 0.28))
                        .padding(.bottom, miniature ? 5 : 13)
                }
            }
            .scaleEffect(x: 1, y: down && !reduceMotion ? 0.97 : 1, anchor: .top)
            .animation((down ? PianoMotion.keyPress : .keyRelease).animation(reduceMotion: reduceMotion), value: down)
    }
}

#if os(macOS)
private struct TouchSurface: NSViewRepresentable {
    let layout: KeyboardLayout
    let onTouches: (Set<Int>) -> Void

    func makeNSView(context: Context) -> MouseView { MouseView() }

    func updateNSView(_ view: MouseView, context: Context) {
        view.keyboardLayout = layout
        view.onTouches = onTouches
    }

    final class MouseView: NSView, NSViewToolTipOwner {
        var keyboardLayout: KeyboardLayout? {
            didSet {
                if oldValue?.white != keyboardLayout?.white { needsLayout = true }
            }
        }
        var onTouches: ((Set<Int>) -> Void)?
        private var tooltipNotes: [NSView.ToolTipTag: Int] = [:]
        private var tooltipBounds: CGRect = .null
        private var tooltipWhiteKeys: [Int] = []
        override var isFlipped: Bool { true }

        override func setFrameSize(_ newSize: NSSize) {
            let resized = newSize != frame.size
            super.setFrameSize(newSize)
            if resized { needsLayout = true }
        }

        override func layout() {
            super.layout()
            guard let layout = keyboardLayout, !bounds.isEmpty,
                  bounds != tooltipBounds || layout.white != tooltipWhiteKeys else { return }
            tooltipBounds = bounds
            tooltipWhiteKeys = layout.white
            removeAllToolTips()
            tooltipNotes.removeAll(keepingCapacity: true)
            let blackFrames = Dictionary(uniqueKeysWithValues: layout.black.map { key in
                (key.boundary, layout.blackFrame(key, size: bounds.size))
            })
            for key in layout.black {
                if let rect = blackFrames[key.boundary] { addTooltip(for: key.note, in: rect) }
            }
            let step = bounds.width / CGFloat(layout.white.count)
            let blackHeight = bounds.height * 0.63
            for (index, note) in layout.white.enumerated() {
                let left = CGFloat(index) * step
                let right = left + step
                let upperLeft = blackFrames[index]?.maxX ?? left
                let upperRight = blackFrames[index + 1]?.minX ?? right
                addTooltip(for: note, in: CGRect(x: upperLeft, y: 0, width: upperRight - upperLeft, height: blackHeight))
                addTooltip(for: note, in: CGRect(x: left, y: blackHeight, width: step, height: bounds.height - blackHeight))
            }
        }

        private func addTooltip(for note: Int, in rect: CGRect) {
            let tag = addToolTip(rect, owner: self, userData: nil)
            tooltipNotes[tag] = note
        }

        func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
                  userData: UnsafeMutableRawPointer?) -> String {
            tooltipNotes[tag].map(noteName) ?? ""
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { play(event) }
        override func mouseDragged(with event: NSEvent) { play(event) }
        override func mouseUp(with event: NSEvent) { onTouches?([]) }

        private func play(_ event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if let note = keyboardLayout?.note(at: point, size: bounds.size) {
                onTouches?([note])
            } else {
                onTouches?([])
            }
        }
    }
}
#else
private struct TouchSurface: UIViewRepresentable {
    let layout: KeyboardLayout
    let onTouches: (Set<Int>) -> Void

    func makeUIView(context: Context) -> TouchView {
        let view = TouchView()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: TouchView, context: Context) {
        view.layout = layout
        view.onTouches = onTouches
    }

    final class TouchView: UIView {
        var layout: KeyboardLayout?
        var onTouches: ((Set<Int>) -> Void)?
        private var notes: [ObjectIdentifier: Int] = [:]

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches) }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches) }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { remove(touches) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { remove(touches) }

        private func update(_ touches: Set<UITouch>) {
            for touch in touches {
                notes[ObjectIdentifier(touch)] = layout?.note(at: touch.location(in: self), size: bounds.size)
            }
            onTouches?(Set(notes.values))
        }

        private func remove(_ touches: Set<UITouch>) {
            for touch in touches { notes[ObjectIdentifier(touch)] = nil }
            onTouches?(Set(notes.values))
        }
    }
}
#endif
