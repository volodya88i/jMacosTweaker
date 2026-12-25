import Foundation
import Observation
import Shared

enum HelperState: Equatable {
    case checking
    case notInstalled
    /// Installed for a different build of the app, so the helper would refuse it.
    case needsRepin
    /// This app is not the installed copy in /Applications.
    case notInstalledCopy
    case outdated
    case notResponding
    case running
}

/// The app's only route to privileged actions. It sends intent. All decisions stay in the helper.
@MainActor
@Observable
final class HelperClient {
    private(set) var state = HelperState.checking
    private(set) var status: HelperStatus?
    private(set) var lastError: String?

    @ObservationIgnored private var connection: NSXPCConnection?
    @ObservationIgnored private var heartbeatTask: Task<Void, Never>?
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    @ObservationIgnored private var missedBeats = 0
    /// The helper restarted, stopped answering, or handed the fans back because it had not heard from this app. It then
    /// holds no fan request, and asking again is safe.
    @ObservationIgnored var onInterruption: () -> Void = {}
    private static let maxMissedBeats = 6
    /// Answers in place of the installed helper, which no test may reach.
    @ObservationIgnored private let standIn: (any HelperXPC)?

    init(standIn: (any HelperXPC)? = nil) {
        self.standIn = standIn
        // Read at launch. Later, the file may be another build.
        _ = OwnCode.hash
    }

    private func proxy(onError: @escaping @Sendable (any Error) -> Void) -> (any HelperXPC)? {
        if let standIn { return standIn }
        let active: NSXPCConnection
        if let connection {
            active = connection
        } else {
            active = NSXPCConnection(machServiceName: helperMachServiceName, options: .privileged)
            active.remoteObjectInterface = NSXPCInterface(with: HelperXPC.self)
            active.invalidationHandler = { [weak self] in
                Task { @MainActor in self?.connectionLost() }
            }
            // The helper restarted, and restored system control as it started. Show that rather than the old state.
            active.interruptionHandler = { [weak self] in
                Task { @MainActor in self?.onInterruption() }
            }
            active.resume()
            connection = active
        }
        return active.remoteObjectProxyWithErrorHandler(onError) as? any HelperXPC
    }

