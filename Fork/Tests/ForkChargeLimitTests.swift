// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import Foundation

/// Hublot's charge limit: when the adapter is cut and given back, the charge
/// to 100 %, the helper's lease and safety floor, its only SMC key, and the
/// identities the app and the helper check on each other.
enum ForkChargeLimitTests {
    typealias Policy = ForkChargeLimitPolicy
    typealias Reading = Policy.Reading
    typealias State = Policy.State

    static func run(_ suite: TestSuite) {
        limitAndDecisions(suite)
        chargeToFull(suite)
        helper(suite)
        identities(suite)
    }

    private static func limitAndDecisions(_ suite: TestSuite) {
        suite.expect(Policy.defaultLimit == 80 && Policy.limitRange == 50...95 && Policy.limitStep == 5,
                     "the limit defaults to 80 %, from 50 to 95 % by steps of 5")
        suite.expect(Policy.clampedLimit(80) == 80 && Policy.clampedLimit(83) == 85 && Policy.clampedLimit(82) == 80
            && Policy.clampedLimit(20) == 50 && Policy.clampedLimit(100) == 95 && Policy.clampedLimit(0) == 50,
                     "a stored limit comes back on the slider's steps and inside its range")

        let on = State(enabled: true, limit: 80)
        suite.expect(Policy.action(on, Reading(percent: 80, onPower: true, charging: true)) == .holdAdapter
            && Policy.action(on, Reading(percent: 92, onPower: true, charging: false)) == .holdAdapter,
                     "plugged in at or above the limit, the adapter is cut")
        suite.expect(Policy.action(on, Reading(percent: 79, onPower: true, charging: true)) == .none
            && Policy.action(on, Reading(percent: 85, onPower: false, charging: false)) == .none,
                     "below the limit, or on battery, the adapter is left alone")

        var held = on
        held.adapterHeld = true
        suite.expect(Policy.action(held, Reading(percent: 80, onPower: false, charging: false)) == .none
            && Policy.action(held, Reading(percent: 79, onPower: false, charging: false)) == .none
            && Policy.action(held, Reading(percent: 78, onPower: false, charging: false)) == .releaseAdapter,
                     "the adapter comes back 2 % under the limit: the battery falls 1 or 2 % between charges")
        suite.expect(Policy.action(on, Reading(percent: 78, onPower: true, charging: true)) == .none
            && Policy.action(on, Reading(percent: 79, onPower: true, charging: true)) == .none,
                     "once back, the adapter charges up to the limit again before the next cut: no flapping")

        var off = held
        off.enabled = false
        suite.expect(Policy.action(off, Reading(percent: 90, onPower: false, charging: false)) == .releaseAdapter
            && Policy.action(State(enabled: false, limit: 80), Reading(percent: 90, onPower: true, charging: true)) == .none,
                     "turned off, the limit gives the adapter back and cuts nothing")

        suite.expect(Policy.action(held, Reading(percent: 19, onPower: false, charging: false)) == .releaseAdapter
            && Policy.action(State(enabled: true, limit: 50), Reading(percent: 19, onPower: true, charging: true)) == .none
            && Policy.safetyFloor == 20,
                     "under 20 % the adapter is never held off")

        var tracked = held
        tracked.presenceTracked = true
        suite.expect(Policy.action(tracked, Reading(percent: 85, onPower: false, charging: false, adapterPresent: false)) == .releaseAdapter
            && Policy.action(held, Reading(percent: 85, onPower: false, charging: false, adapterPresent: false)) == .none
            && Policy.action(tracked, Reading(percent: 85, onPower: false, charging: false, adapterPresent: true)) == .none,
                     "the charger coming out while cut gives the adapter back, if the registry kept seeing it while cut")
        suite.expect(Policy.tracksPresence(afterHold: Reading(percent: 80, onPower: false, charging: false, adapterPresent: true))
            && !Policy.tracksPresence(afterHold: Reading(percent: 80, onPower: false, charging: false, adapterPresent: false))
            && !Policy.tracksPresence(afterHold: Reading(percent: 80, onPower: false, charging: false)),
                     "the adapter's presence is trusted only when it survives the cut")

        suite.expect(Policy.holdTookEffect(Reading(percent: 80, onPower: false, charging: false))
            && Policy.holdTookEffect(Reading(percent: 80, onPower: true, charging: false))
            && !Policy.holdTookEffect(Reading(percent: 80, onPower: true, charging: true)),
                     "the cut worked if the Mac runs on battery or stops charging; still charging means it did not")
        suite.expect(Policy.holdChecks == [15, 45],
                     "the cut is checked twice before the limit gives up on this Mac")

        let shown = Policy.displayedPower(onPower: false, charging: false, adapterHeld: true)
        let plain = Policy.displayedPower(onPower: false, charging: false, adapterHeld: false)
        suite.expect(shown.onPower && !shown.charging && !plain.onPower,
                     "while the adapter is held off, the battery panel shows the Mac plugged in, its charge paused")
    }

