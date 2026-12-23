import FillingCore
import SwiftUI
import UniformTypeIdentifiers

struct SaveDocument: FileDocument {
    static let type = UTType(importedAs: "org.reliq.filling.save", conformingTo: .data)
    static let readableContentTypes = [type]
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

enum GameSheet: String, Identifiable {
    case custom = "Custom board"
    case open = "Open game ID"
    case help = "How to play"
    case licences = "Licences"
    var id: String { rawValue }
}

struct GameSheetView: View {
    let item: GameSheet
    let size: CGSize
    let params: Params?
    let submit: (@escaping @MainActor (GameModel) -> Void) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("allowCluelessRegions") private var allowClueless = false
    @State private var width = ""
    @State private var height = ""
    @State private var editedHeight = false
    @State private var gameID = ""
    @State private var validation: String?

    var body: some View {
        NavigationStack {
            Group {
                switch item {
                case .help: instructions
                case .licences: Licences()
                case .custom: custom
                case .open:
                    Form {
                        TextField("13x9#seed or 13x9:description", text: $gameID, axis: .vertical)
                            .accessibilityLabel("Game ID")
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                }
            }
            .navigationTitle(item.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if item == .custom || item == .open {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(item == .custom ? "Start" : "Open", action: confirm)
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
            }
        }
    }

    private var custom: some View {
        Form {
            Section {
                LabeledContent("Width") {
                    TextField("Width", text: $width).onChange(of: width) { suggestHeight($0) }
                }
                LabeledContent("Height") {
                    TextField("Height", text: Binding(get: { height }, set: { height = $0; editedHeight = true }))
                }
            }
            .keyboardType(.numberPad)
            .multilineTextAlignment(.trailing)
            Toggle("Allow regions with no clues", isOn: $allowClueless)
            if let validation { Text(validation).foregroundStyle(.red) }
        }
        .onAppear {
            guard width.isEmpty, let params else { return }
            width = String(params.width)
            suggestHeight(width)
        }
    }

    private func suggestHeight(_ value: String) {
        guard !editedHeight, let width = UInt32(value), width > 0 else { return }
        let ratio = max(1, size.height - 32) / max(1, size.width - 32)
        height = String(max(1, Int((CGFloat(width) * ratio).rounded())))
    }

    private func confirm() {
        if item == .open {
            let id = gameID.trimmingCharacters(in: .whitespacesAndNewlines)
            submit { $0.open(id) }
        } else {
            guard let w = UInt32(width), let h = UInt32(height) else {
                validation = "Enter a whole number for width and height."
                return
            }
            let params = Params(width: w, height: h, allowCluelessRegions: allowClueless)
            submit { $0.newGame(params) }
        }
    }

    private var instructions: some View {
        ScrollView {
            Text("""
            Fill every blank square with a number. Squares with the same number form a group when they touch side to side. Corners do not count.

            When the grid is full, each group must have exactly as many squares as its number. Each 1 stands alone, 2s come in pairs, and 3s come in groups of three.

            Tap or click a blank square. Then press a number under the grid or type it on a keyboard.

            To fill several squares at once, drag across them and enter a number.

            To erase numbers, select the squares and press Clear or use Backspace on a keyboard.

            On a touch screen, pinch with two fingers to zoom. Drag with two fingers to move around a large grid.

            The daily challenge gives everyone the same board each day and times you. Only your first try each day is ranked.
            """).padding()
        }
    }
}

private struct Licences: UIViewRepresentable {
    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.isEditable = false
        textView.adjustsFontForContentSizeCategory = true
        textView.font = .preferredFont(forTextStyle: .body)
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        if let file = Bundle.main.url(forResource: "licences", withExtension: "txt"),
           let text = try? String(contentsOf: file, encoding: .utf8) {
            textView.text = text
        } else {
            textView.text = "Could not read licences.txt."
        }
        return textView
    }

    func updateUIView(_ uiView: UITextView, context: Context) {}
}
