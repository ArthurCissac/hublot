// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import AppKit
import SwiftUI

/// The brightness key past 100 % on an XDR MacBook Pro (ForkBrightnessBoost).
/// Upstream's brightness tap hands each press it owns on the built-in panel
/// to `ForkBrightnessBoost.handlesKey` first; a press this takes drives
/// upstream's extra brightness through its own two settings, and the island
/// shows the total in steps of 5 %, up to 150 %.
///
/// On demand only: a boost left on by a previous run is turned off at launch.
/// One the key turned on ends when the brightness falls under full, or when
/// the Mac goes to sleep; watching for that (a 1.5 s reading and a sleep
/// observer) exists only while such a boost runs.
final class ForkBrightnessBoostKeys {
    static let shared = ForkBrightnessBoostKeys()

    private var watch: Timer?
    private var sleepObservers: [NSObjectProtocol] = []
    /// The boost under way was turned on by the key, not by the menu's switch.
    private var engagedByKey = false

    private var wanted: Bool {
        UserDefaults.standard.bool(forKey: DefaultsKey.forkBrightnessBoostKeys)
            && AppFeature.extraBrightness.isAvailable && AppFeature.brightness.isAvailable
    }

    func start() {
        ForkBrightnessBoost.keyHandler = { [weak self] current, delta, builtIn in
            self?.handle(current: current, delta: delta, builtIn: builtIn) ?? false
        }
        guard wanted, UserDefaults.standard.bool(forKey: DefaultsKey.extraBrightnessEnabled) else { return }
        UserDefaults.standard.set(false, forKey: DefaultsKey.extraBrightnessEnabled)
        ExtraBrightnessService.shared.syncWithPreferences()
    }

    /// Upstream's tap, on the main thread. True when the press is taken.
    private func handle(current: Double, delta: Double, builtIn: Bool) -> Bool {
        guard wanted, builtIn, delta != 0, ExtraBrightnessService.shared.supported else { return false }
        let defaults = UserDefaults.standard
        let boost = defaults.bool(forKey: DefaultsKey.extraBrightnessEnabled)
            ? defaults.integer(forKey: DefaultsKey.extraBrightnessLevel) : 0
        guard let next = ForkBrightnessBoost.next(boost: boost, brightness: current, up: delta > 0) else { return false }
        apply(next)
        showInIsland(next)
        return true
    }

    private func apply(_ boost: Int) {
        guard boost > 0 else { endBoost(); return }
        let defaults = UserDefaults.standard
        let wasOn = defaults.bool(forKey: DefaultsKey.extraBrightnessEnabled)
        defaults.set(boost, forKey: DefaultsKey.extraBrightnessLevel)
        if !wasOn {
            defaults.set(true, forKey: DefaultsKey.extraBrightnessEnabled)
            engagedByKey = true
            ExtraBrightnessService.shared.syncWithPreferences()
        }
        ExtraBrightnessService.shared.levelDidChange()
        if engagedByKey { startWatching() }
    }

    /// Off, and the watching with it. The level stays for the menu's switch.
    private func endBoost() {
        stopWatching()
        engagedByKey = false
        guard UserDefaults.standard.bool(forKey: DefaultsKey.extraBrightnessEnabled) else { return }
        UserDefaults.standard.set(false, forKey: DefaultsKey.extraBrightnessEnabled)
        ExtraBrightnessService.shared.syncWithPreferences()
    }

    private func showInIsland(_ boost: Int) {
        let text = FeatureStrings.notch(L10n.shared.language)
        _ = NotchService.shared.show(NotchNotice(event: .brightness, title: text.brightness,
                                                 detail: "\(ForkBrightnessBoost.shownPercent(boost: boost))%",
                                                 symbol: "sun.max.fill", level: 1))
    }

    // MARK: - Ending a boost the key turned on

    private func startWatching() {
        guard watch == nil else { return }
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.checkBrightness() }
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            sleepObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.endBoost()
            })
        }
    }

    private func stopWatching() {
        watch?.invalidate()
        watch = nil
        sleepObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        sleepObservers = []
    }

    private func checkBrightness() {
        // Turned off elsewhere (the menu's switch, the feature): nothing left to watch.
        guard UserDefaults.standard.bool(forKey: DefaultsKey.extraBrightnessEnabled) else {
            stopWatching()
            engagedByKey = false
            return
        }
        guard let read = BrightnessBridge.getBrightness, let id = Self.builtInDisplayID() else { return }
        var value: Float = 0
        guard read(id, &value) == 0 else { return }
        if ForkBrightnessBoost.endsBoost(brightness: Double(value)) { endBoost() }
    }

    private static func builtInDisplayID() -> CGDirectDisplayID? {
        NSScreen.screens.lazy
            .compactMap { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
            .first { CGDisplayIsBuiltin($0) != 0 }
    }
}

/// The two settings of the key past 100 %, placed by one line in upstream's
/// extra brightness card, under its switch and level.
struct ForkBrightnessBoostSettingsRows: View {
    @AppStorage(DefaultsKey.forkBrightnessBoostKeys) private var keys = true
    @AppStorage(DefaultsKey.forkBrightnessBoostMaximum) private var maximum = true

    var body: some View {
        let text = ForkBrightnessBoostStrings.current
        VStack(alignment: .leading, spacing: 8) {
            ForkOptionRow(symbol: "sun.max", title: text.keysToggle, caption: text.keysCaption) {
                Toggle(text.keysToggle, isOn: $keys).labelsHidden().toggleStyle(.switch)
            }
            ForkOptionRow(symbol: "sun.max.trianglebadge.exclamationmark", title: text.maximumToggle,
                          caption: text.maximumCaption) {
                Toggle(text.maximumToggle, isOn: $maximum).labelsHidden().toggleStyle(.switch)
                    .onChange(of: maximum) { _, _ in ExtraBrightnessService.shared.levelDidChange() }
            }
        }
    }
}
