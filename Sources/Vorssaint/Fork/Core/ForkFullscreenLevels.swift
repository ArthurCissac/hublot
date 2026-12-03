// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import Foundation

/// The levels a key just moved (volume, brightness, keyboard light) shown in
/// the island over a full-screen app, instead of macOS's own indicator.
/// Upstream hides the island in full screen when asked and then leaves those
/// keys to macOS; with this option the island still takes them, draws the
/// notice in full, and goes back to its bare cutout when the notice ends.
///
/// Upstream's lines that decide ask `active`, `takes` and `drawsNotice` beside
/// their own `acceptsSystemFeedback` and `showsSystemFeedback`, so every other
/// notice keeps upstream's rules.
enum ForkFullscreenLevels {
    /// Whether full screen hides the island now. Main thread only: set by
    /// ForkNotchFullscreenLevels from the island's own notification, the
    /// moment the island changes, before it re-routes its keys.
    static var islandHiddenInFullscreen = false

    static var enabled: Bool {
        UserDefaults.standard.bool(forKey: DefaultsKey.forkNotchLevelsInFullscreen)
    }

    /// The island takes the level keys and their notices although full
    /// screen hides it.
    static var active: Bool {
        overFullscreen(enabled: enabled, hiddenInFullscreen: islandHiddenInFullscreen)
    }

    /// A notice of this kind may show now although full screen hides the island.
    static func takes(_ event: NotchEvent) -> Bool {
        isLevel(event) && active
    }

    /// The island hidden by full screen draws in full for the notice it
    /// shows, rather than as a bare cutout.
    static func drawsNotice(_ event: NotchEvent?) -> Bool {
        isLevel(event) && active
    }

    /// The notices that may come over full screen.
    static func isLevel(_ event: NotchEvent?) -> Bool {
        event == .volume || event == .brightness || event == .keyboardLight
    }

    /// Only with the option on and while full screen hides the island: an
    /// island hidden for any other reason keeps upstream's rules.
    static func overFullscreen(enabled: Bool, hiddenInFullscreen: Bool) -> Bool {
        enabled && hiddenInFullscreen
    }
}
