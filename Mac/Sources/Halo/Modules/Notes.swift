import SwiftUI
import AppKit
import Carbon.HIToolbox
import MacToolsKit

struct Note: Codable, Identifiable, Equatable {
    var id = UUID()
    var text = ""
    var edited = Date.now

    /// The first non-empty line, for the list.
    var title: String {
        text.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    }
}

/// Plain-text notes in ~/Library/Application Support/Halo/notes.json, newest first. Saved as you
/// type (a short debounce, and at once on close and quit). An empty note is dropped once you leave it.
@MainActor @Observable
final class NotesStore {
    private(set) var notes: [Note] = []
    var selected: UUID?
    @ObservationIgnored private var file: URL?
    @ObservationIgnored private var save: Task<Void, Never>?

    func open(_ file: URL) {
        self.file = file
        notes = (try? Data(contentsOf: file)).flatMap { try? Self.decoder.decode([Note].self, from: $0) } ?? []
        selected = notes.first?.id
    }

    var current: Note? { notes.first { $0.id == selected } }

    /// Opens the newest note, or a new one when there is none (or the newest is already blank).
    func newNote() {
        tidy()
        if let blank = notes.first, blank.text.isEmpty { selected = blank.id; return }
        let note = Note()
        notes.insert(note, at: 0)
        selected = note.id
        write(after: .zero)
    }

    func select(_ id: UUID) {
        selected = id
        tidy()
    }

    func edit(_ text: String) {
        guard let index = notes.firstIndex(where: { $0.id == selected }), notes[index].text != text else { return }
        notes[index].text = text
        notes[index].edited = .now
        notes = Self.ordered(notes)
        write(after: .milliseconds(400))
    }

    func delete(_ id: UUID) {
        notes.removeAll { $0.id == id }
        if selected == id { selected = notes.first?.id }
        write(after: .zero)
    }

    /// Writes now: the notch closed or Halo is quitting.
    func flush() {
        tidy()
        guard save != nil else { return }
        save?.cancel()
        save = nil
        persist()
    }

    /// Blank notes other than the open one go.
    private func tidy() {
        let kept = notes.filter { !$0.text.isEmpty || $0.id == selected }
        if kept.count != notes.count { notes = kept; write(after: .zero) }
    }

    private func write(after delay: Duration) {
        save?.cancel()
        save = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.save = nil
            self?.persist()
        }
    }

    private func persist() {
        guard let file, let data = try? Self.encoder.encode(notes.filter { !$0.text.isEmpty }) else { return }
        try? data.write(to: file, options: .atomic)
    }

    nonisolated static func ordered(_ notes: [Note]) -> [Note] { notes.sorted { $0.edited > $1.edited } }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// A quick notepad in the notch. Its page takes the keyboard (the panel becomes key while it is
/// open and gives the keyboard back when it closes), and Control-Option-Command-N opens it from anywhere
/// with the cursor in the note.
@MainActor @Observable
final class NotesModule: HaloModule, TypingModule {
    let id = ModuleID.notes
    let title = "Notes"
    let symbol = "note.text"
    let store = NotesStore()

    @ObservationIgnored private var halo: HaloContext?
    @ObservationIgnored private var hotKey: EventHotKeyRef?
    @ObservationIgnored private var handler: EventHandlerRef?

    init() {}

    func start(_ halo: HaloContext) {
        self.halo = halo
        store.open(HaloPaths.support.appendingPathComponent("notes.json"))
        registerShortcut()
    }

    func stop() {
        store.flush()
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
    }

    func expanded() -> AnyView {
        AnyView(NotesPage(store: store, close: { [weak self] in self?.halo?.notch.collapse() })
            // Opened with nothing to type into: start a note, so the cursor has somewhere to go.
            .onAppear { [store] in if store.current == nil { store.newNote() } }
            .onDisappear { [store] in store.flush() })
    }

    /// The shortcut toggles: open on the notepad (a fresh note if the newest has text), or close it.
    fileprivate func shortcut() {
        guard let notch = halo?.notch else { return }
        if notch.state == .expanded(id) { notch.collapse(); return }
        if store.current == nil { store.newNote() }
        notch.expand(id)
    }

