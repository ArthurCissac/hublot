// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import SwiftUI

/// The charge limit's rows in the Battery card of the settings: the switch,
/// the limit, and where things stand (helper to allow, adapter cut…).
struct ForkChargeLimitSettingsRows: View {
    typealias Policy = ForkChargeLimitPolicy

    @AppStorage(DefaultsKey.forkChargeLimitEnabled) private var enabled = false
    @AppStorage(DefaultsKey.forkChargeLimitPercent) private var storedLimit = Policy.defaultLimit
    @ObservedObject private var limit = ForkChargeLimit.shared

    var body: some View {
        let text = ForkChargeLimitStrings.current
        VStack(alignment: .leading, spacing: 8) {
            Label(text.title, systemImage: "battery.100percent.bolt").font(.subheadline.weight(.semibold))
            Toggle(text.toggle, isOn: $enabled)
            caption(text.caption)
            if enabled {
                HStack {
                    Text(text.limitLabel).font(.caption).foregroundStyle(.secondary)
                    Slider(value: sliderValue,
                           in: Double(Policy.limitRange.lowerBound)...Double(Policy.limitRange.upperBound),
                           step: Double(Policy.limitStep))
                    Text(text.percent(Policy.clampedLimit(storedLimit)))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
                status(text)
            }
        }
    }

    private var sliderValue: Binding<Double> {
        Binding(get: { Double(Policy.clampedLimit(storedLimit)) },
                set: { storedLimit = Policy.clampedLimit(Int($0.rounded())) })
    }

    @ViewBuilder
    private func status(_ text: ForkChargeLimitStrings) -> some View {
        let current = Policy.clampedLimit(storedLimit)
        switch limit.phase {
        case .off:
            EmptyView()
        case .watching:
            caption(text.statusWatching(current))
        case .holding:
            caption(text.statusHolding(current))
        case .chargingToFull:
            caption(text.statusCharging)
        case .needsApproval:
            HStack(alignment: .firstTextBaseline) {
                caption(text.statusApproval)
                Spacer()
                Button(text.approve) { limit.openApproval() }
            }
        case .unsupported:
            HStack(alignment: .firstTextBaseline) {
                caption(text.statusUnsupported)
                Spacer()
                Button(text.retry) { limit.retry() }
            }
        case .unavailable:
            HStack(alignment: .firstTextBaseline) {
                caption(text.statusUnavailable)
                Spacer()
                Button(text.retry) { limit.retry() }
            }
        case .unsigned:
            caption(text.statusUnsigned)
        }
    }

    private func caption(_ string: String) -> some View {
        Text(string).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// The battery panel's button: "Charge to 100 %" while the limit holds a
/// Mac that is plugged in and not full, then the charge under way (a click
/// goes back to the limit). Hidden without the limit: the Mac already
/// charges to 100 %.
struct ForkChargeToFullButton: View {
    typealias Policy = ForkChargeLimitPolicy

    let mac: ForkBatteryPanelModel.MacBattery
    @ObservedObject private var limit = ForkChargeLimit.shared

    var body: some View {
        let text = ForkChargeLimitStrings.current
        let state = Policy.chargeButton(limitActive: limit.limitActive, percent: mac.percent,
                                        pluggedIn: mac.onPower, chargingToFull: limit.phase == .chargingToFull)
        if state != .hidden {
            VStack(alignment: .trailing, spacing: 4) {
                Button {
                    if state == .charging { limit.backToLimit() } else { limit.chargeToFull() }
                } label: {
                    Label(state == .charging ? text.chargingToFull : text.chargeToFull,
                          systemImage: state == .charging ? "bolt.fill" : "bolt.batteryblock.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(state == .charging ? 0.2 : 0.12)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(state == .charging ? text.chargingToFullHelp : text.chargeToFullHelp)
                if state == .start {
                    Text(limit.phase == .holding ? text.panelHeld(limit.limit) : text.panelLimit(limit.limit))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 6)
        }
    }
}
