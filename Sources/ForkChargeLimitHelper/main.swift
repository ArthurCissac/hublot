// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

// The charge limit's privileged helper: a launchd daemon registered by the app
// through SMAppService, run as root because only root may write to the SMC.
//
// Security posture:
// - One SMC key, `CHIE`, and two values: 0x08 cuts the adapter, 0x00 gives it
//   back (ForkChargeLimitPolicy). No call names a key or a value.
// - Only the app may connect: same Developer ID team as this helper, the
//   app's identifier (ForkChargeLimitIdentity). Unsigned, the helper serves
//   no one.
// - The adapter comes back when the app lets go, quits, crashes or stops
//   renewing its lease, below the safety floor, before the Mac sleeps, when
//   the helper is stopped, and at launch if it finds the adapter cut.
// - No file is written; the log names events, never data.

import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt
import os

private typealias Policy = ForkChargeLimitPolicy
private typealias Status = ForkChargeLimitHelperStatus

private let log = Logger(subsystem: ForkCodeSignature.current()?.identifier ?? "fork.charge-limit",
                         category: "ChargeLimit")

private final class ChargeLimitController {
    private let queue = DispatchQueue(label: "fork.charge-limit.helper")
    private var smc: SMCClient?
    private var key: SMCClient.Key?
    private var holding = false
    private var recovering = false
    private var owner: UUID?
    private var lease = Policy.leaseSeconds
    private var lastRenewal: TimeInterval = 0
    private var lastRelease: Policy.ReleaseReason?
    private var connectionCount = 0
    private var idleGeneration = 0
    private var timer: DispatchSourceTimer?

    init() {
        queue.async { self.recoverAtLaunch() }
    }

    /// Waits for everything queued so far, the launch recovery included.
    func drain() { queue.sync {} }

    // MARK: - Calls

    func connectionOpened() {
        queue.async {
            self.connectionCount += 1
            self.idleGeneration += 1
        }
    }

    func connectionClosed(_ session: UUID) {
        queue.async {
            self.connectionCount = max(0, self.connectionCount - 1)
            if self.holding, self.owner == session { self.release(.appGone) }
            self.scheduleExitIfIdle()
        }
    }

    func status(reply: @escaping (Data) -> Void) {
        queue.async { reply(ForkChargeLimitIPC.encode(self.currentStatus())) }
    }

    func hold(session: UUID, leaseSeconds: Double, reply: @escaping (Data) -> Void) {
        queue.async {
            reply(ForkChargeLimitIPC.encode(self.performHold(session: session, leaseSeconds: leaseSeconds)))
        }
    }

    func renew(session: UUID, reply: @escaping (Data) -> Void) {
        queue.async {
            guard self.holding, self.owner == session else {
                reply(ForkChargeLimitIPC.encode(self.currentStatus(failure: .notHolding)))
                return
            }
            self.lastRenewal = Self.uptime
            reply(ForkChargeLimitIPC.encode(self.currentStatus()))
        }
    }

    /// Any connected app may give the adapter back: it is the safe direction.
    func releaseAdapter(reply: @escaping (Data) -> Void) {
        queue.async {
            let released = self.release(.asked)
            reply(ForkChargeLimitIPC.encode(self.currentStatus(failure: released ? nil : .writeFailed)))
            self.scheduleExitIfIdle()
        }
    }

    /// Called from the system power callback, which waits for it: the adapter
    /// is back before the Mac sleeps, since nothing runs during sleep.
    func willSleep() {
        queue.sync {
            if self.holding || self.recovering { self.release(.sleep) }
        }
    }

    func shutdown(completion: @escaping (Bool) -> Void) {
        queue.async {
            guard self.holding || self.recovering else {
                completion(true)
                return
            }
            completion(self.release(.shutdown))
        }
    }

    // MARK: - Holding and releasing

    private func performHold(session: UUID, leaseSeconds: Double) -> Status {
        guard Policy.validLease(leaseSeconds) else { return currentStatus(failure: .invalidRequest) }
        guard adapterKey() != nil else { return currentStatus(failure: .unsupported) }
        guard Policy.helperMayHold(percent: Self.batteryPercent()) else { return currentStatus(failure: .lowBattery) }
        guard setAdapter(off: true) else {
            release(.recovery)
            return currentStatus(failure: .writeFailed)
        }
        holding = true
        owner = session
        lease = leaseSeconds
        lastRenewal = Self.uptime
        lastRelease = nil
        startWatchdog()
        log.notice("Adapter held off")
        return currentStatus()
    }