    /// Carbon hot keys need no Accessibility grant. A clash with another app leaves Notes reachable by its tab.
    private func registerShortcut() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return noErr }
            let module = Unmanaged<NotesModule>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { module.shortcut() }
            return noErr
        }, 1, &spec, context, &handler)
        let id = EventHotKeyID(signature: OSType(0x48414C4F), id: 1)      // "HALO"
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(controlKey | optionKey | cmdKey), id,
                                         GetApplicationEventTarget(), 0, &hotKey)
        if status != noErr { NSLog("Halo: Control-Option-Command-N is taken (\(status)); Notes stays on its tab") }
    }

    func selfCheck() {
        let old = Note(text: "a", edited: Date(timeIntervalSince1970: 1)), new = Note(text: "b\nc", edited: Date(timeIntervalSince1970: 2))
        precondition(NotesStore.ordered([old, new]) == [new, old], "newest first")
        precondition(new.title == "b" && Note(text: "\n  x ").title == "x" && Note().title == "")
    }
}

/// What the delete button is doing: one tap asks, the second deletes.
private enum DeleteStep: Equatable { case idle, confirming(UUID) }

private struct NotesPage: View {
    let store: NotesStore
    let close: () -> Void
    @SwiftUI.FocusState private var editing: Bool   // qualified: Halo has its own FocusState (Focus mode)
    @State private var deleting = DeleteStep.idle
    @Environment(\.haloMetrics) private var metrics

    var body: some View {
        HStack(spacing: MT.Space.s8) {
            list.frame(width: metrics.content.width / 3)
            Color.mtHairline.frame(width: HaloMetrics.strokeWidth * 2)
            editor
        }
        .onKeyPress(.escape) { close(); return .handled }
        // The panel becomes key a moment after the page appears; then the cursor goes into the note.
        .task {
            try? await Task.sleep(for: .milliseconds(120))
            editing = true
        }
        .animation(HaloMotion.nudge, value: store.notes.map(\.id))
        .animation(HaloMotion.nudge, value: deleting)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: MT.Space.s4) {
            HStack {
                Text("Notes").font(HaloType.label).textCase(.uppercase).tracking(HaloType.labelTracking)
                    .foregroundStyle(Color.mtInkMuted)
                Spacer()
                HaloIconButton("square.and.pencil", label: "New Note", size: .small) {
                    store.newNote()
                    editing = true
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: MT.Space.s4 / 2) {
                    ForEach(store.notes) { note in
                        Button {
                            store.select(note.id)
                            deleting = .idle
                            editing = true
                        } label: {
                            Text(note.title.isEmpty ? "New Note" : note.title)
                                .font(HaloType.caption)
                                .foregroundStyle(note.id == store.selected ? Color.mtInk : Color.mtInkMuted)
                                .lineLimit(1).truncationMode(.tail)
                                .padding(.horizontal, MT.Space.s6).padding(.vertical, MT.Space.s4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: MT.Radius.row, style: .continuous)
                                    .fill(note.id == store.selected ? Color.mtFillHover : .clear))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder private var editor: some View {
        if let note = store.current {
            ZStack(alignment: .bottomTrailing) {
                TextEditor(text: Binding(get: { store.current?.text ?? "" }, set: { store.edit($0) }))
                    .font(HaloType.body)
                    .foregroundStyle(Color.mtInk)
                    .scrollContentBackground(.hidden)
                    .focused($editing)
                    .accessibilityLabel("Note")
                switch deleting {
                case .confirming(let id) where id == note.id:
                    HStack(spacing: MT.Space.s4) {
                        HaloChip("Delete Note", symbol: "trash") {
                            store.delete(id)
                            deleting = .idle
                        }
                        HaloChip("Cancel") { deleting = .idle }
                    }
                    .padding(MT.Space.s4)
                    .background(Capsule().fill(Color.black))
                default:
                    HaloIconButton("trash", label: "Delete Note", size: .small) { deleting = .confirming(note.id) }
                }
            }
        } else {
            HaloEmptyState("note.text", "No Notes", actionTitle: "New Note") {
                store.newNote()
                editing = true
            }
        }
    }
}
