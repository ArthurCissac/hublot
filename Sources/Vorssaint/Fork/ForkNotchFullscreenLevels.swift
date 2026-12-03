// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import Foundation

/// Keeps ForkFullscreenLevels told whether full screen hides the island, from
/// the notification the island already posts when that changes. No timer, no
/// polling: one observer, which reads a flag and writes a flag.
final class ForkNotchFullscreenLevels {
    static let shared = ForkNotchFullscreenLevels()

    private var observer: NSObjectProtocol?

    func start() {
        guard observer == nil else { return }
        ForkFullscreenLevels.islandHiddenInFullscreen = NotchService.shared.hiddenInFullscreen
        // No queue: the flag changes while the island posts, on the main
        // thread, before the island goes on to re-route its keys.
        observer = NotificationCenter.default.addObserver(forName: NotchService.fullscreenVisibilityDidChange,
                                                          object: nil, queue: nil) { note in
            ForkFullscreenLevels.islandHiddenInFullscreen = note.userInfo?["hidden"] as? Bool ?? false
        }
    }
}
