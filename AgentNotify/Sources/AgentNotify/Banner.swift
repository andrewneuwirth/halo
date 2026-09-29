import SwiftUI

enum AgentKind: String {
    case claude, codex, generic

    var label: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .generic: return "Agent"
        }
    }

    var glyph: String {
        switch self {
        case .claude: return "✳"
        case .codex: return "◆"
        case .generic: return "●"
        }
    }

    var accent: Color {
        switch self {
        case .claude: return Color(red: 0.85, green: 0.47, blue: 0.29)
        case .codex: return Color(red: 0.35, green: 0.72, blue: 0.94)
        case .generic: return Color(red: 0.60, green: 0.60, blue: 0.66)
        }
    }
}

enum BannerState: String {
    case done, waiting, failed

    var caption: String {
        switch self {
        case .done: return "finished"
        case .waiting: return "needs you"
        case .failed: return "stopped"
        }
    }

    var symbol: String {
        switch self {
        case .done: return "checkmark.circle.fill"
        case .waiting: return "hand.raised.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .done: return Color(red: 0.40, green: 0.80, blue: 0.53)
        case .waiting: return Color(red: 0.95, green: 0.76, blue: 0.35)
        case .failed: return Color(red: 0.94, green: 0.44, blue: 0.44)
        }
    }
}

/// The card itself: agent mark, what happened, where, and how long it ran.
/// Sized for a glance from the couch, not for reading.
struct BannerView: View {
    let kind: AgentKind
    let state: BannerState
    let project: String
    let detail: String
    let elapsed: String
    var meta: [String] = []
    var clickable: Bool = false
    var progress: Double = 1

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle()
                    .fill(kind.accent.opacity(0.18))
                    .overlay(Circle().stroke(kind.accent.opacity(0.55), lineWidth: 1))
                Text(kind.glyph)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(kind.accent)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(project)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Image(systemName: state.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(state.tint)
                    Spacer(minLength: 6)
                    Text(elapsed)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))
                }

                // Three lines of what it actually said, not one clipped line.
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 7) {
                    ForEach(Array(meta.enumerated()), id: \.offset) { _, chip in
                        Text(chip)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(.white.opacity(0.08)))
                    }
                    Spacer(minLength: 0)
                    Text(clickable ? "click to open" : kind.label)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.32))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(width: 400, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .fill(Color(red: 0.11, green: 0.11, blue: 0.13).opacity(0.97))
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .stroke(.white.opacity(0.09), lineWidth: 1)
            }
        }
        .overlay(alignment: .bottomLeading) {
            // Time left before it dismisses itself.
            Capsule()
                .fill(kind.accent.opacity(0.85))
                .frame(width: 368 * progress, height: 2)
                .padding(.horizontal, 16)
                .padding(.bottom, 5)
        }
        .shadow(color: .black.opacity(0.45), radius: 22, y: 10)
        .padding(26)
    }
}
