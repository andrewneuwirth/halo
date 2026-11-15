import SwiftUI

/// The lock screen widgets (`LockLayer`) as a module, so Customize can turn them on and off. No tab. Its setting
/// is the older `lockScreenWidgets` (also the Controls page's Lock Screen switch).
@MainActor
final class LockScreenModule: HaloModule, SelfSwitching {
    let id = ModuleID.lockScreen
    let title = "Lock Screen"
    let symbol = "lock"
    let showsTab = false

    private var layer: LockLayer?
    private var halo: HaloContext?

    init() {}

    var isOn: Bool { LockLayer.enabled }

    func setOn(_ on: Bool) {
        LockLayer.enabled = on
        on ? begin() : end()
    }

    func start(_ halo: HaloContext) {
        self.halo = halo
        if isOn { begin() }
    }

    func stop() { end() }

    private func begin() {
        guard layer == nil, let halo else { return }
        layer = LockLayer(media: halo.media, registry: halo.registry)
        layer?.start()
    }

    private func end() {
        layer?.stop()
        layer = nil
    }

    func expanded() -> AnyView { AnyView(EmptyView()) }   // never opened in the notch
}
