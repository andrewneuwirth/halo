import SwiftUI
import AppKit
import MacToolsKit

/// The Lights tab: the Oasis Ambient lights (`OasisLights`). Power, brightness and the light's own presets.
@MainActor
final class LightsModule: HaloModule, MenuContributor {
    let id = ModuleID.lights
    let title = "Lights"
    let symbol = "lightbulb"

    init() {}

    func start(_ halo: HaloContext) {
        if OasisLights.shared.enabled, OasisLights.shared.signedIn { Task { await OasisLights.shared.refresh() } }
    }

    func menuItems() -> [NSMenuItem] {
        [MenuAction("Oasis Lights", on: OasisLights.shared.enabled) { OasisLights.shared.enabled.toggle() }]
    }

    func expanded() -> AnyView { AnyView(LightsPage(lights: .shared)) }

    func selfCheck() {
        OasisLights.selfCheck()
        let o = OasisLights.shared   // no lights loaded here, so nothing is sent
        precondition(o.voice("turn on light mode") == nil && o.voice("dim the screen") == nil && o.voice("open youtube") == nil,
                     "lights: Tars leaves light mode and screen brightness alone")
        precondition(OasisLights.preset(in: "turn the light red") == "pure_red" && OasisLights.preset(in: "pure red lights") == "pure_red"
                     && OasisLights.preset(in: "make it candle") == "candle" && OasisLights.preset(in: "lights on") == nil, "lights: preset words")
        precondition(o.voice("turn the lights off") != nil && o.voice("make the lamp amber") != nil, "lights: Tars takes lights phrases")
    }
}

private struct LightsPage: View {
    let lights: OasisLights

    var body: some View {
        VStack(spacing: MT.Space.s10) {
            if lights.enabled { oasis.frame(maxHeight: .infinity) }
            if let level = keyboard.level { keyboardRow(level) }
            if !lights.enabled && keyboard.level == nil {
                HaloEmptyState("lightbulb", "No Lights", detail: "Turn on Oasis Lights in Customize Halo, or use a Mac with a keyboard backlight.")
            }
        }
        .frame(maxHeight: .infinity)
        .padding(.bottom, MT.Space.s4)
        .task { keyboard.refresh() }
    }

    private var keyboard: KeyboardLight { .shared }

