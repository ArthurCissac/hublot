// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import AppKit

/// The island's drop zones: shelf, AirDrop, media tools (ForkDropZones).
enum ForkDropZonesTests {
    typealias Zones = ForkDropZones

    static func run(_ suite: TestSuite) {
        suite.expect(Zones.zones(hasFiles: true, hasMedia: false, airDrop: true) == [.files, .airDrop]
            && Zones.zones(hasFiles: true, hasMedia: true, airDrop: true) == [.files, .airDrop, .optimize],
               "a document gets Files and AirDrop; images or a video get the media tools as well, last")
        suite.expect(Zones.zones(hasFiles: true, hasMedia: true, airDrop: false) == [.files, .optimize]
            && Zones.zones(hasFiles: true, hasMedia: false, airDrop: false) == [.files]
            && Zones.zones(hasFiles: false, hasMedia: false, airDrop: true) == [.files],
               "with AirDrop off it is upstream's choice; text or a link without files only goes to the shelf")

        let size = CGSize(width: 520, height: 300), content = CGSize(width: 480, height: 240)
        let three = Zones.frames(count: 3, size: size, content: content, top: 40, spacing: 12)
        suite.expect(three.count == 3 && three[0].minX == 20 && abs(three[2].maxX - 500) < 1e-9
            && abs(three[0].width - 152) < 1e-9 && three[1].minX == three[0].maxX + 12 && three.allSatisfy { $0.minY == 40 && $0.height == 240 },
               "three equal columns fill the content, 12 points apart")
        let two = Zones.frames(count: 2, size: size, content: content, top: 40, spacing: 12)
        suite.expect(two[1].minX == size.width / 2 + 6 && abs(two[1].width - 234) < 1e-9,
               "two columns fall where upstream's media zone was")
        let zones: [Zones.Zone] = [.files, .airDrop, .optimize]
        suite.expect(Zones.zone(at: CGPoint(x: 60, y: 100), zones: zones, frames: three) == .files
            && Zones.zone(at: CGPoint(x: 260, y: 100), zones: zones, frames: three) == .airDrop
            && Zones.zone(at: CGPoint(x: 450, y: 100), zones: zones, frames: three) == .optimize,
               "the column under the pointer is the zone")
        suite.expect(Zones.zone(at: CGPoint(x: three[0].maxX + 3, y: 100), zones: zones, frames: three) == .files
            && Zones.zone(at: CGPoint(x: three[1].maxX + 9, y: 100), zones: zones, frames: three) == .optimize
            && Zones.zone(at: CGPoint(x: 260, y: 10), zones: zones, frames: three) == .files
            && Zones.zone(at: CGPoint(x: 260, y: 100), zones: zones, frames: []) == .files,
               "a gap goes to the nearer column; off the page, or with no columns, it is the shelf")

        let saved = (Zones.beginHandler, Zones.updateHandler, Zones.dropHandler, Zones.endHandler)
        defer { (Zones.beginHandler, Zones.updateHandler, Zones.dropHandler, Zones.endHandler) = saved }
        (Zones.beginHandler, Zones.updateHandler, Zones.dropHandler, Zones.endHandler) = (nil, nil, nil, nil)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ForkDropZonesTests"))
        suite.expect(!Zones.isActive && !Zones.begin(pasteboard, media: true) && !Zones.drop(pasteboard)
            && Zones.update(at: .zero, size: size, content: content, top: 0) == nil,
               "before the fork starts, upstream's drop stays its own")
        Zones.beginHandler = { _, media in !media }
        Zones.dropHandler = { _ in true }
        suite.expect(Zones.isActive && Zones.begin(pasteboard, media: false) && Zones.drop(pasteboard),
               "once started, the fork answers for the drag and its drop")
        pasteboard.releaseGlobally()
        suite.expect(Defaults.registeredDefaults[DefaultsKey.forkNotchAirDropZone] as? Bool == true,
               "the AirDrop zone is on by default")
    }
}
