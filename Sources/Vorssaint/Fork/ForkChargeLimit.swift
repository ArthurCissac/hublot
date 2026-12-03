// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Arthur Cissac

import AppKit
import IOKit.ps
import ServiceManagement
import os

/// Hublot's charge limit, on the app's side: registers the helper daemon,
/// follows the battery, asks the helper to cut the adapter above the limit
/// and to give it back below, renews the hold while it lasts, and lets the
/// charge through to 100 % on demand. The rules are `ForkChargeLimitPolicy`.
///
/// Available with the battery monitor (`AppFeature.monitorPower`) on a Mac
/// with a battery; nothing runs and the daemon is unregistered while the
/// setting is off. The adapter comes back when the app quits, before sleep,
/// when the setting goes off, and from the helper's own watchdog.
final class ForkChargeLimit: ObservableObject {
    static let shared = ForkChargeLimit()
    typealias Policy = ForkChargeLimitPolicy

    enum Phase: Equatable {
        case off
        /// Built without a Developer ID: the helper would trust no one.
        case unsigned
        /// macOS asks once to allow the helper in System Settings.
        case needsApproval
        case unavailable
        /// The adapter could not be cut on this Mac.
        case unsupported
        case watching
        case holding
        case chargingToFull
    }

    @Published private(set) var phase: Phase = .off

    /// The limit drives the adapter: the panel's button can lift it.
    var limitActive: Bool { [.watching, .holding, .chargingToFull].contains(phase) }
    var limit: Int { Policy.clampedLimit(defaults.integer(forKey: DefaultsKey.forkChargeLimitPercent)) }

    private let defaults = UserDefaults.standard
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Hublot", category: "ChargeLimit")
    private lazy var identity = ForkCodeSignature.current()
    private var helperID: String? { identity.flatMap { ForkChargeLimitIdentity.helperID(appBundleID: $0.identifier) } }
    private var appService: SMAppService? {
        helperID.map { SMAppService.daemon(plistName: ForkChargeLimitIdentity.plistName(helperID: $0)) }
    }

    private var started = false
    private var running = false
    private var state = Policy.State(enabled: false, limit: Policy.defaultLimit)
    private var charge = Policy.ChargeToFull()
    private var unsupported = false
    private var approvalNeeded = false
    /// The helper answered its last call.
    private var reachable = false
    private var busy = false
    private var evaluateAfterReply = false
    private var connection: NSXPCConnection?
    private var powerSource: CFRunLoopSource?
    private var pollTimer: Timer?
    private var heartbeatTimer: Timer?
    private var holdChecks: [DispatchWorkItem] = []
    private var registrationAttempted: String?
    private var observers: [NSObjectProtocol] = []

    // MARK: - What the battery panel sees

    private static let maskLock = NSLock()
    private static var maskHeld = false
    private static var maskUntil = Date.distantPast

    /// While Hublot holds the adapter off, and a few seconds after it gives
    /// it back, the rest of Hublot sees a Mac plugged in with its charge
    /// paused (`ForkBatteryPanelModel.readMac`).
    static var masksAdapter: Bool {
        maskLock.lock()
        defer { maskLock.unlock() }
        return maskHeld || Date() < maskUntil
    }

    private static func setMask(held: Bool, grace: TimeInterval) {
        maskLock.lock()
        maskHeld = held
        if !held { maskUntil = Date().addingTimeInterval(grace) }
        maskLock.unlock()
    }

    // MARK: - Life cycle

