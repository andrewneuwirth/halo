import SwiftUI

struct NowPlayingCard: View {
    let model: HomeModel
    let accent: Color

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            switch model.link.nowPlaying {
            case .track(let track): player(track)
            case .nothingPlaying:
                placeholder("Nothing Playing", "Play something on your Mac to control it from here.", loading: false)
            case .unavailable:
                if model.isConnected {
                    placeholder("Loading", nil, loading: true)
                } else {
                    placeholder("Not Connected", "What is playing on your Mac shows up here.", loading: false)
                }
            }
        }
        .padding(Theme.Space.s18)
        .frame(maxWidth: .infinity)
        .glassCard()
    }

    private func placeholder(_ title: String, _ detail: String?, loading: Bool) -> some View {
        VStack(spacing: Theme.Space.s8) {
            if loading { ProgressView() } else { Image(systemName: "music.note").font(Theme.Font.glyphLarge).foregroundStyle(Color.haloInkMuted) }
            Text(title).font(Theme.Font.title).foregroundStyle(Color.haloInk)
            if let detail {
                Text(detail).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, Theme.Space.s12)
    }

    private func player(_ track: NowPlayingTrack) -> some View {
        VStack(spacing: Theme.Space.s18) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.s12))
                                                      : AnyLayout(HStackLayout(spacing: Theme.Space.s12))
            layout {
                artwork(track.artwork)
                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                    Text(track.title).font(Theme.Font.section).foregroundStyle(Color.haloInk)
                    Text(track.artist).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            LinkedSlider(value: track.elapsed, range: 0...max(track.duration, 1), label: "Position") { time in
                await model.media(.seek(to: time))
            } footer: { time in
                HStack {
                    Text(Self.clock(time))
                    Spacer()
                    Text("-" + Self.clock(track.duration - time))
                }
                .font(Theme.Font.digits)
                .foregroundStyle(Color.haloInkMuted)
                .accessibilityHidden(true)
            }

            HStack(spacing: Theme.Space.s26) {
                control("Previous", "backward.fill") { .previous }
                Button {
                    Task { await model.media(.togglePlayPause) }
                } label: {
                    Image(systemName: track.playback == .playing ? "pause.fill" : "play.fill")
                        .font(Theme.Font.glyphLarge)
                        .foregroundStyle(Color.haloOnAccent)
                        .frame(width: 64, height: 64)
                        .background(accent, in: .circle)
                        .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel(track.playback == .playing ? "Pause" : "Play")
                control("Next", "forward.fill") { .next }
            }
            .buttonStyle(.plain)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)   // fixed-size chrome

            HStack(spacing: Theme.Space.s8) {
                volumeGlyph("speaker.fill")
                LinkedSlider(value: track.volume, range: 0...1, label: "Mac Volume", sendWhileDragging: true) { volume in
                    await model.media(.setVolume(volume))
                } footer: { _ in EmptyView() }
                volumeGlyph("speaker.wave.3.fill")
            }
        }
        .tint(accent)
    }

    private func volumeGlyph(_ name: String) -> some View {
        Image(systemName: name).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted).accessibilityHidden(true)
    }

    private func control(_ label: String, _ symbol: String, _ command: @escaping () -> MediaCommand) -> some View {
        Button {
            Task { await model.media(command()) }
        } label: {
            Image(systemName: symbol)
                .font(Theme.Font.glyph)
                .foregroundStyle(Color.haloInk)
                .frame(width: 52, height: 52)
                .background(Color.haloFillInset, in: .circle)
        }
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func artwork(_ data: Data?) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        if let image = data.flatMap(UIImage.init(data:)) {
            Image(uiImage: image).resizable().scaledToFill().frame(width: 84, height: 84).clipShape(shape)
                .accessibilityHidden(true)
        } else {
            shape.fill(Color.haloFillInset).frame(width: 84, height: 84)
                .overlay { Image(systemName: "music.note").font(Theme.Font.glyph).foregroundStyle(Color.haloInkMuted) }
                .accessibilityHidden(true)
        }
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded()), 0)
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }
}
