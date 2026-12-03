// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import AppKit
import SwiftUI

/// Under the icon's colour choice: what the icon looks like on a light and a
/// dark menu bar and, for chosen colours, a well for each of them.
struct ForkBatteryIconColorsView: View {
    typealias Palette = ForkBatteryIconPalette

    let color: ForkBatteryMenuLogic.IconColor
    let number: Bool
    let large: Bool
    let text: ForkBatteryStrings
    @AppStorage(DefaultsKey.forkBatteryIconPalette) private var palette = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                previewRow(dark: false)
                previewRow(dark: true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityElement()
            .accessibilityLabel(text.iconPreview)
            if color == .custom {
                wells(text.iconParts, Palette.Slot.parts)
                wells(text.iconStates, Palette.Slot.states)
                Button(text.iconReset) { palette = "" }
                    .disabled(palette.isEmpty)
            }
        }
    }

    private func wells(_ title: String, _ slots: [Palette.Slot]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12, alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach(slots, id: \.self) { slot in
                    ColorPicker(text.iconSlotName(slot), selection: binding(slot), supportsOpacity: false)
                }
            }
        }
    }

    private func binding(_ slot: Palette.Slot) -> Binding<Color> {
        Binding {
            let color = Palette.color(slot, in: palette)
            return Color(.sRGB, red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255)
        } set: { picked in
            guard let color = NSColor(picked).usingColorSpace(.sRGB) else { return }
            func component(_ value: CGFloat) -> Int { Int((value * 255).rounded()) }
            let rgb = Palette.RGB(red: component(color.redComponent), green: component(color.greenComponent),
                                  blue: component(color.blueComponent))
            palette = Palette.storing(rgb, for: slot, in: palette)
        }
    }

    /// The usual state, charging, Low Power Mode and a low battery.
    private func previewRow(dark: Bool) -> some View {
        HStack(spacing: 18) {
            ForEach(Array(samples.enumerated()), id: \.offset) { _, sample in
                Image(nsImage: Self.resolved(sample, dark: dark))
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(dark ? Color.white : Color.black)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(dark ? Color(.sRGB, red: 0.16, green: 0.18, blue: 0.24) : Color(.sRGB, red: 0.76, green: 0.87, blue: 0.91))
    }

    private var samples: [NSImage] {
        [(96, false, false), (80, true, false), (45, false, true), (12, false, false)].map { percent, plugged, lowPower in
            ForkBatteryStatusItem.sample(percent: percent, plugged: plugged, lowPower: lowPower, color: color, palette: palette,
                                         number: number, large: large)
        }
    }

    /// Drawn now as that menu bar would; an image macOS tints stays as it is.
    private static func resolved(_ image: NSImage, dark: Bool) -> NSImage {
        guard !image.isTemplate, let appearance = NSAppearance(named: dark ? .vibrantDark : .vibrantLight) else { return image }
        let result = NSImage(size: image.size)
        appearance.performAsCurrentDrawingAppearance {
            result.lockFocus()
            image.draw(in: NSRect(origin: .zero, size: image.size))
            result.unlockFocus()
        }
        return result
    }
}
