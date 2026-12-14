import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

struct AudioTranscriptionView: View {
    @Environment(\.dismiss) private var dismiss
    let onPlay: (MIDIFile) -> Void
    var onAdd: ((BasicPitchTranscription.Result) async throws -> Void)? = nil
    @State private var source: String?
    @State private var result: BasicPitchTranscription.Result?
    @State private var choosingAudio = false
    @State private var exportingMIDI = false
    @State private var progress = 0.0
    @State private var conversion: Task<Void, Never>?
    @State private var adding = false
    @State private var added = false
    @State private var errorMessage: LocalizedStringKey?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Button("Choose audio file", systemImage: "folder") { choosingAudio = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(conversion != nil || adding)
                        .accessibilityIdentifier("transcription.choose")
                        .help(Text("Choose audio file"))

                    if let source {
                        Text(verbatim: source)
                            .font(.headline)
                            .lineLimit(2)
                    }
                    if let conversion {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(value: progress) { Text("Converting audio to MIDI") }
                            Button("Cancel", role: .cancel) { conversion.cancel() }
                                .help(Text("Cancel conversion"))
                        }
                    }
                    if let result {
                        HStack(spacing: 6) {
                            action("Play MIDI file", systemImage: "play.fill", id: "play") {
                                dismiss()
                                onPlay(result.file)
                            }
                            action("Save MIDI file", systemImage: "square.and.arrow.up", id: "save") { exportingMIDI = true }
                            if let onAdd {
                                action("Add to playlist", systemImage: added ? "checkmark" : "text.badge.plus", id: "add") {
                                    addToPlaylist(result, using: onAdd)
                                }
                                .disabled(added || adding)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            }
            .navigationTitle("Audio to MIDI")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(conversion != nil || adding)
                        .help(Text("Close Audio to MIDI"))
                }
            }
            #if os(iOS)
            .sheet(isPresented: $choosingAudio) {
                AudioFilePicker { url in
                    choosingAudio = false
                    if let url { convert(url, temporaryCopy: true) }
                }
            }
            #else
            .fileImporter(isPresented: $choosingAudio, allowedContentTypes: [.audio]) { selection in
                switch selection {
                case let .success(url): convert(url)
                case .failure: errorMessage = "Choose an audio file that the app can read."
                }
            }
            #endif
            .fileExporter(isPresented: $exportingMIDI, document: result.map { MIDIExport(data: $0.data) },
                          contentType: .midi, defaultFilename: result?.file.name) { selection in
                if case .failure = selection { errorMessage = "The MIDI file could not be saved." }
            }
            .alert("Audio to MIDI", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
                    .help(Text("Close this message"))
            } message: {
                if let errorMessage { Text(errorMessage) }
            }
        }
        .interactiveDismissDisabled(conversion != nil || adding)
        .onDisappear { conversion?.cancel() }
        #if os(macOS)
        .frame(minWidth: 360, minHeight: 240)
        #endif
    }

    private func action(_ label: LocalizedStringKey, systemImage: String, id: String,
                        perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: systemImage).frame(minWidth: 36, minHeight: 36)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier("transcription." + id)
        .help(Text(label))
    }

    private func convert(_ url: URL, temporaryCopy: Bool = false) {
        source = url.lastPathComponent
        result = nil
        added = false
        progress = 0
        let (updates, continuation) = AsyncStream<Double>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let worker = Task.detached(priority: .userInitiated) {
            defer {
                if temporaryCopy, url.standardizedFileURL.path.hasPrefix(URL.temporaryDirectory.standardizedFileURL.path + "/") {
                    try? FileManager.default.removeItem(at: url)
                }
                continuation.finish()
            }
            return try BasicPitchTranscription.transcribe(url) { continuation.yield($0) }
        }
        conversion = Task { @MainActor in
            defer { conversion = nil }
            do {
                let converted = try await withTaskCancellationHandler {
                    for await value in updates { progress = value }
                    return try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                try Task.checkCancellation()
                result = converted
            } catch {
                guard !Task.isCancelled else { return }
                switch error as? BasicPitchTranscription.Failure {
                case .audio: errorMessage = "Choose an audio file that the app can read."
                case .tooLong: errorMessage = "Choose an audio file up to 15 minutes long."
                case .noNotes: errorMessage = "No playable notes were detected."
                default: errorMessage = "The audio could not be converted to MIDI."
                }
            }
        }
    }

    private func addToPlaylist(_ result: BasicPitchTranscription.Result,
                               using onAdd: @escaping (BasicPitchTranscription.Result) async throws -> Void) {
        adding = true
        Task { @MainActor in
            defer { adding = false }
            do {
                try await onAdd(result)
                added = true
            } catch {
                errorMessage = "The MIDI file could not be saved."
            }
        }
    }
}

#if os(iOS)
private struct AudioFilePicker: UIViewControllerRepresentable {
    let onResult: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onResult: onResult) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.audio], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onResult: (URL?) -> Void

        init(onResult: @escaping (URL?) -> Void) { self.onResult = onResult }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onResult(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onResult(nil)
        }
    }
}
#endif

private struct MIDIExport: FileDocument {
    static var readableContentTypes: [UTType] { [.midi] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = contents
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
