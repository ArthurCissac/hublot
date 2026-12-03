// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import Foundation

/// What the app and the charge limit helper share: their identifiers, the
/// code signing requirement each puts on the other, and the four calls.
///
/// No identity is written here. Each side reads its own signature
/// (`ForkCodeSignature`): the helper's identifier is the app's bundle id plus
/// `helperSuffix`, and both must be signed with a Developer ID of the same
/// team. An unsigned or ad hoc build has no team, so the two never talk.
enum ForkChargeLimitIdentity {
    static let helperSuffix = ".charge-limit"

    static func helperID(appBundleID: String) -> String? {
        guard validIdentifier(appBundleID) else { return nil }
        return appBundleID + helperSuffix
    }

    static func appBundleID(helperID: String) -> String? {
        guard validIdentifier(helperID), helperID.hasSuffix(helperSuffix) else { return nil }
        let app = String(helperID.dropLast(helperSuffix.count))
        return validIdentifier(app) ? app : nil
    }

    static func plistName(helperID: String) -> String { helperID + ".plist" }

    /// A Developer ID Application certificate of `teamID`, on code signed
    /// with `identifier`. Both values are checked first: nothing else can
    /// reach the requirement's text.
    static func codeRequirement(identifier: String, teamID: String) -> String? {
        guard validIdentifier(identifier), validTeamID(teamID) else { return nil }
        return "anchor apple generic"
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
            + " and certificate leaf[subject.OU] = \"\(teamID)\""
            + " and identifier \"\(identifier)\""
    }

    static func validTeamID(_ team: String) -> Bool {
        team.count == 10 && team.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
    }

    /// A reverse-DNS identifier: letters, digits, dots and hyphens, no empty part.
    static func validIdentifier(_ identifier: String) -> Bool {
        guard !identifier.isEmpty, identifier.count <= 200 else { return false }
        let parts = identifier.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy {
                ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-"
            }
        }
    }
}

/// The helper's whole surface. Nothing names a key or a value: holding the
/// adapter off writes `CHIE` = 0x08, releasing it writes 0x00, and that is all
/// the helper can write.
@objc protocol ForkChargeLimitXPCProtocol {
    func status(withReply reply: @escaping (Data) -> Void)
    func holdAdapter(leaseSeconds: Double, withReply reply: @escaping (Data) -> Void)
    func renewHold(withReply reply: @escaping (Data) -> Void)
    func releaseAdapter(withReply reply: @escaping (Data) -> Void)
}

struct ForkChargeLimitHelperStatus: Codable, Equatable {
    enum Failure: String, Codable, Equatable {
        /// No `CHIE` key of the expected shape on this Mac.
        case unsupported
        /// The battery is under the safety floor, or unreadable.
        case lowBattery
        /// The SMC refused the write, or read back another value.
        case writeFailed
        /// A lease out of bounds.
        case invalidRequest
        /// A renewal while nothing is held: the helper let go meanwhile.
        case notHolding
    }

    var supported: Bool
    var holding: Bool
    /// `CHIE` as read back, nil when unreadable.
    var adapterOff: Bool?
    var failure: Failure?
    /// Why the helper last gave the adapter back.
    var lastRelease: ForkChargeLimitPolicy.ReleaseReason?

    var succeeded: Bool { failure == nil }
}

enum ForkChargeLimitIPC {
    static func encode(_ status: ForkChargeLimitHelperStatus) -> Data {
        // Every field is plain JSON: the fallback only keeps the reply shape.
        (try? JSONEncoder().encode(status)) ?? Data(#"{"supported":false,"holding":false,"failure":"writeFailed"}"#.utf8)
    }

    static func decode(_ data: Data) -> ForkChargeLimitHelperStatus? {
        guard data.count <= 4_096 else { return nil }
        return try? JSONDecoder().decode(ForkChargeLimitHelperStatus.self, from: data)
    }
}
