import SwiftUI
import QuickLook

struct HomeView: View {
    @Bindable var model: HomeModel
    @Environment(\.scenePhase) private var scenePhase
    /// Presentation binding for See All (NavigationLink inside a List row would take over the whole row).
    @State private var showsAllTransfers = false

    var body: some View {
        let accent = model.accent ?? Color.haloInk
        NavigationStack {
            Group {
                if model.isConnected {
                    connected(accent)
                } else {
                    ConnectionStateView(model: model, accent: accent)
                }
            }
            .transition(.opacity)
            .background(HaloBackground(accent: model.isConnected ? model.accent : nil))
            // No navigation bar, so give the status bar its own soft backing for content scrolling under it.
            .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 0).background {
                    Rectangle().fill(.ultraThinMaterial)
                        .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
                        .ignoresSafeArea(edges: .top)
                        .allowsHitTesting(false)
                }
            }
            .animation(Theme.Motion.allowed(Theme.Motion.value), value: model.accent)
            .animation(Theme.Motion.allowed(Theme.Motion.panel), value: model.isConnected)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showsAllTransfers) { TransfersList(model: model, accent: accent) }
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

    /// Connected: Mac card and the Send pill, Now Playing, one Mac Actions card, Recent Transfers.
    /// A List (not a ScrollView) so Recent Transfers keep native swipe to delete.
    private func connected(_ accent: Color) -> some View {
        ScrollViewReader { proxy in
            List {
                ConnectionHeader(model: model).homeRow(bottom: Theme.Space.s18)
                MacCard(model: model).homeRow(bottom: Theme.Space.s12)
                SendCard(model: model, accent: accent)
                    .homeRow(bottom: model.sending.isEmpty ? Theme.Space.s26 : Theme.Space.s18)
                if !model.sending.isEmpty {
                    SendingCard(transfers: model.sending, accent: accent).homeRow(bottom: Theme.Space.s26)
                }

                SectionTitle(title: "Now Playing").homeRow(bottom: Theme.Space.s8)
                NowPlayingCard(model: model, accent: accent).homeRow(bottom: Theme.Space.s26)

                SectionTitle(title: "Mac Actions").homeRow(bottom: Theme.Space.s8).id("actions")
                ActionsCard(model: model, accent: accent).homeRow(bottom: Theme.Space.s26)

                transfersHeader.homeRow(bottom: Theme.Space.s8)
                if model.recent.isEmpty {
                    emptyTransfers.homeRow(bottom: Theme.Space.s26)
                } else {
                    TransferCardRows(model: model, transfers: model.recent, accent: accent)
                }
            }
            .listStyle(.plain)
            .listRowSpacing(0)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.hidden)
            .contentMargins(.top, Theme.Space.s12, for: .scrollContent)
            .animation(Theme.Motion.allowed(Theme.Motion.panel), value: model.sending.map(\.id))
            #if DEBUG
            // Screenshot hook: `-scrollBottom YES` starts at the lower half of the page.
            .task {
                guard UserDefaults.standard.bool(forKey: "scrollBottom") else { return }
                try? await Task.sleep(for: .milliseconds(300))
                proxy.scrollTo("actions", anchor: .top)
            }
            #endif
        }
    }

    private var transfersHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
            SectionTitle(title: "Recent Transfers")
            if !model.link.transfers.isEmpty {
                Button { showsAllTransfers = true } label: {
                    Text("See All").font(Theme.Font.label).foregroundStyle(Color.haloInkMuted)
                        .frame(minHeight: Theme.Space.tap)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("See All Transfers")
            }
        }
    }

    private var emptyTransfers: some View {
        VStack(spacing: Theme.Space.s4) {
            Text("Nothing Yet").font(Theme.Font.title).foregroundStyle(Color.haloInk)
            Text("Things you send or receive show up here.").font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .padding(Theme.Space.s26)
        .homeCard()
    }
}

extension HomeModel.Notice {
    var text: String {
        switch self {
        case .info(let text), .failure(let text): text
        }
    }
}