    /// Gives the adapter back, and keeps retrying every second until the SMC
    /// takes it.
    @discardableResult
    private func release(_ reason: Policy.ReleaseReason) -> Bool {
        let wasHolding = holding
        holding = false
        owner = nil
        guard adapterKey() != nil else {
            recovering = false
            stopWatchdogIfIdle()
            return true
        }
        if adapterOff() == false {
            recovering = false
            if wasHolding { lastRelease = reason }
            stopWatchdogIfIdle()
            return true
        }
        guard setAdapter(off: false) else {
            recovering = true
            lastRelease = reason
            startWatchdog()
            log.error("Adapter release failed, retrying")
            return false
        }
        recovering = false
        lastRelease = reason
        stopWatchdogIfIdle()
        log.notice("Adapter given back (\(reason.rawValue, privacy: .public))")
        return true
    }

    private func recoverAtLaunch() {
        if adapterKey() != nil, adapterOff() != false {
            release(.recovery)
        }
        scheduleExitIfIdle()
    }

    // MARK: - Watchdog

    private func startWatchdog() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    private func stopWatchdogIfIdle() {
        guard !holding, !recovering else { return }
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        if recovering {
            if release(lastRelease ?? .recovery) { scheduleExitIfIdle() }
            return
        }
        guard holding else {
            stopWatchdogIfIdle()
            return
        }
        if let reason = Policy.helperRelease(leaseAge: max(0, Self.uptime - lastRenewal), lease: lease,
                                             percent: Self.batteryPercent()) {
            release(reason)
            scheduleExitIfIdle()
            return
        }
        // Something else gave the adapter back: nothing is held any more.
        if adapterOff() == false {
            holding = false
            owner = nil
            lastRelease = .reset
            stopWatchdogIfIdle()
            log.notice("Adapter given back by the system")
        }
    }

    private func scheduleExitIfIdle() {
        guard connectionCount == 0, !holding, !recovering else { return }
        idleGeneration += 1
        let generation = idleGeneration
        queue.asyncAfter(deadline: .now() + 1) {
            guard generation == self.idleGeneration, self.connectionCount == 0,
                  !self.holding, !self.recovering else { return }
            exit(EXIT_SUCCESS)
        }
    }

    // MARK: - The SMC key

    /// `CHIE`, found once and checked to be one byte wide.
    private func adapterKey() -> SMCClient.Key? {
        if let key { return key }
        if smc == nil { smc = SMCClient() }
        guard let smc, let found = smc.key(named: Policy.adapterKey),
              Policy.validAdapterKey(size: found.dataSize, type: found.dataType) else { return nil }
        key = found
        return found
    }

    private func adapterOff() -> Bool? {
        guard let smc, let key = adapterKey() else { return nil }
        return Policy.adapterIsOff(smc.readBytes(key))
    }

