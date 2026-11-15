import SwiftUI

/// The compact remote: artwork, title and the accent play button on one row, a thin position line,
/// and previous / next around an ink volume capsule so volume never looks like position.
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
        .homeCard()
    }

    private func placeholder(_ title: String, _ detail: String?, loading: Bool) -> some View {
        VStack(spacing: Theme.Space.s8) {
            if loading {
                SearchingRing().foregroundStyle(Color.haloInkMuted)
                    .frame(width: Theme.Home.placeholderRing, height: Theme.Home.placeholderRing)
            } else {
                Image(systemName: "music.note").font(Theme.Font.glyphLarge).foregroundStyle(Color.haloInkMuted)
            }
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
        VStack(spacing: 0) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Theme.Space.s12) {
                    HStack { artwork(track.artwork); Spacer(minLength: Theme.Space.s12); playButton(track) }
                    titles(track)
                }
            } else {
                HStack(spacing: Theme.Space.s12) {
                    artwork(track.artwork)
                    titles(track)
                    playButton(track)
                }
            }

            HomeSlider(value: track.elapsed, range: 0...max(track.duration, 1), label: "Position",
                       valueText: { Self.clock($0) }, fill: accent, showsKnob: true) { time in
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
            .padding(.top, Theme.Space.s8)

            HStack(spacing: Theme.Space.s10) {
                control("Previous", "backward.fill") { .previous }
                volume(track.volume)
                control("Next", "forward.fill") { .next }
            }
            .padding(.top, Theme.Space.s10)
        }
    }

    private func titles(_ track: NowPlayingTrack) -> some View {
        VStack(alignment: .leading, spacing: Theme.Home.tight) {
            Text(track.title).font(Theme.Font.title).foregroundStyle(Color.haloInk)
            Text(track.artist).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func playButton(_ track: NowPlayingTrack) -> some View {
        Button {
            Task { await model.media(.togglePlayPause) }
        } label: {
            Image(systemName: track.playback == .playing ? "pause.fill" : "play.fill")
                .font(Theme.Font.glyphLarge)
                .foregroundStyle(Color.haloOnAccent)
                .frame(width: Theme.Home.play, height: Theme.Home.play)
                .background(accent, in: .circle)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(track.playback == .playing ? "Pause" : "Play")
        .dynamicTypeSize(...DynamicTypeSize.xLarge)   // fixed-size chrome
    }

    /// Ink on a soft capsule: deliberately unlike the accent position line.
    private func volume(_ level: Double) -> some View {
        HStack(spacing: Theme.Space.s10) {
            volumeGlyph("speaker.fill")
            HomeSlider(value: level, range: 0...1, label: "Mac Volume",
                       valueText: { $0.formatted(.percent.precision(.fractionLength(0))) },
                       fill: Color.haloInk, lineHeight: Theme.Home.volumeBar, sendWhileDragging: true) { volume in
                await model.media(.setVolume(volume))
            } footer: { _ in EmptyView() }
            volumeGlyph("speaker.wave.3.fill")
        }
        .padding(.horizontal, Theme.Space.s12)
        .frame(maxWidth: .infinity, minHeight: Theme.Space.tap)
        .background(Color.haloFillInset, in: .capsule)
    }

    private func volumeGlyph(_ name: String) -> some View {
        Image(systemName: name).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .accessibilityHidden(true)
    }

    private func control(_ label: String, _ symbol: String, _ command: @escaping () -> MediaCommand) -> some View {
        Button {
            Task { await model.media(command()) }
        } label: {
            Image(systemName: symbol)
                .font(Theme.Font.glyphLarge)
                .foregroundStyle(Color.haloInk)
                .frame(width: Theme.Space.tap, height: Theme.Space.tap)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    @ViewBuilder
    private func artwork(_ data: Data?) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        if let image = data.flatMap(UIImage.init(data:)) {
            Image(uiImage: image).resizable().scaledToFill()
                .frame(width: Theme.Home.artwork, height: Theme.Home.artwork).clipShape(shape)
                .accessibilityHidden(true)
        } else {
            shape.fill(Color.haloFillInset).frame(width: Theme.Home.artwork, height: Theme.Home.artwork)
                .overlay { Image(systemName: "music.note").font(Theme.Font.glyph).foregroundStyle(Color.haloInkMuted) }
                .accessibilityHidden(true)
        }
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded()), 0)
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }
}
