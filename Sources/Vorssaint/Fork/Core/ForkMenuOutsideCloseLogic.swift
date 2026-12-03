// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import Foundation

/// When the menu panel closes on a click elsewhere, beside upstream's own
/// outside-click monitor, which never fired on Arthur's Mac (no dismissal in
/// a day of logs). Two signals that need no global event monitor: another app
/// coming to the front (a click on its window or on the desktop), and a click
/// in one of Hublot's own windows that is not the menu: the island, another
/// menu bar icon. Settings, capture overlays and the menu's own pop-up menus
/// are left to upstream's rules. Pure: what was clicked comes in, whether to
/// close goes out.
enum ForkMenuOutsideCloseLogic {
    /// A window of Hublot's that received a click while the menu was open.
    enum ClickTarget: Equatable {
        /// The menu itself, or a sheet or child window of it.
        case menu
        /// The menu bar icon that owns the menu, or one of its metric items:
        /// upstream toggles the menu from there.
        case menuStatusItem
        case island
        /// Another of Hublot's menu bar icons (the battery item).
        case otherStatusItem
        /// Settings, a capture overlay, an editor, a pop-up menu, a tooltip…
        case otherWindow
    }

    enum Trigger: Equatable {
        case otherAppActivated
        case click(ClickTarget)
    }

    /// Whether the menu closes. Never while upstream keeps it open on purpose
    /// (a tool at work, an alert, the AirPlay picker): `blocked`.
    static func closes(_ trigger: Trigger, blocked: Bool) -> Bool {
        guard !blocked else { return false }
        switch trigger {
        case .otherAppActivated: return true
        case .click(let target): return target == .island || target == .otherStatusItem
        }
    }

    /// The window class AppKit gives every menu bar icon's button.
    static let statusBarWindowClass = "NSStatusBarWindow"
}