    /// Like Control Center: the icon turns it on or off, the bar sets the level.
    private func keyboardRow(_ level: Double) -> some View {
        HStack(spacing: MT.Space.s10) {
            Button { keyboard.toggle() } label: {
                Image(systemName: keyboard.isOn ? "light.max" : "light.min").font(HaloType.glyphSmall)
                    .foregroundStyle(keyboard.isOn ? Color.black : Color.mtInk)
                    .frame(width: 28, height: 24)
                    .background(Capsule().fill(keyboard.isOn ? Color.mtInk : Color.mtFillInset))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(keyboard.isOn ? "Turn Keyboard Light Off" : "Turn Keyboard Light On")
            Text("Keyboard").font(HaloType.caption).foregroundStyle(Color.mtInkMuted).fixedSize()
            HaloLevelBar(level) { keyboard.set($0) }.accessibilityLabel("Keyboard Brightness")
            Text(keyboard.isOn ? "\(Int((level * 100).rounded()))%" : "Off")
                .font(HaloType.micro).foregroundStyle(Color.mtInkMuted).frame(width: 32, alignment: .trailing)
        }
        .padding(.horizontal, MT.Space.s12)
    }

    private var oasis: some View {
        Group {
            if !lights.signedIn {
                VStack(spacing: MT.Space.s8) {
                    Image(systemName: "lightbulb.max").font(HaloType.glyphLarge).foregroundStyle(Color.mtInk)
                    Text("Sign in with the Google account you use in the Oasis app.")
                        .font(HaloType.caption).foregroundStyle(Color.mtInkMuted).lineLimit(2).multilineTextAlignment(.center)
                    HaloChip("Connect Oasis", symbol: "person.crop.circle") { lights.signIn() }.fixedSize()
                }
            } else if lights.lights.isEmpty {
                Text("Loading Lights…").font(HaloType.caption).foregroundStyle(Color.mtInkMuted)
            } else {
                VStack(spacing: MT.Space.s12) {
                    HStack(spacing: MT.Space.s10) {
                        Button { lights.set(power: !lights.isOn) } label: {
                            Image(systemName: "power").font(HaloType.glyphRegular)
                                .foregroundStyle(lights.isOn ? Color.black : Color.mtInk)
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(lights.isOn ? Color.mtInk : Color.mtFillInset))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(lights.isOn ? "Turn Lights Off" : "Turn Lights On")
                        HaloLevelBar(lights.level) { lights.set(level: $0) }.accessibilityLabel("Lights Brightness")
                        Text(lights.isOn ? "\(Int((lights.level * 100).rounded()))%" : "Off")
                            .font(HaloType.micro).foregroundStyle(Color.mtInkMuted).frame(width: 32, alignment: .trailing)
                    }
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(lights.modes, id: \.self) { mode in preset(mode) }
                    }
                }
                .padding(.horizontal, MT.Space.s12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contextMenu {
            if lights.signedIn {
                Button("Refresh") { Task { await lights.refresh() } }
                Button("Sign Out of Oasis") { lights.signOut() }
            }
        }
    }

    private func preset(_ mode: String) -> some View {
        let selected = lights.isOn && lights.mode == mode
        return Button { lights.set(mode: mode) } label: {
            VStack(spacing: MT.Space.s4) {
                Circle().fill(OasisLights.swatch(mode)).frame(width: 26, height: 26)
                    .padding(3)
                    .overlay(Circle().stroke(selected ? Color.mtInk : .clear, lineWidth: 1.5))
                Text(OasisLights.title(mode)).font(HaloType.micro)
                    .foregroundStyle(selected ? Color.mtInk : Color.mtInkMuted)
                    .lineLimit(1).minimumScaleFactor(HaloType.microMinScale)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(OasisLights.title(mode))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension OasisLights {
    /// The Oasis app's preset colours (read off its picker); an unknown preset is grey.
    static func swatch(_ mode: String) -> AnyShapeStyle {
        let hex: [String: UInt32] = ["bright": 0xFFFBF0, "neutral": 0xFBF0DC, "soft": 0xFBE3B0, "amber": 0xF8C76A,
                                     "candle": 0xF2B84B, "dusk": 0xE8964E, "pure_red": 0xD9281E]
        func color(_ v: UInt32) -> Color { Color(red: Double(v >> 16 & 0xFF) / 255, green: Double(v >> 8 & 0xFF) / 255, blue: Double(v & 0xFF) / 255) }
        let key = mode.lowercased().replacingOccurrences(of: " ", with: "_")
        if key == "maui" { return AnyShapeStyle(LinearGradient(colors: [color(0xF5A030), color(0xEE5A1C)], startPoint: .topLeading, endPoint: .bottomTrailing)) }
        return AnyShapeStyle(hex[key].map(color) ?? Color.mtFillHover)
    }

    /// The preset a phrase names: its title or an everyday word for it ("red", "white"), longest first.
    static func preset(in phrase: String) -> String? {
        let t = " " + phrase.lowercased() + " "
        let aliases = ["pure_red": ["red"], "maui": ["orange", "sunset"], "bright": ["white", "daylight"], "candle": ["candlelight"]]
        let words = presets.flatMap { p in ([title(p.name).lowercased()] + (aliases[p.name] ?? [])).map { ($0, p.name) } }
        return words.sorted { $0.0.count > $1.0.count }.first { t.contains(" " + $0.0 + " ") }?.1
    }

    /// A Tars step about the lights → what was done; nil when the step isn't about them.
    /// "lights off", "lights to 40", "dim the lights", "make the lights amber", "are the lights on".
    /// `skill`/`brainPreset` come from Tars's brain when it routed the step to the lights (no light word needed then).
    func voice(_ step: String, skill: String? = nil, preset brainPreset: String? = nil) -> String? {
        let t = " " + step.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "%" } + " "
        func has(_ pattern: String) -> Bool { t.range(of: pattern, options: .regularExpression) != nil }
        // "light mode" is the Mac's appearance, not these lights.
        guard skill != nil || has(#"\b(lights|lamps?|ambients?|oasis)\b"#) || (has(#"\blight\b"#) && !has(#"\blight (mode|theme|appearance)\b"#)) else { return nil }
        guard enabled else { return "Oasis Lights Are Off In Halo" }
        guard signedIn, !lights.isEmpty else { return signedIn ? "Lights Still Loading" : "Connect Oasis in Halo First" }
        let percent = t.range(of: #"\b\d{1,3}\b"#, options: .regularExpression).flatMap { Int(t[$0]) }.map { Double(min($0, 100)) / 100 }
        let preset = brainPreset ?? Self.preset(in: t)
        let pct = { "\(Int((self.level * 100).rounded()))%" }

        if skill == "are_the_lights_on" || has(#"^ (are|is) |\b(what|which)\b"#) {
            return isOn ? "Lights On" + (mode.map { ", \(Self.title($0))" } ?? "") + ", \(pct())" : "Lights Off"
        }
        if has(#"\b(off|out)\b"#) { set(power: false); return "Lights Off" }
        // "turn the brightness of the red light down": a colour word can just describe the lights, so a brighter/dimmer
        // ask with no number changes the brightness, never the preset.
        let dimmer = has(#"\b(dim|dimmer|darker|lower|down)\b"#), brighter = has(#"\b(brighter|brighten|raise|up|max|full)\b"#)
        if percent == nil, skill != "light_preset", dimmer || brighter || skill == "lights_brightness" {
            if brighter { set(level: has(#"\b(max|full)\b"#) ? 1 : min((isOn ? level : 0.3) + 0.2, 1)) }
            else { set(level: max((isOn ? level : 0.3) - 0.2, 0.05)) }
            return "Lights \(pct())"
        }
        if preset != nil || percent != nil {
            if let preset { set(mode: preset) }
            if let percent { set(level: max(percent, 0.01)) }
            return "Lights " + [preset.map(Self.title), percent.map { "\(Int(($0 * 100).rounded()))%" }].compactMap { $0 }.joined(separator: ", ")
        }
        if has(#"\b(dim|dimmer|darker|lower|down)\b"#) { set(level: max((isOn ? level : 0.3) - 0.2, 0.05)); return "Lights \(pct())" }
        if has(#"\b(brighter|brighten|raise|up|max|full)\b"#) {
            set(level: has(#"\b(max|full)\b"#) ? 1 : min((isOn ? level : 0.3) + 0.2, 1)); return "Lights \(pct())"
        }
        if has(#"\bon\b"#) { set(power: true); return "Lights On" }
        if skill == "lights_on_or_off" || has(#"\b(toggle|switch|flip)\b"#) { let on = !isOn; set(power: on); return on ? "Lights On" : "Lights Off" }
        return nil
    }
}
