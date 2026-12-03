// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import AppKit
import SwiftUI

/// The island's drop zones on the Mac (ForkDropZones): which zones a drag
/// gets, which one the pointer is over, and AirDrop when the files land
/// there. Upstream's file drop asks the four handlers it calls; between drags
/// this holds nothing and runs nothing.
final class ForkAirDropDrop: ObservableObject {
    static let shared = ForkAirDropDrop()

    @Published private(set) var zones: [ForkDropZones.Zone] = []
    @Published private(set) var targeted: ForkDropZones.Zone = .files
    /// What the media zone would do: images, or one video.
    @Published private(set) var mediaIsVideo = false

    private var airDropOn: Bool {
        UserDefaults.standard.bool(forKey: DefaultsKey.forkNotchAirDropZone)
            && NSSharingService(named: .sendViaAirDrop) != nil
    }

    func start() {
        ForkDropZones.beginHandler = { [weak self] pasteboard, media in self?.begin(pasteboard, media: media) ?? false }
        ForkDropZones.updateHandler = { [weak self] point, size, content, top in
            self?.update(at: point, size: size, content: content, top: top)
        }
        ForkDropZones.dropHandler = { [weak self] pasteboard in self?.drop(pasteboard) ?? false }
        ForkDropZones.endHandler = { [weak self] in self?.end() }
    }

    private func begin(_ pasteboard: NSPasteboard, media: Bool) -> Bool {
        let urls = ShelfService.shared.fileURLs(from: pasteboard)
        let hasMedia = media && AppFeature.mediaTools.isAvailable
        zones = ForkDropZones.zones(hasFiles: !urls.isEmpty, hasMedia: hasMedia, airDrop: airDropOn)
        mediaIsVideo = hasMedia && NotchFileToolsSupport.optimizationTool(for: urls) == .videoCompressor
        targeted = .files
        return zones.count > 1
    }

    private func update(at point: CGPoint, size: CGSize, content: CGSize, top: CGFloat) -> (media: Bool, accepts: Bool)? {
        guard zones.count > 1 else { return nil }
        let frames = ForkDropZones.frames(count: zones.count, size: size, content: content, top: top,
                                          spacing: NotchFileToolsSupport.dropSpacing)
        let zone = ForkDropZones.zone(at: point, zones: zones, frames: frames)
        if targeted != zone { targeted = zone }
        return (zone == .optimize, zone != .optimize || NotchFileToolsService.shared.canAcceptMediaDrop)
    }

    /// AirDrop opens macOS's own window to pick the device: AirDrop never
    /// sends without the person choosing who receives.
    private func drop(_ pasteboard: NSPasteboard) -> Bool {
        guard targeted == .airDrop, zones.contains(.airDrop) else { return false }
        let urls = ShelfService.shared.fileURLs(from: pasteboard)
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: urls) else { return false }
        // After the drag session has ended, so its window can take the front.
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            service.perform(withItems: urls)
        }
        return true
    }

    private func end() {
        if !zones.isEmpty { zones = [] }
        if targeted != .files { targeted = .files }
        mediaIsVideo = false
    }
}

/// The zones drawn while a file is dragged over the Files page, in place of
/// upstream's two plain cards: one card per zone, the one under the pointer
/// lifted and tinted.
struct ForkDropZonesView: View {
    @ObservedObject private var drop = ForkAirDropDrop.shared
    @ObservedObject private var l10n = L10n.shared
    /// Whether the media tools can take a drop now (not already working).
    let mediaAvailable: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let zones = drop.zones.isEmpty ? [.files] : drop.zones
        HStack(spacing: NotchFileToolsSupport.dropSpacing) {
            ForEach(zones, id: \.self) { zone in
                card(zone, selected: drop.targeted == zone || zones.count == 1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85), value: drop.targeted)
    }

    private func card(_ zone: ForkDropZones.Zone, selected: Bool) -> some View {
        let text = ForkDropZoneStrings.current
        let available = zone != .optimize || mediaAvailable
        let tint = Self.tint(zone)
        let caption: String = {
            switch zone {
            case .files: return text.filesCaption
            case .airDrop: return text.airDropCaption
            case .optimize: return available ? (drop.mediaIsVideo ? text.videoCaption : text.imagesCaption) : l10n.s.mediaRunning
            }
        }()
        return VStack(spacing: 10) {
            ZStack {
                Circle().fill(tint.opacity(selected ? 0.32 : 0.14))
                Image(systemName: Self.symbol(zone))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(selected ? Color.white : tint)
            }
            .frame(width: 54, height: 54)
            VStack(spacing: 3) {
                Text(title(zone)).font(.system(size: 14, weight: .semibold)).multilineTextAlignment(.center)
                Text(caption)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(selected ? AnyShapeStyle(tint.opacity(0.16).gradient) : AnyShapeStyle(Color.white.opacity(0.04)))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(selected ? tint.opacity(0.85) : Color.white.opacity(0.14), lineWidth: selected ? 1.5 : 0.75)
        }
        .scaleEffect(selected && !reduceMotion ? 1.02 : 1)
        .opacity(available ? 1 : 0.45)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func title(_ zone: ForkDropZones.Zone) -> String {
        switch zone {
        case .files: return FeatureStrings.notch(l10n.language).files
        case .airDrop: return ForkDropZoneStrings.current.airDrop
        case .optimize: return FeatureStrings.notchFiles(l10n.language).optimizeMedia
        }
    }

    private static func symbol(_ zone: ForkDropZones.Zone) -> String {
        switch zone {
        case .files: return "tray.and.arrow.down.fill"
        case .airDrop: return "dot.radiowaves.up.forward"
        case .optimize: return "wand.and.stars"
        }
    }

    private static func tint(_ zone: ForkDropZones.Zone) -> Color {
        switch zone {
        case .files: return Color(nsColor: .systemGray)
        case .airDrop: return Color(nsColor: .systemBlue)
        case .optimize: return Color(nsColor: .systemPurple)
        }
    }
}

/// The AirDrop zone's switch, under the drag-to-reveal one in the island's
/// Files settings.
struct ForkAirDropSettingsRow: View {
    @AppStorage(DefaultsKey.forkNotchAirDropZone) private var enabled = true

    var body: some View {
        let text = ForkDropZoneStrings.current
        ForkOptionRow(symbol: "dot.radiowaves.up.forward", title: text.settingsToggle, caption: text.settingsCaption) {
            Toggle(text.settingsToggle, isOn: $enabled).labelsHidden().toggleStyle(.switch)
        }
    }
}
