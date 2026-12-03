// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import Foundation

/// Volume and brightness shown in the island over full screen (ForkFullscreenLevels).
enum ForkFullscreenLevelsTests {
    typealias Levels = ForkFullscreenLevels

    static func run(_ suite: TestSuite) {
        suite.expect(Levels.isLevel(.volume) && Levels.isLevel(.brightness) && Levels.isLevel(.keyboardLight),
               "the volume, the brightness and the keyboard light are levels a key just moved")
        suite.expect(!Levels.isLevel(.systemNotification) && !Levels.isLevel(.capture) && !Levels.isLevel(.track)
            && !Levels.isLevel(.microphone) && !Levels.isLevel(nil),
               "notifications, captures, songs and the microphone keep upstream's rule in full screen")
        suite.expect(Levels.overFullscreen(enabled: true, hiddenInFullscreen: true)
            && !Levels.overFullscreen(enabled: false, hiddenInFullscreen: true)
            && !Levels.overFullscreen(enabled: true, hiddenInFullscreen: false),
               "only with the option on and while full screen hides the island")
        suite.expect(Defaults.registeredDefaults[DefaultsKey.forkNotchLevelsInFullscreen] as? Bool == true,
               "levels over full screen are on by default")

        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: DefaultsKey.forkNotchLevelsInFullscreen)
        let savedHidden = Levels.islandHiddenInFullscreen
        defer {
            defaults.set(saved, forKey: DefaultsKey.forkNotchLevelsInFullscreen)
            Levels.islandHiddenInFullscreen = savedHidden
        }
        defaults.set(true, forKey: DefaultsKey.forkNotchLevelsInFullscreen)
        Levels.islandHiddenInFullscreen = false
        suite.expect(!Levels.active && !Levels.takes(.volume) && !Levels.drawsNotice(.volume),
               "an island in sight keeps upstream's own path: nothing is added")
        Levels.islandHiddenInFullscreen = true
        suite.expect(Levels.active && Levels.takes(.volume) && Levels.takes(.brightness) && Levels.drawsNotice(.brightness),
               "hidden by full screen, the island takes volume and brightness and draws their notice in full")
        suite.expect(!Levels.takes(.capture) && !Levels.drawsNotice(.systemNotification) && !Levels.drawsNotice(nil),
               "hidden by full screen, any other notice still waits")
        defaults.set(false, forKey: DefaultsKey.forkNotchLevelsInFullscreen)
        suite.expect(!Levels.active && !Levels.takes(.volume) && !Levels.drawsNotice(.volume),
               "with the option off, full screen leaves the keys to macOS as upstream does")
    }
}