    /// Writes one of the two values, then reads it back.
    private func setAdapter(off: Bool) -> Bool {
        guard let smc, let key = adapterKey() else { return false }
        for _ in 0..<5 {
            if (try? smc.writeBytes(Policy.adapterBytes(off: off), to: key)) != nil, adapterOff() == off {
                return true
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    private func currentStatus(failure: Status.Failure? = nil) -> Status {
        let supported = adapterKey() != nil
        return Status(supported: supported, holding: holding, adapterOff: supported ? adapterOff() : nil,
                      failure: failure ?? (supported ? nil : .unsupported), lastRelease: lastRelease)
    }

    // MARK: - Readings

    private static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// The internal battery's level, read from the registry: no session or
    /// user service needed. Nil when unreadable, which counts as too low.
    static func batteryPercent() -> Int? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        func number(_ name: String) -> Int? {
            IORegistryEntryCreateCFProperty(service, name as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Int
        }
        guard let current = number("CurrentCapacity"), let maximum = number("MaxCapacity"), maximum > 0 else { return nil }
        return Int((Double(current) / Double(maximum) * 100).rounded())
    }
}

private final class ChargeLimitSession: NSObject, ForkChargeLimitXPCProtocol {
    let id = UUID()
    private let controller: ChargeLimitController

    init(controller: ChargeLimitController) {
        self.controller = controller
    }

    func status(withReply reply: @escaping (Data) -> Void) {
        controller.status(reply: reply)
    }

    func holdAdapter(leaseSeconds: Double, withReply reply: @escaping (Data) -> Void) {
        controller.hold(session: id, leaseSeconds: leaseSeconds, reply: reply)
    }

    func renewHold(withReply reply: @escaping (Data) -> Void) {
        controller.renew(session: id, reply: reply)
    }

    func releaseAdapter(withReply reply: @escaping (Data) -> Void) {
        controller.releaseAdapter(reply: reply)
    }
}

private final class ChargeLimitListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let controller: ChargeLimitController

    init(controller: ChargeLimitController) {
        self.controller = controller
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let session = ChargeLimitSession(controller: controller)
        connection.exportedInterface = NSXPCInterface(with: ForkChargeLimitXPCProtocol.self)
        connection.exportedObject = session
        connection.invalidationHandler = { [weak controller] in
            controller?.connectionClosed(session.id)
        }
        controller.connectionOpened()
        connection.activate()
        return true
    }
}

private func runSelfTest() -> Bool {
    guard Policy.adapterKey == "CHIE",
          Policy.adapterBytes(off: true) == [0x08], Policy.adapterBytes(off: false) == [0x00],
          Policy.adapterIsOff([0x08]) == true, Policy.adapterIsOff([0x00]) == false,
          !Policy.helperMayHold(percent: nil), !Policy.helperMayHold(percent: Policy.safetyFloor - 1),
          Policy.helperRelease(leaseAge: Policy.leaseSeconds + 1, lease: Policy.leaseSeconds, percent: 80) == .leaseExpired,
          ForkChargeLimitIdentity.appBundleID(helperID: "org.example.app" + ForkChargeLimitIdentity.helperSuffix)
            == "org.example.app",
          let requirement = ForkChargeLimitIdentity.codeRequirement(identifier: "org.example.app", teamID: "ABCDE12345"),
          ForkCodeSignature.compiles(requirement) else { return false }
    print("charge-limit-helper: ok")
    return true
}

if CommandLine.arguments.contains("--selftest") {
    exit(runSelfTest() ? EXIT_SUCCESS : EXIT_FAILURE)
}

guard geteuid() == 0 else {
    log.error("The helper must run as root")
    exit(EXIT_FAILURE)
}

// Created first: it gives back an adapter left cut, whatever comes next.
private let controller = ChargeLimitController()

guard let identity = ForkCodeSignature.current(),
      let appID = ForkChargeLimitIdentity.appBundleID(helperID: identity.identifier),
      let appRequirement = ForkChargeLimitIdentity.codeRequirement(identifier: appID, teamID: identity.teamID) else {
    log.error("The helper is not signed with a Developer ID: refusing every connection")
    controller.drain()
    exit(EXIT_FAILURE)
}

private let delegate = ChargeLimitListenerDelegate(controller: controller)
private let listener = NSXPCListener(machServiceName: identity.identifier)
listener.setConnectionCodeSigningRequirement(appRequirement)
listener.delegate = delegate
listener.activate()

// System sleep: IOKit's message numbers (iokit_common_msg), which Swift does
// not import.
private let messageCanSystemSleep: UInt32 = 0xE000_0270
private let messageSystemWillSleep: UInt32 = 0xE000_0280
private var rootPort: io_connect_t = 0
private var powerNotifier: io_object_t = 0
private var powerPort: IONotificationPortRef?
rootPort = IORegisterForSystemPower(nil, &powerPort, { _, _, messageType, messageArgument in
    switch messageType {
    case messageCanSystemSleep:
        IOAllowPowerChange(rootPort, Int(bitPattern: messageArgument))
    case messageSystemWillSleep:
        controller.willSleep()
        IOAllowPowerChange(rootPort, Int(bitPattern: messageArgument))
    default:
        break
    }
}, &powerNotifier)
if rootPort != 0, let powerPort {
    CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(powerPort).takeUnretainedValue(),
                       .commonModes)
} else {
    log.error("No system power notifications: the adapter may stay cut during sleep")
}

signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
private let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termination.setEventHandler {
    controller.shutdown { released in
        if released { exit(EXIT_SUCCESS) }
    }
}
termination.resume()
private let interruption = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
interruption.setEventHandler {
    controller.shutdown { released in
        if released { exit(EXIT_SUCCESS) }
    }
}
interruption.resume()

RunLoop.main.run()