    func start() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: defaults,
                                            queue: .main) { [weak self] _ in self?.sync() })
        observers.append(center.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                            queue: .main) { [weak self] _ in self?.releaseBeforeQuitting() })
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                            queue: .main) { [weak self] _ in self?.refreshAccess() })
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil,
                                               queue: .main) { [weak self] _ in self?.willSleep() })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.evaluate() }
        })
        sync()
    }

    private var wanted: Bool {
        defaults.bool(forKey: DefaultsKey.forkChargeLimitEnabled)
            && AppFeature.monitorPower.isAvailable && PowerSampler.hasInternalBattery
    }

    /// Runs on every preferences change: acts only on the two that matter.
    private func sync() {
        if wanted {
            if !running {
                running = true
                unsupported = false
                state.enabled = true
                state.limit = limit
                startWatching()
                refreshAccess()
            } else if state.limit != limit {
                state.limit = limit
                evaluate()
            }
        } else if running {
            running = false
            state.enabled = false
            charge = Policy.ChargeToFull()
            stopWatching()
            releaseThenUnregister()
            updatePhase()
        }
    }

    private func startWatching() {
        if powerSource == nil {
            let context = Unmanaged.passUnretained(self).toOpaque()
            if let source = IOPSNotificationCreateRunLoopSource({ context in
                guard let context else { return }
                Unmanaged<ForkChargeLimit>.fromOpaque(context).takeUnretainedValue().evaluate()
            }, context)?.takeRetainedValue() {
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
                powerSource = source
            }
        }
        schedulePoll()
    }

    private func stopWatching() {
        if let powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .defaultMode) }
        powerSource = nil
        pollTimer?.invalidate()
        pollTimer = nil
    }

    /// A slow poll beside the power notifications; quicker while waiting for
    /// the user to allow the helper.
    private func schedulePoll() {
        pollTimer?.invalidate()
        let interval: TimeInterval = phase == .needsApproval ? 5 : 60
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.phase == .needsApproval || self.phase == .unavailable { self.refreshAccess() } else { self.evaluate() }
        }
    }

    // MARK: - The panel's button

    func chargeToFull() {
        guard limitActive else { return }
        charge = .started
        log.notice("Charging to 100 %")
        evaluate()
    }

    func backToLimit() {
        charge = Policy.ChargeToFull()
        evaluate()
    }

    /// The settings row's retry after the hold had no effect.
    func retry() {
        unsupported = false
        refreshAccess()
    }

    /// Opens the Login Items pane, where macOS lets the helper run.
    func openApproval() {
        SMAppService.openSystemSettingsLoginItems()
    }

    // MARK: - Registration

    func refreshAccess() {
        guard running else { return }
        guard identity != nil, let service = appService else {
            updatePhase()
            return
        }
        let status = service.status
        approvalNeeded = status == .requiresApproval
        switch status {
        case .enabled:
            guard !replaceRegistrationIfNeeded(service) else { return }
            requestStatus()
        case .requiresApproval:
            updatePhase()
        case .notRegistered, .notFound:
            register(service)
        @unknown default:
            updatePhase()
        }
    }

    private static var bundledVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "ForkChargeLimitHelperVersion") as? String ?? ""
    }

    private func register(_ service: SMAppService) {
        do {
            try service.register()
            defaults.set(Self.bundledVersion, forKey: DefaultsKey.forkChargeLimitHelperVersion)
        } catch {
            log.error("Helper registration failed")
        }
        let status = service.status
        approvalNeeded = status == .requiresApproval
        if status == .enabled { requestStatus() } else { updatePhase() }
    }

    /// Apple requires a changed embedded daemon to be unregistered before it
    /// is registered again: once per new build of the helper.
    private func replaceRegistrationIfNeeded(_ service: SMAppService) -> Bool {
        let installed = defaults.string(forKey: DefaultsKey.forkChargeLimitHelperVersion) ?? ""
        let current = Self.bundledVersion
        // Allowed after a registration that waited for approval: this build's helper.
        if installed.isEmpty {
            defaults.set(current, forKey: DefaultsKey.forkChargeLimitHelperVersion)
            return false
        }
        guard installed != current, registrationAttempted != current else { return false }
        registrationAttempted = current
        dropConnection()
        service.unregister { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.register(service)
            }
        }
        return true
    }

    private func releaseThenUnregister() {
        let finish: () -> Void = { [weak self] in
            guard let self, !self.running, let service = self.appService, service.status != .notRegistered else { return }
            self.dropConnection()
            service.unregister { _ in }
            self.defaults.removeObject(forKey: DefaultsKey.forkChargeLimitHelperVersion)
        }
        guard state.adapterHeld || connection != nil else { return finish() }
        release { _ in finish() }
    }

    // MARK: - Deciding

    private func evaluate() {
        updatePhase()
        guard running, identity != nil, !approvalNeeded, reachable || state.adapterHeld else { return }
        guard !busy else {
            evaluateAfterReply = true
            return
        }
        guard !unsupported, let reading = Self.reading() else { return updatePhase() }
        charge = Policy.update(charge, reading)
        state.chargingToFull = charge.active
        state.limit = limit
        switch Policy.action(state, reading) {
        case .holdAdapter: hold()
        case .releaseAdapter: release(unplugged: state.presenceTracked && reading.adapterPresent == false)
        case .none: break
        }
        updatePhase()
    }

    private func updatePhase() {
        let next: Phase
        if !running {
            next = .off
        } else if identity == nil {
            next = .unsigned
        } else if approvalNeeded {
            next = .needsApproval
        } else if unsupported {
            next = .unsupported
        } else if !reachable && !state.adapterHeld {
            next = .unavailable
        } else if charge.active {
            next = .chargingToFull
        } else {
            next = state.adapterHeld ? .holding : .watching
        }
        if next != phase {
            let wasApproval = phase == .needsApproval
            phase = next
            if running, wasApproval != (next == .needsApproval) { schedulePoll() }
        }
    }

    // MARK: - Talking to the helper

    private func requestStatus() {
        send({ $0.status(withReply: $1) }) { [weak self] status in
            guard let self else { return }
            if let status, !status.supported { self.unsupported = true }
            self.evaluate()
        }
    }

    private func hold() {
        busy = true
        Self.setMask(held: true, grace: 0)
        send({ $0.holdAdapter(leaseSeconds: Policy.leaseSeconds, withReply: $1) }) { [weak self] status in
            guard let self else { return }
            self.busy = false
            if let status, status.succeeded, status.holding {
                self.state.adapterHeld = true
                self.state.presenceTracked = false
                self.startHeartbeat()
                self.scheduleHoldChecks()
                self.log.notice("Adapter held off at the limit")
            } else {
                Self.setMask(held: false, grace: 6)
                if status?.failure == .unsupported || status?.failure == .writeFailed { self.unsupported = true }
            }
            self.afterReply()
        }
    }

    private func release(unplugged: Bool = false, completion: ((Bool) -> Void)? = nil) {
        busy = true
        stopHeartbeat()
        holdChecks.forEach { $0.cancel() }
        holdChecks = []
        send({ $0.releaseAdapter(withReply: $1) }) { [weak self] status in
            guard let self else { return }
            self.busy = false
            // Even unanswered, the helper lets go when the lease runs out.
            self.state.adapterHeld = false
            self.state.presenceTracked = false
            Self.setMask(held: false, grace: unplugged ? 0 : 6)
            completion?(status?.succeeded ?? false)
            self.afterReply()
        }
    }

    private func afterReply() {
        if evaluateAfterReply {
            evaluateAfterReply = false
            evaluate()
        } else {
            updatePhase()
        }
    }

    private func startHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: Policy.heartbeatInterval, repeats: true) { [weak self] _ in
            self?.renew()
        }
    }

    private func stopHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
    }

    private func renew() {
        guard state.adapterHeld, !busy else { return }
        send({ $0.renewHold(withReply: $1) }) { [weak self] status in
            guard let self, let status, status.failure == .notHolding else { return }
            // The helper let go (low battery, lease, system): decide again.
            self.lostHold()
            self.evaluate()
        }
    }

    private func lostHold() {
        state.adapterHeld = false
        state.presenceTracked = false
        stopHeartbeat()
        holdChecks.forEach { $0.cancel() }
        holdChecks = []
        Self.setMask(held: false, grace: 6)
    }

    /// The hold must show: the Mac stops charging from the adapter. Checked
    /// twice, then the limit gives up on this Mac and the adapter comes back.
    private func scheduleHoldChecks() {
        holdChecks.forEach { $0.cancel() }
        holdChecks = Policy.holdChecks.enumerated().map { index, delay in
            let last = index == Policy.holdChecks.count - 1
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.state.adapterHeld, let reading = Self.reading() else { return }
                if index == 0 { self.state.presenceTracked = Policy.tracksPresence(afterHold: reading) }
                if Policy.holdTookEffect(reading) {
                    self.holdChecks.forEach { $0.cancel() }
                    self.holdChecks = []
                } else if last {
                    self.log.error("Cutting the adapter had no effect: limit unsupported")
                    self.unsupported = true
                    self.release()
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }

    private func willSleep() {
        guard state.adapterHeld else { return }
        // The helper gives the adapter back before sleep on its own; asking
        // too covers a helper without power notifications.
        release()
    }

    private func releaseBeforeQuitting() {
        guard state.adapterHeld, let connection else { return }
        let done = DispatchSemaphore(value: 0)
        let proxy = connection.synchronousRemoteObjectProxyWithErrorHandler { _ in done.signal() }
            as? ForkChargeLimitXPCProtocol
        proxy?.releaseAdapter { _ in done.signal() }
        _ = done.wait(timeout: .now() + 1.5)
        connection.invalidate()
    }

    private func send(_ operation: @escaping (ForkChargeLimitXPCProtocol, @escaping (Data) -> Void) -> Void,
                      completion: @escaping (ForkChargeLimitHelperStatus?) -> Void) {
        var finished = false
        let finish: (ForkChargeLimitHelperStatus?) -> Void = { [weak self] status in
            DispatchQueue.main.async {
                guard !finished else { return }
                finished = true
                self?.reachable = status != nil
                completion(status)
            }
        }
        guard let connection = connect() else { return finish(nil) }
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in finish(nil) })
                as? ForkChargeLimitXPCProtocol else { return finish(nil) }
        operation(proxy) { data in finish(ForkChargeLimitIPC.decode(data)) }
    }

    private func connect() -> NSXPCConnection? {
        if let connection { return connection }
        guard let identity, let helperID,
              let requirement = ForkChargeLimitIdentity.codeRequirement(identifier: helperID, teamID: identity.teamID)
        else { return nil }
        let connection = NSXPCConnection(machServiceName: helperID, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: ForkChargeLimitXPCProtocol.self)
        connection.setCodeSigningRequirement(requirement)
        let lost: () -> Void = { [weak self, weak connection] in
            DispatchQueue.main.async {
                guard let self, let connection, self.connection === connection else { return }
                connection.invalidate()
                self.connection = nil
                self.reachable = false
                // A helper that went away let go of the adapter, or will at launch.
                if self.state.adapterHeld { self.lostHold() }
                self.updatePhase()
            }
        }
        connection.interruptionHandler = lost
        connection.invalidationHandler = lost
        connection.activate()
        self.connection = connection
        return connection
    }

    private func dropConnection() {
        connection?.invalidate()
        connection = nil
    }

    // MARK: - Readings

    /// The battery as macOS has it, unmasked, with the adapter's presence as
    /// the registry sees it.
    private static func reading() -> Policy.Reading? {
        guard let mac = ForkBatteryPanelModel.readMacUnmasked() else { return nil }
        return Policy.Reading(percent: mac.percent, onPower: mac.onPower, charging: mac.charging,
                              adapterPresent: rawAdapterConnected())
    }

    private static func rawAdapterConnected() -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, "AppleRawExternalConnected" as CFString,
                                               kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool
    }
}
