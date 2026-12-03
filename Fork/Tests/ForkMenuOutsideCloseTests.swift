// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import Foundation

/// The menu panel closing on a click elsewhere: what closes it, what keeps it.
enum ForkMenuOutsideCloseTests {
    typealias Logic = ForkMenuOutsideCloseLogic

    static func run(_ suite: TestSuite) {
        suite.expect(Logic.closes(.otherAppActivated, blocked: false),
                     "another app coming to the front (its window, the desktop) closes the menu")
        suite.expect(Logic.closes(.click(.island), blocked: false)
            && Logic.closes(.click(.otherStatusItem), blocked: false),
                     "a click on the island or another menu bar icon of Hublot closes the menu")
        suite.expect(!Logic.closes(.click(.menu), blocked: false)
            && !Logic.closes(.click(.menuStatusItem), blocked: false),
                     "a click in the menu, or on its own icon (which toggles it), is left to upstream")
        suite.expect(!Logic.closes(.click(.otherWindow), blocked: false),
                     "Settings, a capture overlay or a pop-up menu do not close it: the menu can still be captured")
        suite.expect(!Logic.closes(.otherAppActivated, blocked: true)
            && !Logic.closes(.click(.island), blocked: true),
                     "while a tool keeps the menu open on purpose (cleaning, Homebrew, an alert), nothing closes it")
        suite.expect(Logic.statusBarWindowClass == "NSStatusBarWindow",
                     "menu bar icons are recognised by AppKit's window class")
        suite.expect(SettingsBackupSupport.exportKeys().contains(DefaultsKey.forkMenuClosesOnOutsideClick),
                     "the setting travels in the settings backup")
    }
}
