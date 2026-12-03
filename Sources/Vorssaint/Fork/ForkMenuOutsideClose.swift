// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import AppKit
import os

/// Closes the menu panel when another app comes to the front or when the
/// island or another of Hublot's menu bar icons is clicked
/// (`ForkMenuOutsideCloseLogic`). Upstream's outside-click monitor stays in
/// place; this only adds signals it does not depend on.
///
/// While on (`forkMenuClosesOnOutsideClick`, on by default), it listens to
/// app activations and to clicks in Hublot's own windows, and does nothing
/// else until the menu is open. A refused close is logged with what kept the
/// menu open, so a state stuck "open" shows in the logs.
final class ForkMenuOutsideClose {
    static let shared = ForkMenuOutsideClose()
    typealias Logic = ForkMenuOutsideCloseLogic

    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Hublot", category: "MenuOutsideClose")
    private var activationObserver: NSObjectProtocol?
    private var clickMonitor: Any?
    private var defaultsObserver: NSObjectProtocol?

    func start() {
        guard defaultsObserver == nil else { return }
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                                  object: UserDefaults.standard, queue: .main) { [weak self] _ in
            self?.sync()
        }
        sync()
    }

    private func sync() {
        let wanted = UserDefaults.standard.bool(forKey: DefaultsKey.forkMenuClosesOnOutsideClick)
        if wanted, activationObserver == nil {
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
                self?.handle(.otherAppActivated)
            }
            clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                self?.handleClick(event)
                return event
            }
        } else if !wanted, let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
            if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
            clickMonitor = nil
        }
    }

    private var delegate: AppDelegate? { NSApp.delegate as? AppDelegate }

    private func handleClick(_ event: NSEvent) {
        guard let delegate, let menu = delegate.forkMenuPanelWindow else { return }
        handle(.click(target(of: event, menu: menu, delegate: delegate)))
    }

    private func target(of event: NSEvent, menu: NSWindow, delegate: AppDelegate) -> Logic.ClickTarget {
        guard let window = event.window else { return .otherWindow }
        if Self.belongs(window, to: menu) { return .menu }
        if delegate.forkIsMenuStatusItem(at: NSEvent.mouseLocation) { return .menuStatusItem }
        if window is NotchPanel { return .island }
        if window.className == Logic.statusBarWindowClass { return .otherStatusItem }
        return .otherWindow
    }

    /// The menu itself, or a sheet or child window hanging from it.
    private static func belongs(_ window: NSWindow, to menu: NSWindow) -> Bool {
        var current: NSWindow? = window
        while let candidate = current {
            if candidate === menu { return true }
            current = candidate.parent ?? candidate.sheetParent
        }
        return false
    }

    private func handle(_ trigger: Logic.Trigger) {
        guard let delegate, delegate.forkMenuPanelWindow != nil else { return }
        let state = PanelInteractionState.shared
        let blocked = state.preventsPopoverDismissal
        if Logic.closes(trigger, blocked: blocked) {
            log.notice("Menu closed: \(String(describing: trigger), privacy: .public)")
            delegate.forkCloseMenuPanel()
        } else if blocked {
            log.notice("Menu kept open: \(String(describing: trigger), privacy: .public) keepsOpen=\(state.viewKeepsPopoverOpen) modal=\(state.isPresentingPopoverModal) airPlay=\(AirPlayRouteManager.isPresentingPicker)")
        }
    }
}
