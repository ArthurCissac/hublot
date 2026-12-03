// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import Foundation

/// Hublot's own charge limit. The M4's firmware has none of the SMC keys other
/// tools used to stop charging (`CHTE`, `CH0B`, `CH0C`, `BCLM`); the one charge
/// key it lets anyone write is `CHIE`, which cuts the adapter. So above the
/// limit Hublot cuts the adapter, the Mac runs on its battery and falls one or
/// two percent, then the adapter comes back. "Charge to 100 %" lets it through
/// until the battery is full or the charger comes out.
///
/// Pure: readings and settings come in, what to do with the adapter goes out.
/// The app (`ForkChargeLimit`) and the privileged helper
/// (`Sources/ForkChargeLimitHelper`) both follow these rules.
enum ForkChargeLimitPolicy {
    // MARK: - The limit

    static let defaultLimit = 80
    static let limitRange = 50...95
    static let limitStep = 5

    /// A stored limit, back on the slider's steps and inside its range.
    static func clampedLimit(_ value: Int) -> Int {
        let stepped = Int((Double(value) / Double(limitStep)).rounded()) * limitStep
        return min(max(stepped, limitRange.lowerBound), limitRange.upperBound)
    }

    /// The adapter comes back this far below the limit.
    static let hysteresis = 2

    /// Below this level the adapter is never held off, whatever asks for it:
    /// the helper checks it too, on its own reading.
    static let safetyFloor = 20

    // MARK: - Holding the adapter off

    /// The Mac's battery as macOS describes it, untouched by Hublot's masking.
    struct Reading: Equatable {
        let percent: Int
        /// macOS says the Mac runs on its adapter.
        let onPower: Bool
        let charging: Bool
        /// The adapter is detected even while its power is cut
        /// (`AppleRawExternalConnected`); nil when the registry does not say.
        let adapterPresent: Bool?

        init(percent: Int, onPower: Bool, charging: Bool, adapterPresent: Bool? = nil) {
            self.percent = percent
            self.onPower = onPower
            self.charging = charging
            self.adapterPresent = adapterPresent
        }
    }

    struct State: Equatable {
        var enabled: Bool
        var limit: Int
        var chargingToFull = false
        /// Hublot holds the adapter off.
        var adapterHeld = false
        /// The adapter stayed detected once held off: losing it then means
        /// the charger really came out.
        var presenceTracked = false
    }

    enum Action: Equatable { case holdAdapter, releaseAdapter, none }

    static func action(_ state: State, _ reading: Reading) -> Action {
        if state.adapterHeld {
            let unplugged = state.presenceTracked && reading.adapterPresent == false
            let release = !state.enabled || state.chargingToFull
                || reading.percent <= state.limit - hysteresis
                || reading.percent < safetyFloor || unplugged
            return release ? .releaseAdapter : .none
        }
        let hold = state.enabled && !state.chargingToFull && reading.onPower
            && reading.percent >= state.limit && reading.percent >= safetyFloor
        return hold ? .holdAdapter : .none
    }

    /// Once the adapter is held off, the registry tells whether the charger is
    /// still there only if it kept saying so.
    static func tracksPresence(afterHold reading: Reading) -> Bool {
        reading.adapterPresent == true
    }

    /// Holding the adapter off worked if the Mac no longer charges from it.
    /// Writing `CHIE` either cuts the adapter (on battery) or only stops the
    /// charge (on power, not charging): both hold the level.
    static func holdTookEffect(_ reading: Reading) -> Bool {
        !(reading.onPower && reading.charging)
    }

    /// The hold is checked this long after it is asked, then once more, before
    /// the limit is declared unsupported on this Mac.
    static let holdChecks: [TimeInterval] = [15, 45]

    // MARK: - What the rest of Hublot sees

    /// While Hublot holds the adapter off, the Mac is still plugged in, with
    /// its charge paused: the battery panel, its icon and the charger's sounds
    /// and pills see that, not a charger coming and going at every cycle.
    static func displayedPower(onPower: Bool, charging: Bool, adapterHeld: Bool) -> (onPower: Bool, charging: Bool) {
        adapterHeld ? (true, false) : (onPower, charging)
    }

    // MARK: - Charging to 100 %

    struct ChargeToFull: Equatable {
        var active = false
        /// The adapter was seen powering the Mac since the charge started:
        /// until then its absence is the cut not yet lifted.
        var sawPower = false

        static let started = ChargeToFull(active: true, sawPower: false)
    }

    /// The charge to 100 % ends when the battery is full or the charger comes out.
    static func update(_ charge: ChargeToFull, _ reading: Reading) -> ChargeToFull {
        guard charge.active else { return charge }
        if reading.percent >= 100 { return ChargeToFull() }
        if reading.onPower { return ChargeToFull(active: true, sawPower: true) }
        return charge.sawPower ? ChargeToFull() : charge
    }

    enum ChargeButton: Equatable { case hidden, start, charging }

    /// The panel's button: it starts the charge while the limit holds a Mac
    /// that is plugged in and not full, and shows the charge under way (a
    /// click there goes back to the limit). Without the limit the Mac already
    /// charges to 100 %: no button.
    static func chargeButton(limitActive: Bool, percent: Int, pluggedIn: Bool, chargingToFull: Bool) -> ChargeButton {
        guard limitActive, percent < 100 else { return .hidden }
        if chargingToFull { return .charging }
        return pluggedIn ? .start : .hidden
    }

    // MARK: - The helper's lease

    /// The app renews the hold this often, and the helper gives the adapter
    /// back when a lease runs out: a frozen or killed app never leaves it cut.
    static let heartbeatInterval: TimeInterval = 20
    static let leaseSeconds: TimeInterval = 60
    static let leaseRange: ClosedRange<TimeInterval> = 10...300

    static func validLease(_ seconds: TimeInterval) -> Bool {
        seconds.isFinite && leaseRange.contains(seconds)
    }

    /// Why the helper gave the adapter back. `reset`: the system set `CHIE`
    /// back on its own; `recovery`: found cut at launch, or a failed write.
    enum ReleaseReason: String, Codable, Equatable {
        case asked, leaseExpired, lowBattery, appGone, sleep, shutdown, recovery, reset
    }

    /// What the helper's watchdog decides each second while it holds the
    /// adapter off. An unknown level counts as too low.
    static func helperRelease(leaseAge: TimeInterval, lease: TimeInterval, percent: Int?) -> ReleaseReason? {
        if leaseAge > lease { return .leaseExpired }
        guard let percent, percent >= safetyFloor else { return .lowBattery }
        return nil
    }

    /// The helper refuses to cut the adapter on a low or unreadable battery.
    static func helperMayHold(percent: Int?) -> Bool {
        guard let percent else { return false }
        return percent >= safetyFloor
    }

    // MARK: - The SMC key

    /// The only key the helper writes, and the only two values.
    static let adapterKey = "CHIE"
    static let adapterOffByte: UInt8 = 0x08
    static let adapterOnByte: UInt8 = 0x00

    static func adapterBytes(off: Bool) -> [UInt8] {
        [off ? adapterOffByte : adapterOnByte]
    }

    /// The key as the firmware describes it must be one byte wide.
    static func validAdapterKey(size: UInt32, type: String) -> Bool {
        size == 1 && (type == "hex_" || type == "ui8 " || type == "flag")
    }

    /// Read back: off for any value but zero.
    static func adapterIsOff(_ bytes: [UInt8]?) -> Bool? {
        guard let bytes, bytes.count == 1 else { return nil }
        return bytes[0] != adapterOnByte
    }
}
