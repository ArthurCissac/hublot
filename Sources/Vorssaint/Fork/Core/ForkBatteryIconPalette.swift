// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import Foundation

/// The battery icon's own colours, chosen one by one in the settings. Kept as
/// one JSON text of `#RRGGBB` values, holding only what differs from the
/// defaults, which are the colours of Arthur's reference of 03/12/2026. Pure.
enum ForkBatteryIconPalette {
    /// What can be coloured: the parts of the icon, then the battery's filling
    /// in each state.
    enum Slot: String, CaseIterable, Equatable {
        case outline, number, devices
        case normal, charging, lowPower, low

        static let parts: [Slot] = [.outline, .number, .devices]
        static let states: [Slot] = [.normal, .charging, .lowPower, .low]
    }

    /// An opaque sRGB colour, each component from 0 to 255.
    struct RGB: Equatable {
        let red: Int, green: Int, blue: Int

        init(red: Int, green: Int, blue: Int) {
            func clamp(_ value: Int) -> Int { min(max(value, 0), 255) }
            self.red = clamp(red)
            self.green = clamp(green)
            self.blue = clamp(blue)
        }

        /// `#RRGGBB` only: anything else stored is not a colour.
        init?(hex: String) {
            let digits = hex.dropFirst()
            guard hex.hasPrefix("#"), digits.count == 6, digits.allSatisfy(\.isHexDigit),
                  digits.allSatisfy(\.isASCII), let value = Int(digits, radix: 16) else { return nil }
            self.init(red: value >> 16, green: (value >> 8) & 0xFF, blue: value & 0xFF)
        }

        var hex: String {
            "#" + [red, green, blue].map { component in
                let digits = String(component, radix: 16, uppercase: true)
                return digits.count == 1 ? "0" + digits : digits
            }.joined()
        }

        /// Light enough to need a dark edge to be read (perceived brightness).
        var isLight: Bool { 299 * red + 587 * green + 114 * blue >= 128_000 }
    }

    static func defaultColor(_ slot: Slot) -> RGB {
        switch slot {
        case .outline: return RGB(red: 0xDB, green: 0xDB, blue: 0xDD)
        case .number, .devices: return RGB(red: 0xF1, green: 0xF1, blue: 0xF2)
        case .normal: return RGB(red: 0x71, green: 0x95, blue: 0x7A)
        case .charging: return RGB(red: 0x30, green: 0xD1, blue: 0x58)
        case .lowPower: return RGB(red: 0xFF, green: 0x9F, blue: 0x0A)
        case .low: return RGB(red: 0xFF, green: 0x45, blue: 0x3A)
        }
    }

    /// The filling's slot for a state of the battery.
    static func slot(for tint: ForkBatteryMenuLogic.IconTint) -> Slot {
        switch tint {
        case .normal: return .normal
        case .green: return .charging
        case .orange: return .lowPower
        case .red: return .low
        }
    }

    private static func chosen(_ stored: String) -> [Slot: RGB] {
        guard let values = try? JSONDecoder().decode([String: String].self, from: Data(stored.utf8)) else { return [:] }
        var colors: [Slot: RGB] = [:]
        for (key, hex) in values {
            if let slot = Slot(rawValue: key), let color = RGB(hex: hex) { colors[slot] = color }
        }
        return colors
    }

    static func color(_ slot: Slot, in stored: String) -> RGB {
        chosen(stored)[slot] ?? defaultColor(slot)
    }

    /// The stored text once a slot has a colour; a default is not kept.
    static func storing(_ color: RGB, for slot: Slot, in stored: String) -> String {
        var colors = chosen(stored)
        colors[slot] = color == defaultColor(slot) ? nil : color
        guard !colors.isEmpty else { return "" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let values = Dictionary(uniqueKeysWithValues: colors.map { ($0.key.rawValue, $0.value.hex) })
        return (try? encoder.encode(values)).flatMap { String(data: $0, encoding: .utf8) } ?? stored
    }
}