    /// Writes only real changes. Every write to an observed property redraws each view that reads it, and the helper
    /// answers with the same status every few seconds.
    private func update<Value: Equatable>(_ path: ReferenceWritableKeyPath<HelperClient, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    private func connectionLost() {
        connection = nil
        if state == .running {
            state = .notResponding
            onInterruption()
        }
    }

    /// Works out the state without trusting anything the helper says about itself.
    func refresh() async {
        if standIn != nil { return await askStatus() }
        guard FileManager.default.fileExists(atPath: HelperPaths.launchDaemon) else {
            update(\.state, .notInstalled)
            update(\.status, nil)
            return
        }
        if let data = FileManager.default.contents(atPath: HelperPaths.pinFile),
           let pin = try? JSONDecoder().decode(PinnedClient.self, from: data),
           let own = OwnCode.hash {
            guard own.lowercased() == pin.cdhash.lowercased() else {
                update(\.state, .needsRepin)
                update(\.status, nil)
                return
            }
            guard Bundle.main.bundlePath == HelperPaths.installedApp else {
                update(\.state, .notInstalledCopy)
                update(\.status, nil)
                return
            }
        }
        await askStatus()
    }

    private func askStatus() async {
        await send { proxy, reply in proxy.status(reply: reply) }
    }

    /// Whether the helper answered, yes or no.
    func applyFans(_ request: FanRequest) async -> Bool {
        guard let data = try? JSONEncoder().encode(request) else { return true }
        let reply = await send { proxy, reply in proxy.applyFans(data, reply: reply) }
        updateHeartbeat()
        return reply != nil
    }

    /// Whether the helper answered, yes or no.
    func applyCharge(_ request: ChargeRequest) async -> Bool {
        guard let data = try? JSONEncoder().encode(request) else { return true }
        return await send { proxy, reply in proxy.applyCharge(data, reply: reply) } != nil
    }

    /// Returns what went wrong, or nil. An error here concerns only this request, so it is not kept as the helper's own.
    func applyEnergy(_ request: EnergyRequest) async -> String? {
        guard let data = try? JSONEncoder().encode(request) else { return nil }
        let reply = await send { proxy, reply in proxy.applyEnergy(data, reply: reply) }
        update(\.lastError, reply?.status.lastError)
        return reply == nil ? String(localized: "The helper is not responding.") : reply?.error
    }

    /// Returns what went wrong, or nil. Like the energy mode, this belongs to macOS once it is set.
    func applyChargeLimit(_ limit: Int) async -> String? {
        guard let data = try? JSONEncoder().encode(ChargeLimitRequest(limit: limit)) else { return nil }
        let reply = await send { proxy, reply in proxy.applyChargeLimit(data, reply: reply) }
        update(\.lastError, reply?.status.lastError)
        return reply == nil ? String(localized: "The helper is not responding.") : reply?.error
    }

    func restoreDefaults() async {
        await send { proxy, reply in proxy.restoreDefaults(reply: reply) }
        updateHeartbeat()
    }

    @discardableResult
    private func send(_ call: @escaping (any HelperXPC, @escaping @Sendable (Data?) -> Void) -> Void) async -> HelperReply? {
        let data: Data? = await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            let once = ResumeOnce(continuation)
            guard let proxy = proxy(onError: { _ in once.resume(nil) }) else {
                once.resume(nil)
                return
            }
            call(proxy) { reply in once.resume(reply) }
            // An unresponsive helper must not hang the UI.
            Task {
                try? await Task.sleep(for: .seconds(3))
                once.resume(nil)
            }
        }
        guard let data, let reply = try? JSONDecoder().decode(HelperReply.self, from: data) else {
            update(\.state, .notResponding)
            update(\.status, nil)
            return nil
        }
        guard reply.status.protocolVersion == helperProtocolVersion else {
            update(\.state, .outdated)
            update(\.status, nil)
            return nil
        }
        update(\.state, .running)
        update(\.status, reply.status)
        update(\.lastError, reply.error ?? reply.status.lastError)
        return reply
    }

    /// Runs only while fans are under control. If it stops, the helper hands the fans back. Invariant 3.
    private func updateHeartbeat() {
        let active: Bool
        if let status {
            active = status.fanRequest?.policies.values.contains { $0 != .system } ?? false
        } else {
            // A missed reply is not proof that control ended. Stopping here would make the helper hand fans back
            // 20 s later, so the loop keeps trying for a while. Past the helper's own timeout there is nothing left
            // to keep alive.
            active = heartbeatTask != nil && state == .notResponding && missedBeats < Self.maxMissedBeats
        }
        guard active else {
            stopHeartbeat()
            return
        }
        guard heartbeatTask == nil else { return }
        // App Nap could delay a heartbeat past the helper's timeout.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Keeping fan control alive")
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await self?.beat()
            }
        }
    }

    private func beat() async {
        guard state == .running || state == .notResponding else { return }
        proxy(onError: { _ in })?.heartbeat()
        await send { proxy, reply in proxy.status(reply: reply) }
        missedBeats = state == .running ? 0 : missedBeats + 1
        let gaveUp = missedBeats >= Self.maxMissedBeats
        updateHeartbeat()
        if gaveUp || (heartbeatTask == nil && status?.appWentSilent == true) { onInterruption() }
    }

    private func stopHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        missedBeats = 0
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}

/// XPC can call back zero, one or, with the timeout, two times. A continuation must resume exactly once.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data?, Never>?

    init(_ continuation: CheckedContinuation<Data?, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Data?) {
        let taken = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        taken?.resume(returning: value)
    }
}
