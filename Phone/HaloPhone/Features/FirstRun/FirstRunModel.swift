import Foundation
import Observation

/// The one-time setup shown before Home starts looking for the Mac.
@Observable
final class FirstRunModel {
    enum Step: Int, CaseIterable, Comparable {
        case openMac = 1, allowNetwork, typeCode
        static func < (lhs: Step, rhs: Step) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    static let doneKey = "firstRunDone"

    private(set) var step: Step = .openMac
    let link: any LinkService
    @ObservationIgnored private let defaults: UserDefaults

    init(link: any LinkService, defaults: UserDefaults = .standard) {
        self.link = link
        self.defaults = defaults
        #if DEBUG
        // Screenshot hook: `-firstRunStep 2` starts on that step.
        if let start = Step(rawValue: defaults.integer(forKey: "firstRunStep")) {
            step = start
            if start == .typeCode { link.start() }
        }
        #endif
    }

    /// Only for someone who has never finished it and has no paired Mac (people upgrading skip it).
    static func isNeeded(link: any LinkService, defaults: UserDefaults = .standard) -> Bool {
        #if DEBUG
        // `-firstRun YES|NO` forces it; `-mock` runs (screenshots, tests) skip it unless forced.
        if defaults.object(forKey: "firstRun") != nil { return defaults.bool(forKey: "firstRun") }
        if defaults.string(forKey: "mock") != nil { return false }
        #endif
        return !defaults.bool(forKey: doneKey) && link.pairedMacName == nil
    }

    func next() {
        switch step {
        case .openMac: step = .allowNetwork
        case .allowNetwork: allowNetwork()
        case .typeCode: break
        }
    }

    /// Browsing for the Mac is what makes iOS ask for Local Network, so it starts only on this tap.
    func allowNetwork() {
        link.start()
        step = .typeCode
    }

    func finish() {
        defaults.set(true, forKey: Self.doneKey)
    }
}
