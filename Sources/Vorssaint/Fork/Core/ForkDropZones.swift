// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import AppKit

/// The places a file dragged onto the island can go: the shelf, AirDrop, and
/// for images or one video, the media tools. Upstream asks between the shelf
/// and the media tools only, and only for media; the fork adds AirDrop for any
/// file, so a document gets a choice too. Pure choices and geometry; the drag
/// itself and the sending live in ForkAirDropDrop.
enum ForkDropZones {
    enum Zone: String, Equatable, CaseIterable {
        case files, airDrop, optimize
    }

    /// The zones for a drag, left to right. Files always; AirDrop when the
    /// drag holds files and the zone is on; the media tools when the drag is
    /// media they take. A single zone asks nothing.
    static func zones(hasFiles: Bool, hasMedia: Bool, airDrop: Bool) -> [Zone] {
        var zones: [Zone] = [.files]
        if hasFiles && airDrop { zones.append(.airDrop) }
        if hasMedia { zones.append(.optimize) }
        return zones
    }

    /// Side by side across the page's content, `spacing` apart, as upstream
    /// splits its two zones (same coordinates as its media drop area).
    static func frames(count: Int, size: CGSize, content: CGSize, top: CGFloat, spacing: CGFloat) -> [CGRect] {
        guard count > 0 else { return [] }
        let width = max(0, (content.width - spacing * CGFloat(count - 1)) / CGFloat(count))
        let left = size.width / 2 - content.width / 2
        return (0..<count).map { index in
            CGRect(x: left + CGFloat(index) * (width + spacing), y: top, width: width, height: content.height)
        }
    }

    /// The zone under the pointer: the one whose column holds it, the gaps
    /// going to the nearer side, and anything off the page to the shelf.
    static func zone(at point: CGPoint, zones: [Zone], frames: [CGRect]) -> Zone {
        guard zones.count == frames.count, !zones.isEmpty else { return .files }
        if let index = frames.firstIndex(where: { $0.contains(point) }) { return zones[index] }
        guard let first = frames.first, let last = frames.last,
              point.y >= first.minY, point.y <= first.maxY, point.x >= first.minX, point.x <= last.maxX
        else { return .files }
        let nearest = frames.indices.min { abs(frames[$0].midX - point.x) < abs(frames[$1].midX - point.x) } ?? 0
        return zones[nearest]
    }

    // MARK: - Upstream's way in

    /// Set by ForkAirDropDrop when it starts; nil in the tests, so upstream's
    /// drop stays exactly its own. A drag begins: whether the island asks
    /// where it goes (the pasteboard, whether upstream found media in it).
    static var beginHandler: ((NSPasteboard, Bool) -> Bool)?
    /// The pointer moved: whether it is over the media zone, and whether the
    /// zone it is over takes the drop. Nil leaves upstream's geometry.
    static var updateHandler: ((CGPoint, CGSize, CGSize, CGFloat) -> (media: Bool, accepts: Bool)?)?
    /// The drop: true when the fork took it (AirDrop).
    static var dropHandler: ((NSPasteboard) -> Bool)?
    static var endHandler: (() -> Void)?

    static func begin(_ pasteboard: NSPasteboard, media: Bool) -> Bool { beginHandler?(pasteboard, media) ?? false }
    static func update(at point: CGPoint, size: CGSize, content: CGSize, top: CGFloat) -> (media: Bool, accepts: Bool)? {
        updateHandler?(point, size, content, top) ?? nil
    }
    static func drop(_ pasteboard: NSPasteboard) -> Bool { dropHandler?(pasteboard) ?? false }
    static func end() { endHandler?() }
    /// Whether the fork's zones replace upstream's two (and drawing).
    static var isActive: Bool { beginHandler != nil }
}