    private static func chargeToFull(_ suite: TestSuite) {
        var held = State(enabled: true, limit: 80)
        held.adapterHeld = true
        held.chargingToFull = true
        suite.expect(Policy.action(held, Reading(percent: 85, onPower: false, charging: false)) == .releaseAdapter,
                     "charging to 100 % gives the adapter back at once")
        var charging = State(enabled: true, limit: 80)
        charging.chargingToFull = true
        suite.expect(Policy.action(charging, Reading(percent: 90, onPower: true, charging: true)) == .none,
                     "while charging to 100 %, the limit cuts nothing")

        let started = Policy.ChargeToFull.started
        let stillCut = Policy.update(started, Reading(percent: 85, onPower: false, charging: false))
        suite.expect(stillCut.active && !stillCut.sawPower,
                     "the adapter not yet back is not taken for the charger coming out")
        let powered = Policy.update(stillCut, Reading(percent: 86, onPower: true, charging: true))
        suite.expect(powered.active && powered.sawPower, "the charge goes on once the adapter powers the Mac")
        suite.expect(!Policy.update(powered, Reading(percent: 87, onPower: false, charging: false)).active,
                     "the limit resumes when the charger comes out")
        suite.expect(!Policy.update(powered, Reading(percent: 100, onPower: true, charging: false)).active
            && !Policy.update(started, Reading(percent: 100, onPower: false, charging: false)).active,
                     "the limit resumes at 100 %")
        suite.expect(Policy.update(Policy.ChargeToFull(), Reading(percent: 50, onPower: true, charging: true)) == Policy.ChargeToFull(),
                     "no charge to 100 % starts by itself")

        suite.expect(Policy.chargeButton(limitActive: true, percent: 80, pluggedIn: true, chargingToFull: false) == .start
            && Policy.chargeButton(limitActive: true, percent: 90, pluggedIn: true, chargingToFull: true) == .charging,
                     "the panel's button starts the charge, then shows it under way")
        suite.expect(Policy.chargeButton(limitActive: false, percent: 80, pluggedIn: true, chargingToFull: false) == .hidden
            && Policy.chargeButton(limitActive: true, percent: 100, pluggedIn: true, chargingToFull: false) == .hidden
            && Policy.chargeButton(limitActive: true, percent: 80, pluggedIn: false, chargingToFull: false) == .hidden,
                     "no button without the limit, on a full Mac, or unplugged")
    }

