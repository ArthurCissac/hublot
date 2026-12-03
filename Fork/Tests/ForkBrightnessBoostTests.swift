// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import Foundation

/// The brightness key past 100 % on an XDR MacBook Pro (ForkBrightnessBoost).
enum ForkBrightnessBoostTests {
    typealias Boost = ForkBrightnessBoost

    static func run(_ suite: TestSuite) {
        suite.expect(Boost.next(boost: 0, brightness: 0.8, up: true) == nil
            && Boost.next(boost: 0, brightness: 0.8, up: false) == nil,
               "under full brightness, with no boost, both keys stay the normal brightness's")
        suite.expect(Boost.next(boost: 0, brightness: 1, up: true) == 10
            && Boost.next(boost: 0, brightness: 0.996, up: true) == 10,
               "at full brightness, the key up starts the boost at its first step")
        var boost = 0
        var shown: [Int] = []
        for _ in 0..<11 { boost = Boost.next(boost: boost, brightness: 1, up: true) ?? -1; shown.append(Boost.shownPercent(boost: boost)) }
        suite.expect(shown == [105, 110, 115, 120, 125, 130, 135, 140, 145, 150, 150] && boost == 100,
               "ten presses climb 105, 110 … 150 % and an eleventh stays there, still taken")
        shown = []
        for _ in 0..<10 { boost = Boost.next(boost: boost, brightness: 1, up: false) ?? -1; shown.append(Boost.shownPercent(boost: boost)) }
        suite.expect(shown == [145, 140, 135, 130, 125, 120, 115, 110, 105, 100] && boost == 0
            && Boost.next(boost: 0, brightness: 1, up: false) == nil,
               "the key down takes the boost back 5 % at a time, then the normal brightness moves")
        suite.expect(Boost.next(boost: 35, brightness: 1, up: true) == 40 && Boost.next(boost: 35, brightness: 1, up: false) == 30
            && Boost.next(boost: 100, brightness: 0.5, up: false) == 90,
               "a level left by the slider snaps to the steps; the key down takes a boost back whatever the brightness")

        let m4 = (referenceEDR: 2.66, bonus: 0.48), m1 = (referenceEDR: 3.2, bonus: 0.58)
        suite.expect(abs(Boost.maximumBonus(referenceEDR: 2.66) - 0.6625) < 1e-9
            && abs(Boost.maximumBonus(referenceEDR: 3.2) - 1.0) < 1e-9 && Boost.maximumBonus(referenceEDR: 1) == 0,
               "the maximum ceiling takes a 600 nit panel to ×1.66 and a 500 nit one to ×2: 1000 nits both")
        suite.expect(Boost.reference(m4, maximum: false) == m4 && Boost.reference(m4, maximum: true).bonus == Boost.maximumBonus(referenceEDR: 2.66)
            && Boost.reference(m1, maximum: true).referenceEDR == 3.2
            && Boost.reference((referenceEDR: 2.66, bonus: 0.9), maximum: true).bonus == 0.9,
               "the standard ceiling is upstream's; the maximum one never lowers upstream's bonus")
        suite.expect(Boost.shownPercent(boost: 0) == 100 && Boost.shownPercent(boost: 50) == 125
            && Boost.shownPercent(boost: 100) == Boost.shownMaximum && Boost.shownMaximum == 150,
               "the island shows 100 to 150 %, 150 being the ceiling's full bonus (×1.66 with the maximum ceiling)")
        suite.expect(Boost.endsBoost(brightness: 0.9) && !Boost.endsBoost(brightness: 0.995) && !Boost.endsBoost(brightness: 1),
               "a boost the keys turned on ends when the brightness falls under full")

        let savedHandler = Boost.keyHandler
        defer { Boost.keyHandler = savedHandler }
        Boost.keyHandler = nil
        suite.expect(!Boost.handlesKey(current: 1, delta: 0.0625, builtIn: true),
               "before the keys start, every press stays upstream's")
        Boost.keyHandler = { current, delta, builtIn in current == 1 && delta > 0 && builtIn }
        suite.expect(Boost.handlesKey(current: 1, delta: 0.0625, builtIn: true)
            && !Boost.handlesKey(current: 1, delta: 0.0625, builtIn: false),
               "once started, the handler decides and gets the press's reading, step and display")
        suite.expect(Defaults.registeredDefaults[DefaultsKey.forkBrightnessBoostKeys] as? Bool == true
            && Defaults.registeredDefaults[DefaultsKey.forkBrightnessBoostMaximum] as? Bool == true,
               "the key past 100 % and the maximum ceiling are on by default")
    }
}
