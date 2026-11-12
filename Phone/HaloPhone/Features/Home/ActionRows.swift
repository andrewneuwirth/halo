import SwiftUI

struct ClipboardRow: View {
    let model: HomeModel
    let tint: Color

    var body: some View {
        TileGroup {
            Button { Task { await model.sendClipboard() } } label: {
                ActionTile(title: "Send Clipboard To Mac", symbol: "arrow.up.doc.on.clipboard",
                           isBusy: model.activity == .sendingClipboard, tint: tint)
            }
            Button { Task { await model.fetchMacClipboard() } } label: {
                ActionTile(title: "Get Mac Clipboard", symbol: "arrow.down.doc",
                           isBusy: model.activity == .fetchingClipboard, tint: tint)
            }
        }
        .buttonStyle(.plain)
        .disabled(!model.isConnected)
    }
}

struct MacActionsRow: View {
    let model: HomeModel
    let tint: Color

    static let presets = [5, 10, 25]

    var body: some View {
        TileGroup {
            Button { Task { await model.lockMac() } } label: {
                ActionTile(title: "Lock Mac", symbol: "lock.fill", isBusy: model.activity == .locking, tint: tint)
            }
            Menu {
                ForEach(Self.presets, id: \.self) { minutes in
                    Button("\(minutes) Minutes") { Task { await model.startTimer(minutes: minutes) } }
                }
                Divider()
                Button("Custom", systemImage: "slider.horizontal.3") { model.sheet = .customTimer }
            } label: {
                ActionTile(title: "Start Timer", symbol: "timer", isBusy: model.activity == .startingTimer, tint: tint)
            }
            // No Focus tile: macOS has no public way for Halo to switch Focus, so it could only ever fail.
        }
        .buttonStyle(.plain)
        .disabled(!model.isConnected)
    }
}

struct CustomTimerSheet: View {
    let model: HomeModel
    let accent: Color
    @State private var minutes = 15
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: Theme.Space.s18) {
                Picker("Minutes", selection: $minutes) {
                    ForEach(1...180, id: \.self) { Text("\($0) min").tag($0) }
                }
                .pickerStyle(.wheel)
                Button {
                    dismiss()
                    Task { await model.startTimer(minutes: minutes) }
                } label: {
                    Text("Start Timer").font(Theme.Font.title).foregroundStyle(Color.haloOnAccent)
                        .frame(maxWidth: .infinity, minHeight: Theme.Space.tap)
                }
                .buttonStyle(.glassProminent)
                .tint(accent)
            }
            .padding(Theme.Space.screen)
            .navigationTitle("Custom Timer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
