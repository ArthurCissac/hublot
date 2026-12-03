// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import Foundation
import Security

/// The running code's own signature: its identifier and its Apple team.
/// Compiled into the app and into the charge limit helper, which each derive
/// the requirement they put on the other from it (`ForkChargeLimitIdentity`).
enum ForkCodeSignature {
    struct Identity: Equatable {
        let identifier: String
        let teamID: String
    }

    /// Nil for unsigned or ad hoc code, which has no team: the charge limit
    /// then stays off rather than trusting anyone.
    static func current() -> Identity? {
        var dynamicCode: SecCode?
        guard SecCodeCopySelf([], &dynamicCode) == errSecSuccess, let code = dynamicCode else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let selfCode = staticCode else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(selfCode, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &information) == errSecSuccess,
              let info = information as? [String: Any],
              let identifier = info[kSecCodeInfoIdentifier as String] as? String,
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String,
              ForkChargeLimitIdentity.validIdentifier(identifier),
              ForkChargeLimitIdentity.validTeamID(team) else { return nil }
        return Identity(identifier: identifier, teamID: team)
    }

    /// A requirement text the system accepts.
    static func compiles(_ requirement: String) -> Bool {
        var compiled: SecRequirement?
        return SecRequirementCreateWithString(requirement as CFString, [], &compiled) == errSecSuccess && compiled != nil
    }
}
