import SwiftUI
import QuickLook

struct HomeView: View {
    @Bindable var model: HomeModel
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let accent = model.accent ?? Color.haloInk
        NavigationStack {
            // A List (not a ScrollView) so Recent Transfers get native swipe to delete.
            ScrollViewReader { proxy in
            List {
                ConnectionHeader(model: model)
                    .homeRow(bottom: Theme.Space.s18)
                SendCard(model: model, accent: accent, tint: model.accent)
                    .homeRow(bottom: Theme.Space.s26)

                SectionTitle(title: "Now Playing").homeRow(bottom: Theme.Space.s8)
                NowPlayingCard(model: model, accent: accent).homeRow(bottom: Theme.Space.s26)

                SectionTitle(title: "Clipboard").homeRow(bottom: Theme.Space.s8).id("clipboard")
                ClipboardRow(model: model, tint: accent).homeRow(bottom: Theme.Space.s26)

                SectionTitle(title: "Mac Actions").homeRow(bottom: Theme.Space.s8)
                MacActionsRow(model: model, tint: accent).homeRow(bottom: Theme.Space.s26)

                SectionTitle(title: "Recent Transfers").homeRow(bottom: Theme.Space.s8)
                transfers(accent)
            }
            .listStyle(.plain)
            .listRowSpacing(0)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.hidden)
            .contentMargins(.top, Theme.Space.s8, for: .scrollContent)
            #if DEBUG
            // Screenshot hook: `-scrollBottom YES` starts at the lower half of the page.
            .task {
                guard UserDefaults.standard.bool(forKey: "scrollBottom") else { return }
                try? await Task.sleep(for: .milliseconds(300))
                proxy.scrollTo("clipboard", anchor: .top)
            }
            #endif
            .background(HaloBackground(accent: model.accent))
            // No navigation bar, so give the status bar its own soft backing for content scrolling under it.
            .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 0).background {
                    Rectangle().fill(.ultraThinMaterial)
                        .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
                        .ignoresSafeArea(edges: .top)
                        .allowsHitTesting(false)
                }
            }
            .animation(Theme.Motion.allowed(Theme.Motion.value), value: model.accent)
            .toolbar(.hidden, for: .navigationBar)
            }
        }
        .tint(accent)
        .overlay(alignment: .top) {
            if let notice = model.notice {
                NoticeBanner(notice: notice)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: notice) {
                        AccessibilityNotification.Announcement(notice.text).post()
                        try? await Task.sleep(for: .seconds(2.5))
                        model.notice = nil
                    }
            }
        }
        .animation(Theme.Motion.allowed(Theme.Motion.panel), value: model.notice)
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .pairing: PairingView(link: model.link, accent: accent)
            case .settings: SettingsView(model: model)
            case .incoming(let id): IncomingSheet(model: IncomingModel(transferID: id, link: model.link, settings: model.settings),
                                                  macName: model.macName, accent: accent)
            case .customTimer: CustomTimerSheet(model: model, accent: accent)
            }
        }
        .quickLookPreview($model.preview)
        .onChange(of: model.link.state, initial: true) { model.connectionChanged() }
        .onChange(of: model.link.transfers, initial: true) { model.transfersChanged() }
        .onChange(of: scenePhase) { if scenePhase == .active { Task { await model.drainInbox() } } }
    }

    @ViewBuilder
    private func transfers(_ accent: Color) -> some View {
        if model.recent.isEmpty {
            VStack(spacing: Theme.Space.s4) {
                Text("Nothing Yet").font(Theme.Font.title).foregroundStyle(Color.haloInk)
                Text("Things you send or receive show up here.").font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(Theme.Space.s26)
            .glassCard(radius: Theme.Radius.panel)
            .homeRow(bottom: Theme.Space.s26)
        } else {
            ForEach(model.recent) { transfer in
                Button { model.open(transfer) { openURL($0) } } label: { TransferRow(transfer: transfer, accent: accent) }
                    .buttonStyle(.plain)
                    .homeRow(bottom: Theme.Space.s8)
                    .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { model.delete(transfer) } }
            }
            if model.link.transfers.count > HomeModel.recentLimit {
                NavigationLink("See All (\(model.link.transfers.count))") { TransfersList(model: model, accent: accent) }
                    .font(Theme.Font.label)
                    .foregroundStyle(Color.haloInk)
                    .homeRow(bottom: Theme.Space.s26)
            }
        }
    }
}

extension HomeModel.Notice {
    var text: String {
        switch self {
        case .info(let text), .failure(let text): text
        }
    }
}