    private static func helper(_ suite: TestSuite) {
        suite.expect(Policy.leaseSeconds == 60 && Policy.heartbeatInterval == 20
            && Policy.heartbeatInterval * 2 < Policy.leaseSeconds,
                     "the app renews its hold every 20 s, the helper lets go after 60 s without news")
        suite.expect(Policy.validLease(60) && Policy.validLease(10) && Policy.validLease(300)
            && !Policy.validLease(9) && !Policy.validLease(301) && !Policy.validLease(.infinity) && !Policy.validLease(.nan),
                     "the helper only takes leases from 10 s to 5 min")
        suite.expect(Policy.helperRelease(leaseAge: 61, lease: 60, percent: 80) == .leaseExpired
            && Policy.helperRelease(leaseAge: 5, lease: 60, percent: 19) == .lowBattery
            && Policy.helperRelease(leaseAge: 5, lease: 60, percent: nil) == .lowBattery
            && Policy.helperRelease(leaseAge: 5, lease: 60, percent: 80) == nil,
                     "the helper's watchdog gives the adapter back when the lease runs out or the battery is low or unreadable")
        suite.expect(!Policy.helperMayHold(percent: nil) && !Policy.helperMayHold(percent: 19) && Policy.helperMayHold(percent: 20),
                     "the helper refuses to cut the adapter on a low or unreadable battery")

        suite.expect(Policy.adapterKey == "CHIE" && Policy.adapterBytes(off: true) == [0x08]
            && Policy.adapterBytes(off: false) == [0x00],
                     "the helper writes CHIE, 0x08 to cut the adapter and 0x00 to give it back, nothing else")
        suite.expect(Policy.validAdapterKey(size: 1, type: "hex_") && !Policy.validAdapterKey(size: 4, type: "hex_")
            && !Policy.validAdapterKey(size: 1, type: "flt "),
                     "the key must be one byte wide, as the M4 firmware reports it")
        suite.expect(Policy.adapterIsOff([0x08]) == true && Policy.adapterIsOff([0x00]) == false
            && Policy.adapterIsOff([0x01]) == true && Policy.adapterIsOff(nil) == nil && Policy.adapterIsOff([0, 0]) == nil,
                     "read back, any value but zero means the adapter is cut")

        let status = ForkChargeLimitHelperStatus(supported: true, holding: true, adapterOff: true, failure: nil, lastRelease: .sleep)
        suite.expect(ForkChargeLimitIPC.decode(ForkChargeLimitIPC.encode(status)) == status && status.succeeded,
                     "the helper's status crosses XPC unchanged")
        suite.expect(ForkChargeLimitIPC.decode(Data("garbage".utf8)) == nil
            && ForkChargeLimitIPC.decode(Data(repeating: 0x20, count: 5_000)) == nil,
                     "a malformed or oversized reply is refused")
    }

    private static func identities(_ suite: TestSuite) {
        typealias Identity = ForkChargeLimitIdentity
        suite.expect(Identity.helperID(appBundleID: "agency.example.app.dev") == "agency.example.app.dev.charge-limit"
            && Identity.appBundleID(helperID: "agency.example.app.dev.charge-limit") == "agency.example.app.dev"
            && Identity.plistName(helperID: "a.b.charge-limit") == "a.b.charge-limit.plist",
                     "the helper's identifier is the app's plus .charge-limit, and back")
        suite.expect(Identity.appBundleID(helperID: "agency.example.app.fan-control") == nil
            && Identity.appBundleID(helperID: ".charge-limit") == nil
            && Identity.appBundleID(helperID: "charge-limit") == nil,
                     "an identifier without the suffix, or with nothing before it, names no app")
        suite.expect(Identity.validTeamID("ABCDE12345") && !Identity.validTeamID("abcde12345")
            && !Identity.validTeamID("ABCDE1234") && !Identity.validTeamID("ABCDE12345\""),
                     "a team is ten capitals or digits")
        suite.expect(Identity.validIdentifier("agency.example.app") && !Identity.validIdentifier("app")
            && !Identity.validIdentifier("a..b") && !Identity.validIdentifier("a.b\" or true")
            && !Identity.validIdentifier(""),
                     "an identifier is reverse-DNS: nothing else can reach a requirement's text")
        let requirement = Identity.codeRequirement(identifier: "agency.example.app", teamID: "ABCDE12345") ?? ""
        suite.expect(requirement.hasPrefix("anchor apple generic")
            && requirement.contains("certificate leaf[subject.OU] = \"ABCDE12345\"")
            && requirement.contains("identifier \"agency.example.app\"")
            && requirement.contains("1.2.840.113635.100.6.1.13"),
                     "each side requires a Developer ID Application of the same team, with the other's identifier")
        suite.expect(Identity.codeRequirement(identifier: "agency.example.app", teamID: "bad") == nil
            && Identity.codeRequirement(identifier: "x\" or anchor apple", teamID: "ABCDE12345") == nil,
                     "no requirement from an invalid team or identifier: the two sides then never talk")
        suite.expect(SettingsBackupSupport.exportKeys().isSuperset(of: [DefaultsKey.forkChargeLimitEnabled,
                                                                        DefaultsKey.forkChargeLimitPercent])
            && !SettingsBackupSupport.exportKeys().contains(DefaultsKey.forkChargeLimitHelperVersion),
                     "the limit's settings travel in the backup, the helper's registration stays on this Mac")
    }
}
