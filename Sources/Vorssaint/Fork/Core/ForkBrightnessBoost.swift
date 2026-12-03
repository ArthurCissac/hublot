// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import Foundation

/// The brightness key past 100 % on an XDR MacBook Pro: at full brightness,
/// each further press raises upstream's extra brightness (the panel's HDR
/// headroom, ExtraBrightnessService) by one step, and the key down takes it
/// back step by step before the normal brightness moves. Pure choices; the
/// key, the island and the settings live in ForkBrightnessBoostKeys.
enum ForkBrightnessBoost {
    /// Steps past 100 %: 105, 110 … 150 %, each a tenth of the boost.
    static let steps = 10

    /// What the island shows at the top of the boost, whatever the panel
    /// really reaches there (the ceiling's full bonus).
    static let shownMaximum = 150

    /// The brightness from which the key up goes past 100 % (a level read
    /// back a hair under full still counts as full).
    static let fullBrightness = 0.995

    /// The boost after a press, 0 (off) to 100, or nil when the press is the
    /// normal brightness's: up below full brightness, down with no boost.
    /// Up at the top stays at 100 (the press is still taken, so macOS draws
    /// nothing). Levels snap to the steps, whatever the slider left.
    static func next(boost: Int, brightness: Double, up: Bool) -> Int? {
        let step = 100 / steps
        let current = min(max(boost, 0), 100)
        if up {
            guard brightness >= fullBrightness else { return nil }
            return min(100, (current / step + 1) * step)
        }
        guard current > 0 else { return nil }
        return max(0, ((current + step - 1) / step - 1) * step)
    }

    /// Full screen, the XDR panels of the MacBook Pro hold 1000 nits; their
    /// HDR peak (the reference) is 1600, reached only by small highlights.
    static let sustainedShareOfPeak = 1000.0 / 1600.0

    /// The bonus that takes the panel to its sustained full-screen 1000 nits:
    /// 0.67 for the 600 nit generations (M3 onwards), 1.0 for the 500 nit ones.
    static func maximumBonus(referenceEDR: Double) -> Double {
        max(referenceEDR * sustainedShareOfPeak - 1, 0)
    }

    /// Upstream's boost curve, or with the maximum ceiling the one reaching
    /// 1000 nits. Never lower than upstream's own bonus.
    static func reference(_ upstream: (referenceEDR: Double, bonus: Double),
                          maximum: Bool) -> (referenceEDR: Double, bonus: Double) {
        guard maximum else { return upstream }
        return (upstream.referenceEDR, max(upstream.bonus, maximumBonus(referenceEDR: upstream.referenceEDR)))
    }

    /// Upstream's boost curve with the ceiling the settings ask for.
    static func reference(_ upstream: (referenceEDR: Double, bonus: Double)) -> (referenceEDR: Double, bonus: Double) {
        reference(upstream, maximum: UserDefaults.standard.bool(forKey: DefaultsKey.forkBrightnessBoostMaximum))
    }

    /// The brightness the island shows for a boost, in steps of 5 %: 100 %
    /// with none, 150 % at the top, where the panel gives the ceiling's full
    /// bonus (×1.66 with the maximum ceiling, ×1.48 with upstream's).
    static func shownPercent(boost: Int) -> Int {
        let share = Double(min(max(boost, 0), 100)) / 100
        return 100 + Int((share * Double(shownMaximum - 100)).rounded())
    }

    /// Whether a boost the keys turned on must go: the brightness fell under
    /// full (the Control Center slider, automatic brightness).
    static func endsBoost(brightness: Double) -> Bool {
        brightness < 0.99
    }

    /// The key's way in from upstream's brightness tap, which runs on the main
    /// thread: nil until ForkBrightnessBoostKeys starts, and in the tests, so
    /// the press stays upstream's. Arguments: the brightness read before the
    /// press, its step (its sign is the direction), whether the display is
    /// the built-in one. True when the press was taken.
    static var keyHandler: ((Double, Double, Bool) -> Bool)?

    static func handlesKey(current: Double, delta: Double, builtIn: Bool) -> Bool {
        keyHandler?(current, delta, builtIn) ?? false
    }
}
